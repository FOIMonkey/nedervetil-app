require 'spec_helper'

RSpec.describe "notification_mailer/very_overdue_notification" do
  let(:body) { FactoryBot.create(:public_body, name: "Apostrophe's") }
  let(:request) do
    FactoryBot.create(:info_request,
                      public_body: body,
                      title: "Request apostrophe's data")
  end

  before do
    allow(AlaveteliConfiguration).to receive(:site_name).
      and_return("l'Information")
  end

  it "does not add HTMLEntities to the FOI law title" do
    allow(request).to receive(:legislation).and_return(
      FactoryBot.build(:legislation, short: "Test's Law")
    )
    assign(:info_request, request)
    render
    expect(response).to match("your Test's Law request")
  end

  it "does not add HTMLEntities to the request title" do
    assign(:info_request, request)
    render
    expect(response).to match("your FOI request “Request apostrophe's data”")
  end

  it "does not add HTMLEntities to the public body name" do
    assign(:info_request, request)
    render
    expect(response).to include("Apostrophe's still hasn’t answered")
    expect(response).to include('ask them to review the delay')
  end

  it "does not add HTMLEntities to the site name" do
    assign(:info_request, request)
    render
    expect(response).to match("through l'Information")
  end
end
