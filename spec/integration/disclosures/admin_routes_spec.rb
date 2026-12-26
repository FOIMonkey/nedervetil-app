require 'spec_helper'

RSpec.describe 'Admin document routes' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include SettingsHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'
  include_context 'with visitors who are not admins'

  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:admin) { FactoryBot.create(:admin_user, name: 'Avery Admin') }
  let(:info_request) do
    FactoryBot.create(:info_request, user: owner, title: 'Gritting routes')
  end
  let!(:document) do
    delivered_document(info_request, 'gritting.txt', 'text/plain',
                       "Gritting runs: 14\nWard: North Lane\n", by: owner)
  end
  let(:queue) { '/admin/documents/review' }
  let(:actions) { %w[publish erase] }
  let(:manage) { "/admin/documents/#{document.public_id}/manage" }

  def admin_url(action)
    "/admin/documents/#{document.public_id}/#{action}"
  end

  def old_url(action)
    "/documents/#{document.public_id}/#{action}"
  end

  def expect_nothing_done(state, message = nil)
    expect(document.reload.state).to eq(state), message
    expect(document).not_to be_erased, message
    expect(Disclosures::DocumentWork.where(document: document)).
      to be_empty, message
  end

  # Verify moved endpoints do not replay POSTs via 307/308.
  def expect_no_replay(message = nil)
    expect([307, 308]).not_to include(response.status), message
  end

  def form(action)
    Nokogiri::HTML(response.body).at_css("form[action='#{action}']")
  end

  def token(form)
    form.at_css('[name=authenticity_token]')['value']
  end

  describe 'the review queue' do
    before { Disclosures::ReviewSubmission.submit!(document, user: owner) }

    it 'opens for an admin, with the review link marked as current' do
      sign_in(admin)
      get queue
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(document.title)
      expect(response.headers['X-Robots-Tag']).to include('noindex')
      current = Nokogiri::HTML(response.body).
        css("a[href='#{queue}'][aria-current='page']")
      expect(current.map { |link| link.text.squish }).
        to include('Documents', 'Review queue')

      head queue
      expect(response).to have_http_status(:ok)
      expect(response.body).to be_empty
    end

    it 'stays closed to everyone else' do
      visitors.each do |who, arrive|
        arrive.call
        [queue, "#{queue}/", "#{queue}.html", "#{queue}.json"].each do |path|
          get path
          expect(response).not_to have_http_status(:ok), "#{who}: #{path}"
          expect(response.body).not_to include(document.title)
        end
        head queue
        expect(response).not_to have_http_status(:ok), who
      end
    end

    it 'is only a redirect at its old URL, whoever asks' do
      people = visitors.merge('an admin' => -> { sign_in(admin) })
      endings = ['', '/', '.html', '.json', '?page=2']
      requests = %i[get head].product(endings)
      people.each do |who, arrive|
        arrive.call
        requests.each do |verb, ending|
          public_send(verb, "/documents/review#{ending}")
          expect(response).to have_http_status(:found), "#{who}: #{ending}"
          expect(response).to redirect_to(queue)
          expect(response.body).not_to include(document.title)
        end
      end
    end

    it 'does not open through an encoded or relative form of its old URL' do
      sign_in(admin)
      %w[/documents/%72eview /documents//review /documents/./review
         /documents/yours/../review /documents/Review].each do |path|
        get path
        expect(response).not_to have_http_status(:ok), path
        expect(response.body).not_to include(document.title)
      end
    end

    it 'does not open when a form post asks to be treated as a GET' do
      sign_in(admin)
      post '/documents/review', params: { _method: 'get' }
      expect(response).to redirect_to(queue)
      expect_no_replay
      post '/documents/review', headers: { 'X-HTTP-Method-Override' => 'GET' }
      expect(response).to redirect_to(queue)
      expect_no_replay
    end
  end

  describe 'asking for review at the shared URL' do
    let!(:document) { nil }
    let(:attachment) do
      message = AttachmentFixtures.deliver(
        info_request, [['depots.txt', 'text/plain', "Depots: 3\n"]]
      )
      file_in(message, 'depots.txt').tap { |file| read_by_analyzer(file) }
    end
    let(:fields) do
      { attachment_id: attachment.id, kind: 'released_records' }
    end

    include_context 'with the publish flow off'

    it 'still takes a requester’s form, with its own CSRF token' do
      attachment
      suggest_documents
      with_csrf_checks do
        sign_in(owner)
        get "/request/#{info_request.url_title}"
        ask = Nokogiri::HTML(response.body).
          css("form[action='/documents/review']").find do |found|
            found.at_css('[name=attachment_id]')&.[]('value') ==
              attachment.id.to_s
          end
        expect(ask).to be_present
        expect do
          post '/documents/review',
               params: fields.merge(authenticity_token: token(ask))
        end.to change(Disclosures::Document, :count).by(1)
      end
      made = Disclosures::Document.find_by!(foi_attachment: attachment)
      expect(response).to redirect_to("/documents/#{made.public_id}/manage")
      expect(Disclosures::ReviewSubmission.pending?(made)).to be(true)
      follow_redirect!
      expect(response).to have_http_status(:ok)
    end

    it 'makes nothing when the post asks to be treated as another method' do
      attachment
      sign_in(owner)
      %w[get head put patch delete].each do |verb|
        expect do
          post '/documents/review', params: fields.merge(_method: verb)
        end.not_to change(Disclosures::Document, :count), verb
        expect_no_replay(verb)
      end
    end
  end

  describe 'publishing and erasing' do
    def fields
      seen_params(document).merge(confirm: '1')
    end

    it 'is refused to everyone but an admin' do
      visitors.each do |who, arrive|
        actions.each do |action|
          arrive.call
          post admin_url(action), params: fields
          expect(response).to have_http_status(:not_found), "#{who}: #{action}"
          expect_nothing_done('draft', "#{who}: #{action}")
        end
      end
    end

    it 'works from the current forms, each with a token for its own URL' do
      with_csrf_checks do
        sign_in(admin)
        get manage
        publish_form = form(admin_url('publish'))
        submit_work admin_url('publish'),
                    params: form_fields(admin_url('publish')).
                      merge(authenticity_token: token(publish_form))
        expect(response).to redirect_to(manage)
        expect(document.reload).to be_listed

        get manage
        erase_form = form(admin_url('erase'))
        post admin_url('erase'),
             params: { authenticity_token: token(erase_form), confirm: '1' }
        expect(response).to redirect_to(manage)
        expect(document.reload).to be_erased
      end
    end

    it 'refuses a missing token and one made for another form' do
      publish(document, by: admin)
      with_csrf_checks do
        sign_in(admin)
        get manage
        borrowed = token(form(admin_url('withdraw')))
        [nil, borrowed].each do |value|
          actions.each do |action|
            post admin_url(action),
                 params: fields.merge(authenticity_token: value).compact
            expect(response).to have_http_status(:unprocessable_content)
            expect_nothing_done('published', action)
          end
        end
      end
    end

    it 'has no GET, so a link or a method override can’t trigger it' do
      sign_in(admin)
      actions.each do |action|
        [admin_url(action), old_url(action)].each do |path|
          get path, params: fields
          expect(response).to have_http_status(:not_found), path
          post path, params: fields.merge(_method: 'get')
          expect(response).to have_http_status(:not_found), path
          expect_nothing_done('draft', path)
        end
      end
    end
  end

  describe 'publish and erase forms from before the actions moved' do
    def variants(action)
      ['', '/', '.html', '.json'].map { |ending| old_url(action) + ending }
    end

    def old_form(path)
      seen_params(document).merge(confirm: '1').tap do
        expect(path).to start_with('/documents/')
      end
    end

    it 'does nothing and leads an admin to the current page' do
      publish(document, by: admin)
      Disclosures::Publication.new(document, user: admin).
        withdraw!(reason: 'Synthetic')
      sign_in(admin)
      actions.each do |action|
        variants(action).each do |path|
          expect { post path, params: old_form(path) }.
            not_to have_enqueued_job(Disclosures::PublishJob)
          expect_no_replay(path)
          expect_nothing_done('withdrawn', path)
        end

        post old_url(action), params: old_form(old_url(action))
        expect(response).to have_http_status(:see_other)
        expect(response).to redirect_to(manage)
        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('nothing was changed')
        expect(form(admin_url(action))).to be_present
      end
    end

    it 'does nothing for anyone else, and says nothing about the document' do
      visitors.each do |who, arrive|
        actions.each do |action|
          arrive.call
          variants(action).each do |path|
            post path, params: old_form(path)
            expect(response.status).to be_in([404, 406]), "#{who}: #{path}"
            expect(response.body).not_to include(document.title)
            expect_nothing_done('draft', "#{who}: #{path}")
          end
        end
      end
    end

    it 'keeps refusing a request without a CSRF token' do
      with_csrf_checks do
        sign_in(admin)
        actions.each do |action|
          post old_url(action), params: old_form(old_url(action))
          expect(response).to have_http_status(:unprocessable_content)
          expect_nothing_done('draft', action)
        end
      end
    end
  end

  describe 'making a document from a file in a reply' do
    let(:source) do
      message = AttachmentFixtures.deliver(
        info_request, [['salt.csv', 'text/csv', "Ward,Tonnes\nNorth,90\n"]]
      )
      message.get_attachments_for_display.
        find { |file| file.filename == 'salt.csv' }
    end
    let(:made) do
      Disclosures::Document.where(foi_attachment_id: source.id)
    end
    let(:choice) { { attachment_id: source.id, kind: 'released_records' } }

    def make_forms
      2.times do
        get "/request/#{info_request.url_title}"
        perform_enqueued_jobs(only: Disclosures::SuggestJob)
      end
      Nokogiri::HTML(response.body).css('form.documents-panel__make').
        select { |form| form.at_css("[value='#{source.id}']") }
    end

    before { source }

    it 'posts an admin’s form to /admin and opens the document there' do
      with_csrf_checks do
        sign_in(admin)
        forms = make_forms
        expect(forms.map { |form| form['action'] }.uniq).
          to eq(['/admin/documents'])
        post '/admin/documents',
             params: choice.merge(authenticity_token: token(forms.first))
        expect(made.count).to eq(1)
        expect(response).to redirect_to(
          "/admin/documents/#{made.first.public_id}/manage"
        )
      end
    end

    it 'is closed to everyone else under /admin' do
      visitors.each do |who, arrive|
        arrive.call
        post '/admin/documents', params: choice
        expect(response).to have_http_status(:not_found), who
        expect(made).to be_empty, who
      end
    end

    it 'makes nothing from an admin’s form for the requester’s URL' do
      sign_in(admin)
      post '/documents', params: choice
      expect(response).to have_http_status(:see_other)
      expect(response).
        to redirect_to("/request/#{info_request.url_title}")
      expect(flash[:error]).to include('nothing was changed')
      expect(made).to be_empty
    end

    it 'still makes one for the requester at their own URL' do
      sign_in(owner)
      post '/documents', params: choice
      expect(made.count).to eq(1)
      expect(response).
        to redirect_to("/documents/#{made.first.public_id}/manage")
    end
  end

  describe 'an admin at a requester’s document URL' do
    before { sign_in(admin) }

    it 'is led to the same page under /admin' do
      %w[manage edit].each do |page|
        get old_url(page)
        expect(response).to redirect_to(admin_url(page))
      end
    end

    it 'has nothing done by a form, and is shown the current page' do
      publish(document, by: admin)
      title = document.reload.title
      [[:patch, 'manage', { document: { title: 'Changed' } }],
       [:delete, 'manage', { confirm: '1' }],
       [:post, 'withdraw', { reason: 'Synthetic' }]].
        each do |verb, action, sent|
          public_send(verb, old_url(action), params: sent)
          expect(response).to have_http_status(:see_other), action
          expect(response).to redirect_to(manage)
          expect(flash[:error]).to include('nothing was changed')
          expect_nothing_done('published', action)
          expect(document.title).to eq(title)
        end
    end
  end

  describe 'a requester’s own actions' do
    let(:reply) do
      { url_title: info_request.url_title,
        message_id: document.incoming_message_id }
    end

    it 'publishes, follows the work and withdraws without an admin URL' do
      with_csrf_checks do
        check = publish_reply_check_path(**reply)
        sign_in(owner)
        get_check(check)
        share = form(check)
        post check, params: form_fields(check).
          merge(authenticity_token: token(share))
        expect(response).to have_http_status(:see_other)
        work = response.location
        expect(work).to include("/request/#{info_request.url_title}/publish/")

        2.times do
          get work, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
          expect(response).to have_http_status(:ok)
          expect(response.media_type).to eq('text/vnd.turbo-stream.html')
        end
        get publish_reply_status_path(**reply)
        expect(response).to have_http_status(:ok)

        perform_enqueued_jobs(only: Disclosures::PublishJob)
        get work
        expect(response).to redirect_to(publish_reply_published_path(**reply))
        expect(document.reload).to be_listed

        get old_url('manage')
        expect(response).to have_http_status(:ok)
        withdrawal = form(old_url('withdraw'))
        post old_url('withdraw'),
             params: { authenticity_token: token(withdrawal),
                       reason: 'Synthetic' }
        expect(document.reload).to be_withdrawn
      end
    end
  end
end
