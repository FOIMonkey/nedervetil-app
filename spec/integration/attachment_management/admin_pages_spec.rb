require 'spec_helper'

RSpec.describe 'Admin attachment pages' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include SettingsHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'
  include_context 'with a separate Manage workspace'
  include_context 'with visitors who are not admins'

  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:admin) { FactoryBot.create(:admin_user, name: 'Avery Admin') }
  let(:info_request) do
    FactoryBot.create(:info_request, user: owner, title: 'Gritting routes')
  end
  let(:message) do
    letter = AttachmentFixtures.pdf(
      pages: [AttachmentFixtures.letter_page(secret: 'Alice Synthetic')]
    )
    AttachmentFixtures.deliver(
      info_request, [['letter.pdf', 'application/pdf', letter],
                     ['notes.txt', 'text/plain', "Synthetic notes\n"]]
    )
  end
  let!(:pdf) { file_in(message, 'letter.pdf') }
  let!(:notes) { file_in(message, 'notes.txt') }
  let(:boxes) { { '1' => [AttachmentFixtures.letter_secret_box] }.to_json }

  def admin_url(record, rest = 'manage')
    "/admin/attachments/#{record.id}/#{rest}"
  end

  def old_url(record, rest = nil)
    ["/manage/attachments/#{record.id}", rest].compact.join('/')
  end

  def make_drafts
    perform_enqueued_jobs(only: AttachmentManagement::ProcessJob)
    AttachmentManagement::Revision.order(:id).last
  end

  def ready_draft(record = pdf, **params)
    sign_in(admin)
    post admin_url(record, 'drafts'),
         params: { kind: 'pdf_redaction', boxes: boxes }.merge(params)
    make_drafts.tap { |draft| expect(draft).to be_ready }
  end

  def confirmation(draft)
    { reviewed: '1', reason: 'Synthetic check',
      output_sha256: draft.output_sha256 }
  end

  def body_of(record)
    FoiAttachment.find(record.id).body
  end

  def page
    Nokogiri::HTML(response.body)
  end

  def urls
    content = page.at_css('.attachment-management').parent
    content.css('[href], [src], form[action]').
      filter_map { |el| el['href'] || el['src'] || el['action'] }
  end

  def submit(action, **params)
    form = page.at_css("form[action='#{action}']")
    expect(form).to be_present, "no form posts to #{action}"
    token = form.at_css('[name=authenticity_token]')['value']
    post action, params: { authenticity_token: token, **params }
  end

  def expect_nothing_changed(draft, original, message = nil)
    expect(AttachmentManagement::Revision.count).to eq(1), message
    expect(draft.reload).to be_ready, message
    expect(body_of(pdf)).to eq(original), message
  end

  describe 'for an admin' do
    it 'link, load and post only under /admin' do
      draft = ready_draft
      [admin_url(pdf), admin_url(notes), admin_url(pdf, 'redact'),
       admin_url(notes, 'text'), admin_url(pdf, "drafts/#{draft.id}")].
        each do |path|
          get path
          expect(response).to have_http_status(:ok), path
          expect(urls.grep(%r{/manage/attachments})).to be_empty, path
          expect(urls.grep(%r{\A/admin/attachments/})).not_to be_empty, path
        end
    end

    it 'draw their page images' do
      draft = ready_draft
      [admin_url(pdf, 'redact'), admin_url(pdf, "drafts/#{draft.id}")].
        each do |path|
          get path
          images = page.css('img').map { |img| img['src'] }.
            grep(%r{\A/admin/attachments/})
          expect(images.size).to eq(1), path
          get images.first
          expect(response.media_type).to eq('image/png')
        end
    end

    it 'redact a file from start to finish, with CSRF checks on' do
      original = body_of(pdf)
      with_csrf_checks do
        sign_in(admin)
        get admin_url(pdf, 'redact')
        submit(admin_url(pdf, 'drafts'), kind: 'pdf_redaction', boxes: boxes)
        draft = make_drafts
        expect(response).
          to redirect_to(admin_url(pdf, "drafts/#{draft.id}"))

        get admin_url(pdf, "drafts/#{draft.id}")
        submit(admin_url(pdf, "drafts/#{draft.id}/apply"),
               **confirmation(draft))
        expect(response).to redirect_to(foi_attachment_path(pdf.reload))
        expect(draft.reload).to be_applied
        expect(body_of(pdf)).not_to eq(original)
      end
    end

    it 'discard a draft and refuse an unchecked one, staying under /admin' do
      draft = ready_draft
      with_csrf_checks do
        sign_in(admin)
        get admin_url(pdf, "drafts/#{draft.id}")
        submit(admin_url(pdf, "drafts/#{draft.id}/apply"), reason: 'x')
        expect(response).to redirect_to(admin_url(pdf, "drafts/#{draft.id}"))
        expect(flash[:error]).to include('Tick the box')

        get admin_url(pdf, "drafts/#{draft.id}")
        submit(admin_url(pdf, "drafts/#{draft.id}/discard"))
        expect(response).to redirect_to(admin_url(pdf))
        expect(draft.reload).to be_discarded
      end
    end

    it 'keep the public layout’s place for a message, and offer no Jump' do
      draft = ready_draft
      post admin_url(pdf, "drafts/#{draft.id}/discard")
      follow_redirect!
      expect(page.css('#notice').map(&:text)).to eq(['Draft discarded.'])
      expect(page.at_css('header.page-band + .band-flash #notice')).
        to be_present
      expect(page.at_css('#admin-bar')).to be_present
      expect(page.at_css('.admin-bar__jump')).to be_nil

      get '/admin/requests'
      expect(page.at_css('.admin-bar__jump')).to be_present
      expect(page.at_css('#admin-jump-dialog')).to be_present
    end

    it 'find a draft only through its own attachment' do
      draft = ready_draft
      get admin_url(notes, "drafts/#{draft.id}")
      expect(response).to have_http_status(:not_found)
      get "/admin/attachments/#{FoiAttachment.maximum(:id) + 1}/manage"
      expect(response).to have_http_status(:not_found)
    end

    it 'are what the request page links to' do
      sign_in(admin)
      get "/request/#{info_request.url_title}"
      expect(page.css('a.attachment__manage').map { |link| link['href'] }).
        to contain_exactly(admin_url(pdf), admin_url(notes))
    end
  end

  describe 'a requester’s draft that only an admin can confirm' do
    include_context 'with the publish flow off'

    it 'opens under /admin from the dashboard and its triage panel' do
      sign_in(owner)
      draft = with_setting(AttachmentManagement, :requester_access,
                           'replace') do
        file = Rack::Test::UploadedFile.new(StringIO.new("Other text\n"),
                                            'text/plain', true,
                                            original_filename: 'other.txt')
        post old_url(notes, 'drafts'), params: { kind: 'upload', file: file }
        make_drafts
      end
      expect(draft).to be_ready

      sign_in(admin)
      ['/admin', "/admin/triage/attachment/#{draft.id}"].each do |path|
        get path
        links = page.css('a').map { |link| link['href'] }
        expect(links).to include(admin_url(notes, "drafts/#{draft.id}")), path
      end
    end
  end

  it 'are closed to everyone else, and change nothing for them' do
    draft = ready_draft
    original = body_of(pdf)
    one = "drafts/#{draft.id}"
    reads = ['manage', 'manage.json', 'current', 'pages/1', 'redact',
             'text', one, "#{one}/file", "#{one}/pages/1"]
    visitors.each do |who, arrive|
      arrive.call
      reads.each do |rest|
        get admin_url(pdf, rest)
        expect(response).not_to be_successful, "#{who}: #{rest}"
        expect(response.body).not_to include('letter.pdf'), "#{who}: #{rest}"
      end
      { 'drafts' => { kind: 'pdf_redaction', boxes: boxes },
        "#{one}/apply" => confirmation(draft),
        "#{one}/discard" => {} }.each do |rest, sent|
        post admin_url(pdf, rest), params: sent
        expect(response).to have_http_status(:not_found), "#{who}: #{rest}"
        expect_nothing_changed(draft, original, "#{who}: #{rest}")
      end
    end
  end

  describe 'the requester’s URLs, for an admin' do
    it 'lead to the same page or file under /admin' do
      draft = ready_draft
      one = "drafts/#{draft.id}"
      get old_url(pdf)
      expect(response).to redirect_to(admin_url(pdf))
      ['redact', 'redact?from=1', 'text', 'current', 'current?inline=1',
       'pages/1', one, "#{one}/file", "#{one}/file?inline=1",
       "#{one}/pages/1"].each do |rest|
        get old_url(pdf, rest)
        expect(response).to redirect_to(admin_url(pdf, rest))
      end
    end

    it 'do nothing with a form, and lead to the current page' do
      draft = ready_draft
      original = body_of(pdf)
      { 'drafts' => { kind: 'pdf_redaction', boxes: boxes },
        "drafts/#{draft.id}/apply" => confirmation(draft),
        "drafts/#{draft.id}/discard" => {} }.each do |rest, sent|
        post old_url(pdf, rest), params: sent
        expect(response).to have_http_status(:see_other), rest
        expect(response).to redirect_to(admin_url(pdf))
        expect(flash[:error]).to include('nothing was changed')
        expect_nothing_changed(draft, original, rest)
        follow_redirect!
        expect(page.at_css('header.page-band + .band-flash #error').text).
          to include('nothing was changed'), rest
      end
    end

    it 'do nothing when a form asks for another method, or a link for a change' do
      draft = ready_draft
      original = body_of(pdf)
      verbs = %w[get put patch delete]
      endings = ['', '/', '.html', '.json']
      %w[apply discard].each do |action|
        path = old_url(pdf, "drafts/#{draft.id}/#{action}")
        verbs.each do |verb|
          post path, params: confirmation(draft).merge(_method: verb)
          expect(response).not_to be_successful, "#{verb} #{path}"
          expect_nothing_changed(draft, original, "#{verb} #{path}")
        end
        endings.each do |ending|
          get "#{path}#{ending}", params: confirmation(draft)
          expect([404, 406]).to include(response.status), "#{path}#{ending}"
          expect_nothing_changed(draft, original, "#{path}#{ending}")
        end
      end
    end
  end

  describe 'the requester’s pages' do
    include_context 'with the publish flow off'

    it 'stay at their own URLs, and link to nothing under /admin' do
      with_csrf_checks do
        sign_in(owner)
        get old_url(pdf, 'redact')
        expect(urls.grep(%r{\A/admin})).to be_empty
        submit(old_url(pdf, 'drafts'), kind: 'pdf_redaction', boxes: boxes)
        draft = make_drafts
        expect(response).to redirect_to(old_url(pdf, "drafts/#{draft.id}"))

        [old_url(pdf), old_url(pdf, "drafts/#{draft.id}")].each do |path|
          get path
          expect(response).to have_http_status(:ok), path
          expect(urls.grep(%r{\A/admin})).to be_empty, path
          expect(urls.grep(%r{\A/manage/attachments/})).not_to be_empty, path
        end
        submit(old_url(pdf, "drafts/#{draft.id}/apply"),
               **confirmation(draft))
        expect(draft.reload).to be_applied
      end
    end
  end
end
