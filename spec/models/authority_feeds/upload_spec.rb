require 'spec_helper'

RSpec.describe AuthorityFeeds::Upload do
  self.use_transactional_tests = false

  let(:imports) { AuthorityGroups::ReleaseImport }
  let(:csv) { "body,title,url,released_on\n" }
  let!(:first) { imports.create!(filename: 'first.csv', csv: csv) }
  let!(:second) { imports.create!(filename: 'second.csv', csv: csv) }

  after { imports.where(id: [first.id, second.id]).delete_all }

  def from_another_connection
    Thread.new do
      imports.connection_pool.with_connection do |connection|
        imports.transaction do
          connection.execute("SET LOCAL lock_timeout = '300ms'")
          yield
        end
      end
    rescue ActiveRecord::LockWaitTimeout => e
      e
    end.value
  end

  it 'blocks a distinct upload before save_rows until the first transaction commits' do
    allow(second).to receive(:save_rows).and_call_original
    imports.transaction do
      first.apply!
      error = from_another_connection { second.apply! }
      expect(error).to be_a(ActiveRecord::LockWaitTimeout)
      expect(error.sql).to include('pg_advisory_xact_lock')
      expect(second).not_to have_received(:save_rows)
    end

    expect(second.reload).to be_preview
    second.apply!
    expect([first.reload, second.reload]).to all(be_applied)
    expect(second.csv).to be_nil
  end

  it 'releases the feed lock and restores the preview on rollback' do
    imports.transaction do
      first.apply!
      raise ActiveRecord::Rollback
    end

    expect(first.reload).to have_attributes(state: 'preview', csv: csv)
    expect(from_another_connection { second.apply! }).to be(true)
    expect(second.reload).to be_applied
  end

  it 'allows an import of a different feed class to finish independently' do
    feed = AuthorityFeeds::Feed.create!(key: 'concurrency-spec',
                                        heading: 'Decisions', tab: 'foi_record',
                                        kind: 'decisions')
    other = feed.imports.create!(filename: 'other.csv',
                                 body: "body,date,reference\n")
    imports.transaction do
      first.apply!
      expect(from_another_connection { other.apply! }).to be(true)
      expect(other.reload).to be_applied
    end
  ensure
    feed&.destroy!
  end

  it 'serializes imports and fetched notices on the same feed before storing rows' do
    feed = AuthorityFeeds::Feed.find_by!(key: 'ico_decisions')
    upload = feed.imports.create!(filename: 'notices.csv',
                                  body: "body,date,reference\n")
    http = instance_double(AuthorityFeeds::Fetch::Http, post_json: '{}')
    expect(AuthorityFeeds::Store).not_to receive(:new)
    feed.with_lock do
      imported = from_another_connection { upload.apply! }
      fetched = from_another_connection do
        AuthorityFeeds::Fetch.run_one(AuthorityFeeds::Feed.find(feed.id), http)
      end
      [imported, fetched].each do |error|
        expect(error).to be_a(ActiveRecord::LockWaitTimeout)
        expect(error.sql).to include('FROM "authority_feeds"', 'FOR UPDATE')
      end
    end
  ensure
    upload&.destroy!
  end
end
