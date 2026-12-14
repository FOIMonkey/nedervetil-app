require 'spec_helper'

RSpec.describe Disclosures::SearchEntry do
  include PublicationFeedHelpers
  include_context 'with document OCR off'

  let(:connection) { ActiveRecord::Base.connection }

  def entry_ids
    described_class.order(:document_id).pluck(:document_id)
  end

  def matches?(document, words)
    described_class.where(document_id: document.id).
      exists?(["full_tsv @@ websearch_to_tsquery('english', ?)", words])
  end

  it 'is keyed by its document, with no numbering of its own' do
    connection = described_class.connection
    expect(connection.primary_keys(described_class.table_name)).
      to eq(['document_id'])
    expect(described_class.columns_hash['document_id'].default_function).
      to be_nil
  end

  it 'reads the same listed rule as Document.listed' do
    current = Disclosures::Document.listed.select('disclosure_documents.id')
    connection.execute("CREATE TEMP VIEW current_listed AS #{current.to_sql}")
    definitions = connection.select_rows(<<~SQL).first
      SELECT pg_get_viewdef('current_listed'::regclass),
             pg_get_viewdef('disclosure_listed_documents'::regclass)
    SQL

    expect(definitions.first).to eq(definitions.last),
      'Document.listed changed: add a migration replacing the ' \
      'disclosure_listed_documents view with the new rule'
  end

  context 'with a listed document' do
    let!(:document) { make_feed_document }
    let(:attachment) { document.foi_attachment }
    let(:message) { attachment.incoming_message }
    let(:request) { message.info_request }

    it 'holds the document’s columns and text once it is published' do
      entry = described_class.find(document.id)

      expect(entry).to have_attributes(
        public_body_id: document.public_body_id, kind: 'released_records',
        date_sort: Date.new(2020, 1, 1),
        published_at: document.reload.published_at
      )
      expect(matches?(document, 'ledger repairs ward')).to be(true)
      expect(matches?(document, 'approved')).to be(true)
    end

    it 'drops the entry when the document is withdrawn, and adds it back on publishing' do
      Disclosures::Publication.new(document, user: @feed_admin).
        withdraw!(reason: 'Spec')
      expect(entry_ids).to be_empty

      publish(document, by: @feed_admin)
      expect(entry_ids).to eq([document.id])
    end

    it 'drops the entry when the document is erased' do
      Disclosures::Publication.new(document.reload, user: @feed_admin).
        erase!(reason: 'Spec')

      expect(entry_ids).to be_empty
    end

    it 'follows the request’s, the message’s and the file’s prominence' do
      request.update!(prominence: 'hidden')
      expect(entry_ids).to be_empty
      request.update!(prominence: 'requester_only')
      expect(entry_ids).to eq([document.id])

      message.update!(prominence: 'hidden')
      expect(entry_ids).to be_empty
      message.update!(prominence: 'normal')
      expect(entry_ids).to eq([document.id])

      attachment.update_columns(prominence: 'requester_only')
      expect(entry_ids).to be_empty
      attachment.update_columns(prominence: 'public')
      expect(entry_ids).to eq([document.id])
    end

    it 'follows changes made with update_all, which skip callbacks' do
      InfoRequest.where(id: request.id).update_all(prominence: 'hidden')
      expect(entry_ids).to be_empty

      InfoRequest.where(id: request.id).update_all(prominence: 'requester_only')
      expect(entry_ids).to eq([document.id])
    end

    it 'drops the entry when the file is removed, masking fails or the file is erased' do
      ActiveStorage::Attachment.where(record: attachment,
                                      name: 'file').delete_all
      expect(entry_ids).to be_empty

      attachment.reload
      attachment.store_file!("Public ledger repairs by ward\n")
      expect(entry_ids).to eq([document.id])

      attachment.update_columns(masking_failed_at: Time.current)
      expect(entry_ids).to be_empty
      attachment.update_columns(masking_failed_at: nil, erased_at: Time.current)
      expect(entry_ids).to be_empty
    end

    it 'keeps a deleted request’s document only while its owner keeps it' do
      Disclosures::RequestDeletion.new(request, request.user).delete!

      expected = Disclosures::Document.listed.pluck(:id)
      expect(entry_ids).to eq(expected)
    end

    it 'rebuilds the text when pages change, so a masked word stops matching at once' do
      expect(matches?(document, 'ward')).to be(true)

      Disclosures::Page.where(document_id: document.id).
        update_all("text = replace(text, 'ward', '[REDACTED]')")

      expect(matches?(document, 'ward')).to be(false)
      expect(matches?(document, 'ledger')).to be(true)
    end

    it 'rebuilds the title and description words when they change' do
      document.update!(title: 'Quokka register')

      expect(matches?(document, 'quokka')).to be(true)
      expect(matches?(document, 'approved')).to be(false)
    end

    it 'repairs an entry that has gone out of step' do
      connection.execute('ALTER TABLE disclosure_search_entries ' \
                         'DISABLE TRIGGER ALL')
      described_class.where(document_id: document.id).
        update_all(kind: 'decision_letter')
      connection.execute('ALTER TABLE disclosure_search_entries ' \
                         'ENABLE TRIGGER ALL')

      expect(described_class.drifted_ids).to eq([document.id])
      repaired = nil
      # The refresh function returns void, which a read of its value warns of.
      expect { repaired = described_class.repair! }.
        not_to output(/unknown OID/).to_stderr
      expect(repaired).to eq([document.id])
      expect(described_class.drifted_ids).to be_empty
      expect(described_class.find(document.id).kind).to eq('released_records')
    end
  end

  describe 'the text it searches' do
    let!(:document) { make_feed_document }

    def replace_text(text)
      Disclosures::Page.where(document_id: document.id).update_all(text: text)
    end

    it 'keeps words beyond the first 100,000 characters, without positions' do
      replace_text(('filler ' * 20_000) + 'quokkaword late')

      expect(matches?(document, 'quokkaword')).to be(true)
      expect(matches?(document, '"quokkaword late"')).to be(false)
    end

    it 'never fails to publish on text of unusual tokens past the size limit' do
      tokens = Array.new(60_000) { |n| Digest::MD5.hexdigest(n.to_s) }.join(' ')

      expect { replace_text(tokens) }.not_to raise_error
      expect(described_class.find(document.id).full_tsv).to be_present
    end
  end
end
