require 'spec_helper'

RSpec.describe 'Registration limits', type: :request do
  include_context 'consider all requests remote'

  let(:origin) { { 'Origin' => "http://#{host}" } }
  let(:signup) { { email: 'example@example.org', name: 'Alex Example' } }
  let(:counts) { [] }

  before do
    allow(AlaveteliConfiguration).to receive(:read_only_features).and_return([])
    allow(Users::RegistrationsController.cache_store).
      to receive(:increment).and_wrap_original do |original, key, *rest, **opts|
        counts << key
        original.call(key, *rest, **opts)
      end
  end

  def submit(fields = signup)
    post signup_path, params: { user_signup: fields }, headers: origin
  end

  it 'only counts failed checks and incomplete forms against the IP' do
    allow(Turnstile).to receive(:check).and_return(:failed)
    submit
    expect(response).to have_http_status(:unprocessable_content)
    allow(Turnstile).to receive(:check).and_return(:passed)
    submit(signup.merge(name: ''))
    expect(response).to have_http_status(:unprocessable_content)
    expect(counts.grep(/signup-ip/).size).to eq(2)
    expect(counts.grep(/signup-email|signup-site/)).to be_empty

    submit
    expect(response).to have_http_status(:ok)
    expect(counts.grep(/signup-email/).size).to eq(1)
    expect(counts.grep(/signup-site/).size).to eq(1)
  end

  ['bad<name>@example.org', 'a,b@example.org', 'a..b@example.org',
   'é@example.org', "\"a\0b\"@example.org"].each_with_index do |email, i|
    it "rejects undeliverable address #{i + 1} before charging the site" do
      allow(Turnstile).to receive(:check).and_return(:passed)
      expect { submit(signup.merge(email: email)) }.not_to change(User, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(counts.grep(/signup-site|signup-email/)).to be_empty
      expect(ActionMailer::Base.deliveries).to be_empty
    end
  end

  it 'does not count a file submitted as a name' do
    allow(Turnstile).to receive(:check).and_return(:passed)
    file = Rack::Test::UploadedFile.new(Rails.root.join('README.md'),
                                        'text/plain')
    expect { submit(signup.merge(name: file)) }.not_to change(User, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(counts.grep(/signup-site|signup-email/)).to be_empty
  end

  it 'refuses an incomplete form without using the shared allowance' do
    submit('incomplete')
    expect(response).to have_http_status(:unprocessable_content)
    expect(counts.grep(/signup-site/)).to be_empty
  end

  it 'rejects a name that cannot be used on outgoing mail' do
    allow(Turnstile).to receive(:check).and_return(:passed)
    expect { submit(signup.merge(name: "River\nExample")) }.
      not_to change(User, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(counts.grep(/signup-site/)).to be_empty
  end

  it 'still caps attempts from one source when the check fails' do
    allow(Turnstile).to receive(:check).and_return(:failed)
    6.times { submit }
    expect(response).to have_http_status(:too_many_requests)
    expect(counts.grep(/signup-site/)).to be_empty
  end

  it 'still caps a valid submission when the site is at capacity' do
    allow(Turnstile).to receive(:check).and_return(:passed)
    allow(Users::RegistrationsController.cache_store).to receive(:increment).
      with(/signup-site/, anything, anything).and_return(31)
    expect { submit }.not_to change(User, :count)
    expect(response).to have_http_status(:too_many_requests)
  end
end
