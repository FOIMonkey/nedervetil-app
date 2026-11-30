require 'spec_helper'
require 'timeout'

RSpec.describe 'Publication feed readers and withdrawal on separate connections' do
  self.use_transactional_tests = false
  include PublicationFeedHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  it 'lets a withdrawal acquire both rows while publication is rendering' do
    document = make_feed_document
    rendering = Queue.new
    resume = Queue.new
    allow_any_instance_of(Disclosures::Renderer).
      to receive(:prepare).and_wrap_original do |prepare, *args|
        rendering << Disclosures::Document.current_transaction.open?
        Timeout.timeout(10) { resume.pop }
        prepare.call(*args)
      end

    publisher = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        current = Disclosures::Document.find(document.id)
        Disclosures::Publication.new(current, user: @feed_admin).publish!
      end
    rescue Disclosures::Error::Refused => e
      e
    end
    expect(Timeout.timeout(10) { rendering.pop }).to be(false)
    Disclosures::Document.transaction do
      Disclosures::Document.lock('FOR UPDATE NOWAIT').find(document.id)
      FoiAttachment.lock('FOR UPDATE NOWAIT').find(document.foi_attachment_id)
    end
    Disclosures::Publication.new(document, user: @feed_admin).
      withdraw!(reason: 'Keep it private')
    resume << true

    error = Timeout.timeout(15) { publisher.value }
    expect(error).to be_a(Disclosures::Error::Refused)
    expect(document.reload.withdrawal_kind).to eq('manual')
    expect(document.pages).to be_empty
    expect(document.foi_attachment.prominence).to eq('requester_only')
  ensure
    resume << true if resume
    publisher&.join(15)
    document&.destroy!
    @feed_source&.destroy!
    @feed_authority&.destroy!
    @feed_owner&.destroy!
    @feed_admin&.destroy!
  end

  it 'keeps the original pages if publication permission changes after rendering' do
    document = make_feed_document
    original_pages = document.pages.ids
    rendered = Queue.new
    resume = Queue.new
    allow_any_instance_of(Disclosures::Renderer).
      to receive(:prepare).and_wrap_original do |prepare, *args|
        outcome = prepare.call(*args)
        rendered << outcome.pages.size
        Timeout.timeout(10) { resume.pop }
        outcome
      end

    publisher = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        current = Disclosures::Document.find(document.id)
        actor = User.find(@feed_admin.id)
        authorize = -> {
          unless Ability.new(actor.reload).can?(:publish_document, current)
            raise Disclosures::Error::Refused, 'Permission changed'
          end
        }
        Disclosures::Publication.new(current, user: actor).
          publish!(authorize: authorize)
      end
    rescue Disclosures::Error::Refused => e
      e
    end

    expect(Timeout.timeout(10) { rendered.pop }).to be_positive
    Disclosures::Document.transaction do
      Disclosures::Document.lock('FOR UPDATE NOWAIT').find(document.id)
      FoiAttachment.lock('FOR UPDATE NOWAIT').find(document.foi_attachment_id)
      @feed_admin.remove_role(:admin)
    end
    resume << true

    expect(Timeout.timeout(15) { publisher.value }).
      to be_a(Disclosures::Error::Refused)
    expect(document.reload.pages.ids).to eq(original_pages)
    expect(document.events.where(action: 'published').count).to eq(1)
  ensure
    resume << true if resume
    publisher&.join(15)
    document&.destroy!
    @feed_source&.destroy!
    @feed_authority&.destroy!
    @feed_owner&.destroy!
    @feed_admin&.destroy!
  end

  it 'removes a committed withdrawal from four requests already holding candidate IDs' do
    document = make_feed_document
    get feed_path
    expect(assert_feed(response).first['id']).to eq(document.public_id)
    ready = Queue.new
    proceed = Queue.new
    readers = []
    allow_any_instance_of(Disclosures::PublicationFeed).
      to receive(:candidate_batch).and_wrap_original do |read|
        rows = read.call
        if Thread.current[:feed_reader_waiting]
          Thread.current[:feed_reader_waiting] = false
          ready << ActiveRecord::Base.connection.
                     select_value('SELECT pg_backend_pid()')
          Timeout.timeout(10) { proceed.pop }
        end
        rows
      end
    readers = Array.new(4) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:feed_reader_waiting] = true
          session = ActionDispatch::Integration::Session.new(Rails.application)
          session.get(feed_path)
          result = [session.response.status,
                    session.response.headers['Cache-Control'],
                    JSON.parse(session.response.body)]
          session.get(feed_path)
          [result,
           [session.response.status, session.response.headers['Cache-Control'],
            JSON.parse(session.response.body)]]
        end
      end
    end
    backends = Timeout.timeout(10) { Array.new(4) { ready.pop } }
    writer = ActiveRecord::Base.connection.
      select_value('SELECT pg_backend_pid()')
    expect((backends + [writer]).uniq.size).to eq(5)
    Disclosures::Publication.new(document.reload, user: @feed_admin).
      withdraw!(reason: 'Synthetic editor withdrawal while four readers wait')
    4.times { proceed << true }
    results = Timeout.timeout(15) { readers.flat_map(&:value) }
    expect(results).to all(eq([200, 'private, no-store', []]))
    get "/documents/#{document.public_id}/download"
    expect(response.status).to eq(404)
    get "/request/#{@feed_source.url_title}.json"
    expect(response.status).to eq(404)
  ensure
    4.times { proceed << true } if proceed
    readers&.each { |thread| thread.join(15) }
    document&.destroy!
    @feed_source&.destroy!
    @feed_authority&.destroy!
    @feed_owner&.destroy!
    @feed_admin&.destroy!
  end
end
