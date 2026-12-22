require 'spec_helper'

RSpec.describe "request_mailer/new_response" do
  let(:incoming_message) { FactoryBot.create(:incoming_message) }
  let(:request) { incoming_message.info_request }

  before do
    allow(AlaveteliConfiguration).to receive(:site_name).
      and_return("l'Information")
  end

  it 'renders names and titles as plain text and links to the reply once' do
    request.public_body.update!(name: "Apostrophe's Council")
    request.update!(title: "Who's who & why")
    assign(:info_request, request)
    assign(:incoming_message, incoming_message)
    render
    expect(response).to include("Apostrophe's Council", "Who's who & why",
                                "l'Information")
    expect(response).to include("/inbox/replies/#{incoming_message.id}")
    expect(response.scan('update the status').size).to eq(1)
    expect(response).not_to include('publish')
  end
end
