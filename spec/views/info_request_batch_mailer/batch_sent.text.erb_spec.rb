require 'spec_helper'

RSpec.describe "info_request_batch_mailer/batch_sent" do
  let(:batch) do
    FactoryBot.create(
      :info_request_batch,
      title: "Request apostrophe's data"
    )
  end

  def outcomes(skipped = [])
    InfoRequestBatch::Outcomes.new(sent: [], failed: [], unresolved: [],
                                   waiting: [], skipped: skipped)
  end

  before do
    allow(AlaveteliConfiguration).to receive(:site_name).
      and_return("l'Information")
  end

  it "does not add HTMLEntities to the title" do
    assign(:info_request_batch, batch)
    assign(:outcomes, outcomes)
    assign(:unrequestable, [])
    render
    expect(response).
      to include("Your batch request “Request apostrophe's data”")
  end

  it "does not add HTMLEntities to the site name" do
    assign(:info_request_batch, batch)
    assign(:outcomes, outcomes)
    assign(:unrequestable, [])
    render
    expect(response).to match("View your requests on l'Information")
  end

  it "does not add HTMLEntities to unrequestable public body names" do
    body_1 = FactoryBot.create(:public_body, name: "Dave's Test Authority")
    body_2 = FactoryBot.create(:public_body, name: "Jo's Test Authority")
    assign(:info_request_batch, batch)
    assign(:outcomes, outcomes([body_1, body_2]))
    assign(:unrequestable, [body_1, body_2])
    render
    expect(response).
      to include("We couldn’t include Dave's Test Authority, " \
                 "Jo's Test Authority in this batch.")
  end
end
