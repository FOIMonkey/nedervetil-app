require 'spec_helper'

RSpec.describe 'user_mailer/changeemail_confirm' do
  it 'names the site and links to confirmation without naming the owner' do
    allow(AlaveteliConfiguration).to receive(:site_name).
      and_return("l'Information")
    assign(:url, 'https://example.test/confirm')
    assign(:name, 'River Example')
    assign(:old_email, "a'b@example.com")
    assign(:new_email, "c'd@example.com")
    render
    expect(response).to include("l'Information", 'https://example.test/confirm')
    expect(response).not_to include('River Example')
    expect(response).not_to include('example.com')
  end
end
