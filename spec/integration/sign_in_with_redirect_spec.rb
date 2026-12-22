require 'spec_helper'

RSpec.describe 'Signing in with a bounded return', local_requests: false do
  include_context 'with production error pages'
  let(:user) { FactoryBot.create(:user) }

  def submit_sign_in_form
    destination = Nokogiri::HTML(response.body).
      at_css('#signin_form input[name="r"]')['value']
    post signin_path, params: {
      r: destination,
      user_signin: { email: user.email, password: 'jonespassword' }
    }, headers: { 'Origin' => "http://#{host}" }
  end

  it 'returns to a public form after signing in from the header' do
    path = new_content_report_path(reason: 'removal_appeal')
    get path
    link = Nokogiri::HTML(response.body).at_css('a.sign_in_link')
    get link['href']
    submit_sign_in_form
    expect(response).to redirect_to(path)
  end

  context 'when following links in notification emails' do
    let(:letter) do
      FactoryBot.create(:info_request_with_incoming,
                        user: user, use_notifications: true)
    end
    let(:reply) { letter.incoming_messages.last }
    let(:batch) { FactoryBot.create(:info_request_batch, :sent, user: user) }
    let(:reply_path) { "/inbox/replies/#{reply.id}" }

    def sign_in_from(path)
      get path
      expect(response).to redirect_to(signin_path(r: path))
      follow_redirect!
      submit_sign_in_form
      expect(response).to redirect_to(path)
      follow_redirect!
    end

    it 'takes the reader back to the exact reply after signing in' do
      mail = RequestMailer.new_response(letter, reply)
      url = URI.parse(mail.body.decoded[%r{https?://\S+}])
      expect(url.request_uri).to eq(reply_path)
      sign_in_from(url.request_uri)
      expect(response).to redirect_to(
        show_request_path(letter.url_title, anchor: "incoming-#{reply.id}")
      )
      expect(response.headers['Cache-Control']).to include('no-store')
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(id="incoming-#{reply.id}"))
    end

    it 'opens the request from a reminder' do
      sign_in_from("/inbox/requests/#{letter.id}")
      expect(response).to redirect_to(show_request_path(letter.url_title))
    end

    it 'opens the follow-up form without sending the reminder' do
      record = FactoryBot.create(:info_request, user: user)
      expect do
        sign_in_from("/inbox/followups/#{record.id}")
        expect(response).
          to redirect_to(new_request_followup_path(record.url_title))
        follow_redirect!
        expect(response).to have_http_status(:ok)
      end.not_to change(OutgoingMessage, :count)
    end

    it 'opens the batch without asking a signed-in reader to sign in again' do
      sign_in(user)
      get "/inbox/batches/#{batch.id}"
      expect(response).to redirect_to(info_request_batch_path(batch))
    end

    it 'returns to the email settings' do
      sign_in_from(profile_emails_path)
      expect(response).to have_http_status(:ok)
    end

    it 'keeps the destination private until sign-in, even for an old link' do
      [reply_path, '/inbox/replies/999999999'].each do |path|
        get path
        expect(response).to redirect_to(signin_path(r: path))
        expect(response.headers['Cache-Control']).to include('no-store')
        expect(response.headers['X-Robots-Tag']).to include('noindex')
      end
    end

    it 'does not disclose a title or redirect a different reader' do
      sign_in(FactoryBot.create(:user))
      paths = [reply_path, "/inbox/requests/#{letter.id}",
               "/inbox/followups/#{letter.id}", "/inbox/batches/#{batch.id}"]
      paths.each do |path|
        get path
        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(letter.title)
        expect(response.body).not_to include(batch.title)
      end
    end

    it 'checks the latest visibility of the reply and its request' do
      sign_in(user)
      reply.update!(prominence: 'hidden')
      get reply_path
      expect(response).to have_http_status(:not_found)
      letter.update!(prominence: 'hidden')
      get "/inbox/requests/#{letter.id}"
      expect(response).to have_http_status(:not_found)
    end

    it 'accepts only the defined inbox destinations with a numeric id' do
      normalize = Authentication::ReturnPath.method(:normalize)
      expect(normalize.call("#{reply_path}?token=private")).to eq(reply_path)
      %w[/inbox/other/1 /inbox/requests/-2 /inbox/replies/0
         /inbox/batches/x /inbox/replies/123#private].each do |path|
        expect(normalize.call(path)).to eq(Authentication::ReturnPath::DEFAULT)
      end
    end
  end

  it 'opens a private request belonging to the authenticated account' do
    request = FactoryBot.create(:info_request, user: user)
    get signin_path, params: { r: show_request_path(request.url_title) }
    submit_sign_in_form
    expect(response).to redirect_to(show_request_path(request.url_title))
    follow_redirect!
    expect(response).to have_http_status(:ok)
  end

  it 'still enforces ownership at the returned page' do
    request = FactoryBot.create(:info_request)
    get signin_path, params: { r: show_request_path(request.url_title) }
    submit_sign_in_form
    follow_redirect!
    expect(response).to have_http_status(:not_found)
  end

  it 'uses the safe default for an external or admin destination' do
    ['https://example.invalid/malicious', '//example.invalid',
     '/admin/users'].each do |path|
      get signin_path, params: { r: path }
      submit_sign_in_form
      expect(response).to redirect_to(Authentication::ReturnPath::DEFAULT)
    end
  end

  it 'consumes the destination once after full authentication' do
    get signin_path, params: { r: help_about_path }
    submit_sign_in_form
    expect(response).to redirect_to(help_about_path)
    post signout_path
    sign_in(user)
    expect(response).to redirect_to(Authentication::ReturnPath::DEFAULT)
  end
end
