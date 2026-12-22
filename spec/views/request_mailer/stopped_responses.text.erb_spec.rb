require 'spec_helper'

RSpec.describe 'request_mailer/stopped_responses' do
  it 'asks for the full address without quoting private correspondence' do
    allow(AlaveteliConfiguration).to receive(:site_name).
      and_return("l'Information")
    request = FactoryBot.create(:info_request)
    assign(:info_request, request)
    render
    expect(response).to include("l'Information", '/help/contact',
                                'full email address you replied to')
    [request.title, request.user.name, request.public_body.name,
     request.incoming_email].each do |private_detail|
      expect(response).not_to include(private_detail)
    end
  end
end
