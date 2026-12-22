require 'spec_helper'

RSpec.describe 'Reading the public copy of a document' do
  include PublicationFeedHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  let!(:other) { make_feed_document }
  let(:document) do
    pages = %w[Roads Depots Gritting].map do |text|
      AttachmentFixtures.letter_page(secret: text)
    end
    letter = delivered_document(@feed_source, 'letter.pdf', 'application/pdf',
                                AttachmentFixtures.pdf(pages: pages),
                                by: @feed_owner)
    publish(letter, by: @feed_admin)
  end
  let(:urls) do
    [disclosure_document_page_path(document, page: 2),
     disclosure_document_thumbnail_path(document),
     disclosure_document_preview_strip_path(document, page: 1),
     disclosure_document_download_path(document)]
  end

  def reads
    queries = []
    callback = ->(*, payload) do
      next if payload[:cached] || payload[:name] == 'SCHEMA'

      sql = payload[:sql]
      queries << sql if sql.match?(/\A\s*(SELECT|WITH)\s/i)
    end
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
      yield
    end
    queries
  end

  it 'checks the source and loads each public file in one read' do
    urls.each do |path|
      get path
      queries = reads { get path }
      expect(response).to have_http_status(:ok)
      expect(response.headers['Cache-Control']).to include('no-store')
      expect(queries.length).to eq(1), queries.join("\n")
    end
  end

  it 'denies saved links immediately when a redaction fails' do
    get disclosure_document_path(document)
    expect(response).to have_http_status(:ok)
    document.foi_attachment.update_columns(masking_failed_at: Time.current)
    expect(document.reload).to be_published
    expect(document.thumbnail).to be_attached
    expect(document.pages.last.image).to be_attached
    urls.each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end
  end

  it 'does not serve a different document’s page or a missing preview' do
    expect(document.pages.size).to eq(3)
    get disclosure_document_page_path(other, page: 2)
    expect(response).to have_http_status(:not_found)
    get disclosure_document_thumbnail_path(other)
    expect(response).to have_http_status(:not_found)
    get disclosure_document_preview_strip_path(other, page: 1)
    expect(response).to have_http_status(:not_found)
    get disclosure_document_preview_strip_path(document, page: 2)
    expect(response).to have_http_status(:not_found)
  end

  it 'denies all files as soon as erasure or review starts' do
    %w[erasing source_changed].each do |kind|
      document.update_columns(withdrawal_kind: kind)
      expect(document.reload).to be_published
      expect(document.stage_in?(:listed)).to be(false)
      urls.each do |path|
        get path
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  it 'denies the previews too if the source file goes missing' do
    document.foi_attachment.file.detach
    expect(document.reload.thumbnail).to be_attached
    expect(document.pages.last.image).to be_attached
    urls.each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end
  end

  it 'keeps an independently published file when its request is deleted' do
    paths = urls
    Disclosures::RequestDeletion.new(@feed_source, @feed_owner).delete!
    expect(document.reload.request_deleted?).to be(true)
    paths.each do |path|
      get path
      expect(response).to have_http_status(:ok)
    end
  end

  it 'keeps the first sheet preview for a CSV alongside non-sheet results' do
    csv = delivered_document(@feed_source, 'roads.csv', 'text/csv',
                             "Ward,Repairs\nNorth,12\n", by: @feed_owner)
    publish(csv, by: @feed_admin)
    previews = Disclosures::Search.new(body: @feed_authority).sheet_previews
    expect(previews.keys).to eq([csv.id])
    expect(previews.fetch(csv.id)).to include('North')
  end

  it 'reuses the authority and skips spreadsheet previews for other formats' do
    search = Disclosures::Search.new(body: @feed_authority)
    expect(search.filters[:body]).to eq(@feed_authority.url_name)
    document
    queries = reads do
      expect(search.results.map(&:id)).to contain_exactly(document.id, other.id)
      expect(search.results.map(&:public_body)).to all(equal(@feed_authority))
      expect(search.sheet_previews).to be_empty
    end
    skipped = /"public_bodies"|"disclosure_pages"|"active_storage_blobs"/
    expect(queries.grep(skipped)).to be_empty
  end
end
