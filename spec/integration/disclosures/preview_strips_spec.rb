require 'spec_helper'

RSpec.describe 'Document sidebar previews', type: :request do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include SettingsHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'
  include_context 'with a separate Manage workspace'

  let(:owner) { FactoryBot.create(:user) }
  let(:admin) { FactoryBot.create(:admin_user) }
  let(:info_request) { FactoryBot.create(:info_request, user: owner) }
  let(:document) do
    pdf = AttachmentFixtures.pdf(
      pages: [AttachmentFixtures.letter_page(secret: 'Private number one'),
              AttachmentFixtures.letter_page(secret: 'Private number two'),
              AttachmentFixtures.letter_page(secret: 'Public figures')]
    )
    delivered_document(info_request, 'figures.pdf', 'application/pdf', pdf)
  end
  let(:base) { "/documents/#{document.public_id}" }
  let(:box) { AttachmentFixtures.letter_secret_box }

  def redact(number)
    sign_in(owner)
    path = publish_reply_redact_path(url_title: info_request.url_title,
                                     message_id: document.incoming_message_id,
                                     id: document)
    with_setting(Disclosures, :review_requester_redactions, false) do
      submit_work path, params: { kind: 'pdf_redaction',
                                  boxes: { number => [box] }.to_json }
    end
    expect(document.reload).to be_listed
    expect(document.foi_attachment).to be_rasterized
    reset! # Check the public copies as a visitor.
  end

  def strip
    document.reload.pages.first.preview_strip.blob
  end

  def censor_second_page
    perform_enqueued_jobs(only: Disclosures::RuleJob) do
      FactoryBot.create(:censor_rule, :blue,
                        censorable: info_request, text: 'Private number two',
                        replacement: '[hidden]')
    end
    perform_enqueued_jobs(only: ActiveStorage::PurgeJob)
  end

  def check_redactions(numbers)
    get "#{base}/previews/1"
    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('no-store')
    expect(response.media_type).to eq('image/png')
    expect(response.body.b).to eq(strip.download)
    Dir.mktmpdir do |dir|
      # Sample the redaction band centre (original background is white).
      3.times do |i|
        tile = File.join(dir, "page-#{i}.png")
        AttachmentFixtures.magick('png:-', '-crop', "84x116+0+#{116 * i}",
                                  '+repage', tile, stdin: response.body.b)
        ink = AttachmentFixtures.region(tile, box, inset: 2)
        if numbers.include?(i + 1)
          expect(ink[:max]).to be <= 0.05
        else
          expect(ink[:mean]).to be > 0.65
        end
      end
    end
  end

  it 'replaces the strip on re-redaction and removes it on withdrawal' do
    redact(1)
    check_redactions([1])
    original = strip
    redact(2)
    check_redactions([1, 2])
    updated = strip
    expect(updated.id).not_to eq(original.id)
    perform_enqueued_jobs(only: ActiveStorage::PurgeJob)
    expect(original.service.exist?(original.key)).to be(false)

    Disclosures::Publication.new(document, user: owner).
      withdraw!(reason: 'Synthetic withdrawal')
    perform_enqueued_jobs(only: ActiveStorage::PurgeJob)
    expect(updated.service.exist?(updated.key)).to be(false)
    get "#{base}/previews/1"
    expect(response).to have_http_status(:not_found)
  end

  it 'takes the old strip offline and rebuilds it from the censored PDF' do
    publish(document, by: admin)
    original = strip
    bytes = original.download
    url = "#{base}/previews/1"
    expect(Disclosures::Renderer::PreviewStrip).to receive(:render).
      and_wrap_original do |render, *args|
        expect(Disclosures::Document.listed.exists?(document.id)).to be(false)
        expect(document.pages.reload).to be_empty
        render.call(*args)
      end

    censor_second_page

    get url
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(strip.download)
    expect(response.body.b).not_to eq(bytes)
    expect(document.pages.second.text).not_to include('Private number two')
    expect(original.service.exist?(original.key)).to be(false)
  end

  it 'keeps the strip offline if a rule match needs a privacy review' do
    redact(1)
    original = strip
    censor_second_page
    expect(document.reload).to be_withdrawn
    get "#{base}/previews/1"
    expect(response).to have_http_status(:not_found)
    expect(original.service.exist?(original.key)).to be(false)
  end

  it 'keeps the normal reader if making previews fails' do
    allow(Disclosures::Renderer::PreviewStrip).to receive(:render).
      and_raise(AttachmentManagement::Command::Failed, 'preview failed')
    publish(document, by: admin)
    expect(strip).to be_nil
    expect(document.render_notes).not_to have_key('preview_strips')
    get base
    html = Nokogiri::HTML(response.body)
    expect(html.css('.document-thumbs a').size).to eq(3)
    expect(html.css('.document-thumbs img')).to be_empty
    get "#{base}/previews/1"
    expect(response).to have_http_status(:not_found)
    get "#{base}/pages/3"
    expect(response.media_type).to eq('image/png')
  end

  it 'keeps sizes and public URLs tied to the first page of each group' do
    pages = Array.new(17) do |i|
      { size: [180, 240], texts: [{ x: 10, y: 90, text: "Report #{i}" }] }
    end
    pdf = AttachmentFixtures.pdf(pages: pages)
    report = delivered_document(info_request, 'long.pdf',
                                'application/pdf', pdf)
    publish(report, by: admin)
    report.reload
    expect(report.render_notes['preview_strips']).to eq([[1, 16], [17, 1]])
    get disclosure_document_path(report)
    list = Nokogiri::HTML(response.body).at_css('.document-thumbs')
    files = JSON.parse(list['data-page-thumbs-strips-value'])
    expect(files.pluck('first')).to eq([1, 17])
    files.each do |file|
      get file.fetch('url')
      expect(response.media_type).to eq('image/png')
      size = response.body.b.byteslice(16, 8).unpack('NN')
      expect(size).to eq([84, file.fetch('count') * 116])
    end
  end
end
