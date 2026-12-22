require 'spec_helper'

RSpec.describe 'Authority change request pages', type: :request do
  let(:page) { Nokogiri::HTML(response.body) }

  def change_request_form
    page.at_css("form[action='#{change_request_path}']")
  end

  describe 'GET new' do
    before do
      allow(Turnstile).to receive_messages(configured?: true,
                                           site_key: 'site-key')
    end

    it 'shows the form' do
      get new_change_request_path
      expect(response).to have_http_status(:ok)
      expect(change_request_form).to be_present
      expect(response.body).to include('Ask us to add an authority')
      expect(page.at_css('input[name="public_body_change_request' \
                         '[public_body_name]"]')).to be_present
    end

    it 'gives every input its own label and associates the two hints' do
      get new_change_request_path
      form = change_request_form
      fields = form.css('input:not([type=hidden]):not([type=submit]), textarea')
      fields.each do |field|
        expect(form.at_css("label[for='#{field['id']}']")).to be_present
      end
      %w[source_url public_body_email].each do |name|
        field = form.at_css("#public_body_change_request_#{name}")
        hint = field['aria-describedby']
        expect(hint).to be_present
        expect(form.at_css("##{hint}")).to be_present
      end
    end

    it 'keeps the chosen authority on the sign-in link' do
      body = FactoryBot.create(:public_body)
      path = new_change_request_body_path(body.url_name)
      get path

      link = change_request_form.at_css('a')
      expect(link['href']).to eq(signin_path(r: path))
      expect(Authentication::ReturnPath.normalize(path)).to eq(path)
    end

    it 'asks a signed-out visitor for the person check' do
      get new_change_request_path
      expect(page.at_css('.cf-turnstile')).to be_present
    end

    it 'names the person check as the controller checks it' do
      get new_change_request_path
      expect(response.body).to include('data-action="change_request"')
    end

    it 'does not ask someone signed in for the person check' do
      sign_in FactoryBot.create(:user)
      get new_change_request_path
      expect(change_request_form).to be_present
      # Only a signed-out visitor is asked for a name.
      expect(page.at_css('input[name="public_body_change_request' \
                         '[user_name]"]')).to be_nil
      expect(page.at_css('.cf-turnstile')).to be_nil
    end
  end

  describe 'POST create' do
    let(:email) { 'test@example.com' }
    let(:change_request_params) do
      { user_email: email,
        user_name: 'Test User',
        public_body_name: 'New Body',
        public_body_email: 'new_body@example.com',
        notes: 'Please',
        source_url: 'http://www.example.com',
        comment: '' }
    end

    def submit(params = change_request_params)
      post change_request_path,
           params: { public_body_change_request: params }
    end

    it 'leaves suggestions out of the request log' do
      filter = ActiveSupport::ParameterFilter.new(
        Rails.application.config.filter_parameters
      )
      key = 'public_body_change_request'
      expect(filter.filter(key => change_request_params)).
        to eq(key => '[FILTERED]')
    end

    it 'does not save or send suggestions during maintenance' do
      allow(AlaveteliConfiguration).to receive(:read_only).and_return('Pause')
      expect { submit }.not_to change(PublicBodyChangeRequest, :count)
      expect(response).to redirect_to(frontpage_url)
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it 'checks a filled honeypot before permitting text fields' do
      expect { submit(change_request_params.merge(comment: ['filled'])) }.
        not_to change(PublicBodyChangeRequest, :count)
      expect(response).to redirect_to(frontpage_url)
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it 'should send an email to the site contact address' do
      expect { submit }.to change(PublicBodyChangeRequest, :count).by(1)
      change_request_id = PublicBodyChangeRequest.last.id
      deliveries = ActionMailer::Base.deliveries
      expect(deliveries.size).to eq(1)
      mail = deliveries[0]
      expect(mail.subject).to match(/Add authority - New Body/)
      expect(mail.header['Reply-To'].to_s).to include(email)
      expect(mail.to).to include('postmaster@localhost')
      expect(mail.body).to include('new_body@example.com')
      expect(mail.body).to include('New Body')
      expect(mail.body).to include('Please')
      expect(mail.body).to include(
        'http://test.host/admin/bodies/new?change_request_id=' \
        "#{change_request_id}"
      )
      expect(mail.body).to include(
        "http://test.host/admin/change_requests/#{change_request_id}/edit"
      )
    end

    it 'checks a signed-out visitor is a person' do
      expect(Turnstile).to receive(:check).
        with(anything, hash_including(action: 'change_request')).
        and_return(:passed)
      submit
      expect(response).to redirect_to(frontpage_url)
    end

    it 'does not check someone signed in' do
      sign_in FactoryBot.create(:user)
      expect(Turnstile).not_to receive(:check)
      expect { submit }.to change(PublicBodyChangeRequest, :count).by(1)
      expect(response).to redirect_to(frontpage_url)
    end

    it 'refuses, and tells the admins, when the person check can’t answer' do
      allow(Turnstile).to receive(:check).and_return(:unavailable)
      expect { submit }.not_to change(PublicBodyChangeRequest, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(change_request_form).to be_present
      expect(page.text).to include("can't check this form")
      expect(ActionMailer::Base.deliveries.map(&:subject).join).
        to include("Turnstile couldn't check the change_request form")
    end

    it 're-renders the form, sending nothing, if the person check fails' do
      allow(Turnstile).to receive(:check).and_return(:failed)
      expect { submit }.not_to change(PublicBodyChangeRequest, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(change_request_form).to be_present
      expect(page.text).to include("couldn't confirm that you're a person")
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it 'keeps a saved suggestion in the admin queue if the alert fails' do
      allow_any_instance_of(PublicBodyChangeRequest).
        to receive(:send_message).and_raise(IOError, email)
      failure = /form_delivery_failed form=change_request id=\d+ error=IOError/
      expect(Rails.logger).to receive(:error).with(failure)
      expect { submit }.to change(PublicBodyChangeRequest, :count).by(1)
      expect(PublicBodyChangeRequest.last.is_open).to be(true)
      expect(response).to redirect_to(frontpage_url)
      expect(flash[:notice]).to include('received')
    end

    it 'shows the title and entered notes beside the correction' do
      submit(change_request_params.merge(user_name: "Sam\nExample"))
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('.page-band__title').text).
        to include('Ask us to add an authority')
      field = page.at_css('#public_body_change_request_user_name')
      expect(field['aria-invalid']).to eq('true')
      expect(field['aria-describedby']).to eq('errorExplanation')
      expect(page.at_css('textarea').text).to include('Please')
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it 'should show a notice' do
      submit
      expect(flash[:notice]).to eq('We’ve received your suggestion. Thank you.')
    end

    it 'should redirect to the frontpage' do
      submit
      expect(response).to redirect_to frontpage_url
    end

    it 'has rudimentary spam protection' do
      expect { submit(change_request_params.merge(comment: 'I AM A SPAMBOT')) }.
        not_to change(PublicBodyChangeRequest, :count)

      expect(response).to redirect_to(frontpage_path)
      expect(ActionMailer::Base.deliveries.size).to eq(0)
    end

    context 'when handling a request for an update to an existing authority' do
      let(:public_body) { FactoryBot.create(:public_body) }
      let(:change_request_params) do
        { user_email: email,
          user_name: 'Test User',
          public_body_id: public_body.id,
          public_body_email: 'new_body@example.com',
          notes: 'Please',
          source_url: 'http://www.example.com',
          comment: '' }
      end

      it 'should send an email to the site contact address' do
        submit
        change_request_id = PublicBodyChangeRequest.last.id
        deliveries = ActionMailer::Base.deliveries
        expect(deliveries.size).to eq(1)
        mail = deliveries[0]
        expect(mail.subject).
          to match(/Update email address - #{public_body.name}/)
        expect(mail.header['Reply-To'].to_s).to include(email)
        expect(mail.to).to include('postmaster@localhost')
        expect(mail.body).to include('new_body@example.com')
        expect(mail.body).to include(public_body.name)
        expect(mail.body).to include('Please')
        expect(mail.body).to include('http://test.host/admin/bodies/' \
          "#{public_body.id}/edit?change_request_id=#{change_request_id}")
        expect(mail.body).to include('http://test.host/admin/' \
          "change_requests/#{change_request_id}/edit")
      end

      it 'should show a notice' do
        submit
        expect(flash[:notice]).to include('received your suggestion')
      end

      it 'should redirect to the frontpage' do
        submit
        expect(response).to redirect_to frontpage_url
      end
    end
  end
end
