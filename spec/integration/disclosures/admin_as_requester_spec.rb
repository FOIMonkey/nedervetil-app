require 'spec_helper'

RSpec.describe 'An admin who made the request' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include SettingsHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  let(:admin) { FactoryBot.create(:admin_user, name: 'Avery Admin') }
  let(:info_request) do
    FactoryBot.create(:info_request, user: admin, title: 'Gritting routes')
  end
  let!(:document) do
    delivered_document(info_request, 'gritting.txt', 'text/plain',
                       "Gritting runs: 14\nWard: North Lane\n", by: admin)
  end
  let(:reply) do
    { url_title: info_request.url_title,
      message_id: document.incoming_message_id }
  end

  it 'draws on a file and reads it back without loading anything under /admin' do
    letter = AttachmentFixtures.pdf(
      pages: [AttachmentFixtures.letter_page(secret: 'Alice Synthetic')]
    )
    file = delivered_document(info_request, 'letter.pdf', 'application/pdf',
                              letter, by: admin)
    steps = { url_title: info_request.url_title,
              message_id: file.incoming_message_id, id: file }
    sign_in(admin)
    [publish_reply_redact_path(**steps), publish_reply_read_path(**steps)].
      each do |path|
        get path
        expect(response).to have_http_status(:ok), path
        page = Nokogiri::HTML(response.body)
        images = page.css('img').map { |img| img['src'] }.
          grep(%r{/attachments/})
        expect(images.size).to eq(1), path
        expect(page.css('form').map { |form| form['action'] } + images).
          to all(satisfy { |url| !url.to_s.start_with?('/admin') })
        get images.first
        expect(response).to have_http_status(:ok), images.first
        expect(response.media_type).to eq('image/png')
      end
  end

  it 'draws on a Word file’s PDF pages without loading anything under /admin' do
    file = delivered_document(
      info_request, 'letter.docx',
      'application/vnd.openxmlformats-officedocument.' \
      'wordprocessingml.document',
      AttachmentFixtures.docx(paragraphs: ['Synthetic letter']), by: admin
    )
    redact = publish_reply_redact_path(url_title: info_request.url_title,
                                       message_id: file.incoming_message_id,
                                       id: file)
    sign_in(admin)
    submit_work redact, params: { kind: 'office_pdf' }
    expect(AttachmentManagement::Revision.last).to be_ready
    get redact
    images = Nokogiri::HTML(response.body).css('img').
      map { |img| img['src'] }.grep(%r{/drafts/})
    expect(images).to contain_exactly(start_with('/manage/attachments/'))
    get images.first
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('image/png')
  end

  it 'opens the file itself under /admin' do
    sign_in(admin)
    get "/manage/attachments/#{document.foi_attachment_id}/current"
    expect(response).to redirect_to(
      "/admin/attachments/#{document.foi_attachment_id}/current"
    )
  end

  it 'withdraws from the page that says the reply is published' do
    publish(document, by: admin)
    with_csrf_checks do
      sign_in(admin)
      get publish_reply_published_path(**reply)
      form = Nokogiri::HTML(response.body).
        at_css('.publish-receipt__withdraw form')
      token = form.at_css('input[name=authenticity_token]')['value']
      post form['action'], params: { authenticity_token: token,
                                     flow: '1', reason: 'Synthetic' }
      expect(response).to redirect_to(publish_reply_published_path(**reply))
      expect(document.reload).to be_withdrawn
    end
  end
end
