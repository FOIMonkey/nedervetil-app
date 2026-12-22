require 'spec_helper'

RSpec.describe 'Recovering from account email delivery failures', type: :request do
  include_context 'consider all requests remote'

  let(:origin) { { 'Origin' => "http://#{host}" } }
  let(:address) { 'reader@example.org' }

  def expect_next_step(path)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML5(response.body)
    expect(page.at_css('.page-band__title').text).to eq('Check your email')
    expect(page.at_css("a[href='#{path}'][target='_top']")).to be_present
    expect(page.text).not_to include(address)
    expect(request.env['warden'].user(scope: :user)).to be_nil
  end

  it 'leaves a new account unconfirmed and allows another email' do
    allow(AlaveteliConfiguration).to receive(:read_only_features).and_return([])
    allow_any_instance_of(User).to receive(:send_confirmation_instructions).
      and_raise(IOError, address)
    expect(Rails.logger).to receive(:error).
      with('form_delivery_failed form=signup error=IOError')
    post signup_path, headers: origin,
                      params: { user_signup: { email: address, name: 'Alex' } }
    expect_next_step(new_user_confirmation_path)
    expect(User.find_by!(email: address)).not_to be_confirmed

    allow_any_instance_of(User).to receive(:send_confirmation_instructions).
      and_call_original
    expect do
      post user_confirmation_path, headers: origin,
                                   params: { user: { email: address } }
    end.to change(ActionMailer::Base.deliveries, :size).by(1)
    expect_next_step(new_user_confirmation_path)
  end

  it 'treats a failed confirmation like a request for an unknown address' do
    FactoryBot.create(:unconfirmed_user, email: address)
    allow_any_instance_of(User).to receive(:send_confirmation_instructions).
      and_raise(IOError, address)
    [address, 'other@example.org'].each do |email|
      post user_confirmation_path, headers: origin,
                                   params: { user: { email: email } }
      expect_next_step(new_user_confirmation_path)
    end
  end

  it 'gives the same reset guidance whether or not an account exists' do
    FactoryBot.create(:user, email: address)
    allow_any_instance_of(User).to receive(:send_reset_password_instructions).
      and_raise(Timeout::Error)
    pages = [address, 'other@example.org'].map do |email|
      post password_changes_path,
           params: { password_change_user: { email: email } }, headers: origin
      expect_next_step(new_password_change_path)
      Nokogiri::HTML5(response.body).at_css('.sign-page').text
    end
    expect(pages.uniq.size).to eq(1)
  end

  it 'does not look up invalid addresses or expose registered accounts' do
    expect(User).not_to receive(:find_user_by_email)
    ['a..b@example.org', "\"a\0b\"@example.org"].each do |email|
      post password_changes_path,
           params: { password_change_user: { email: email } }, headers: origin
      expect_next_step(new_password_change_path)
      post user_confirmation_path, headers: origin,
                                   params: { user: { email: email } }
      expect_next_step(new_user_confirmation_path)
    end
    expect(ActionMailer::Base.deliveries).to be_empty
  end

  it 'preserves the previous reset link if replacement delivery fails' do
    user = FactoryBot.create(:user, email: address)
    user.send_reset_password_instructions
    original = user.reload.reset_password_token
    delivery = instance_double(ActionMailer::MessageDelivery)
    allow(AuthenticationMailer).to receive(:reset_password_instructions).
      and_return(delivery)
    allow(delivery).to receive(:deliver_now).and_raise(Net::ProtocolError)
    post password_changes_path,
         params: { password_change_user: { email: address } }, headers: origin
    expect_next_step(new_password_change_path)
    expect(delivery).to have_received(:deliver_now)
    expect(original).to be_present
    expect(user.reload.reset_password_token).to eq(original)
  end

  it 'does not complete an old change to an undeliverable address' do
    account = FactoryBot.create(:user)
    sign_in! account
    token = PendingEmailChange.issue(account, 'new@example.org')
    change = PendingEmailChange.find_by_token(token)
    change.update_column(:new_email, 'old..typo@example.org')
    get confirm_email_change_path(email_token: token)
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include(change.new_email)
    expect(change.reload.consumed_at).to be_nil
  end

  it 'leaves the address unchanged if the confirmation email fails' do
    account = FactoryBot.create(:user)
    sign_in! account
    delivery = instance_double(ActionMailer::MessageDelivery)
    allow(UserMailer).to receive(:changeemail_confirm).and_return(delivery)
    allow(delivery).to receive(:deliver_now).and_raise(IOError)

    fields = { new_email: address, password: 'jonespassword' }
    post signchangeemail_path, params: { signchangeemail: fields },
                               headers: origin

    expect(response).to have_http_status(:ok)
    expect(account.reload.email).not_to eq(address)
    expect(ActionMailer::Base.deliveries.last.to).to eq([account.email])
    expect(response.body).to include('Check your new inbox')
  end

  it 'does not issue a change link when the existing address cannot be notified' do
    account = FactoryBot.create(:user)
    sign_in! account
    delivery = instance_double(ActionMailer::MessageDelivery)
    allow(UserMailer).to receive(:changeemail_requested).and_return(delivery)
    allow(delivery).to receive(:deliver_now).and_raise(IOError)
    expect(UserMailer).not_to receive(:changeemail_confirm)

    fields = { new_email: address, password: 'jonespassword' }
    expect do
      post signchangeemail_path, params: { signchangeemail: fields },
                                 headers: origin
    end.not_to change(PendingEmailChange, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(account.reload.email).not_to eq(address)
    page = Nokogiri::HTML5(response.body)
    expect(page.at_css('#signchangeemail_new_email')['value']).to eq(address)
    expect(page.at_css('#signchangeemail_password')['value']).to be_blank
  end
end
