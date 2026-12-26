require 'spec_helper'

RSpec.describe 'Sharing a reply when an admin hides a file', type: :request do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  let(:owner) { FactoryBot.create(:user) }
  let(:admin) { FactoryBot.create(:admin_user) }
  let(:info_request) { FactoryBot.create(:info_request, user: owner) }
  let(:message) do
    AttachmentFixtures.deliver(
      info_request,
      [['routes.txt', 'text/plain', "Bus 17 to Town Hall\n" * 8],
       ['fleet.txt', 'text/plain', "Buses in service: 22\n" * 8]],
      text: 'Please see the two files.'
    )
  end
  let(:routes) { file_in(message, 'routes.txt') }
  let(:fleet) { file_in(message, 'fleet.txt') }
  let(:args) { { url_title: info_request.url_title, message_id: message.id } }
  let(:choices) { publish_reply_path(**args) }
  let(:check) { publish_reply_check_path(**args) }
  let(:documents) do
    Disclosures::Document.where(incoming_message_id: message.id)
  end
  let(:document) { document_from_attachment(routes, by: owner) }
  let(:manage) { disclosure_manage_document_path(document) }
  let(:approve) { admin_disclosure_publish_document_path(document) }

  def change_visibility(value)
    sign_in(admin)
    details = { prominence: value, prominence_reason: 'Check before sharing' }
    patch admin_foi_attachment_prominence_path(routes),
          params: { foi_attachment: details }
    expect(flash[:notice]).to eq('Prominence updated.')
    expect(routes.reload.prominence).to eq(value)
  end

  def review
    Disclosures::ReviewSubmission.submit!(document, user: owner)
    sign_in(admin)
    document_request(:get, manage)
    form_fields(approve)
  end

  def queue
    Disclosures::ReviewQueue.new(Ability.new(admin)).drafts.map(&:document)
  end

  def expect_private_draft
    expect(document.reload).to be_draft
    expect(routes.reload.prominence).to eq('hidden')
    expect(document.events.where(action: 'published')).to be_empty
    reset!
    [disclosure_document_path(document),
     disclosure_document_download_path(document)].each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end
  end

  before do
    message
    suggest_documents
    files = Disclosures::Suggestion.where(foi_attachment_id: [routes, fleet])
    expect(files.pluck(:suggestion)).
      to eq(%w[released_records released_records])
  end

  shared_examples 'sharing visible files only' do
    it 'keeps the hidden file out of the chooser and Share all' do
      change_visibility('hidden')
      sign_in(owner)
      get choices
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include('routes.txt')
      expect(response.body).to include('fleet.txt')
      post choices, params: { all: '1' }
      expect(documents.pluck(:foi_attachment_id)).to eq([fleet.id])
      get_check(check)
      expect(response.body).not_to include('routes.txt')
      submit_work check, params: form_fields(check)
      expect(documents.sole).to be_listed
      expect(routes.reload.prominence).to eq('hidden')
    end

    it 'does not make a draft from a stale manual selection' do
      sign_in(owner)
      get choices
      expect(response.body).to include('routes.txt')
      change_visibility('hidden')
      sign_in(owner)
      post choices, params: { files: { routes.id => 'released_records' } }
      expect(documents).to be_empty
    end

    it 'keeps an existing draft out of the check page and an old form' do
      document
      sign_in(owner)
      get_check(check)
      fields = form_fields(check)
      get disclosure_your_documents_path
      expect(response.body).to include(document.public_id)
      change_visibility('hidden')
      sign_in(owner)
      [publish_reply_read_path(**args, id: document),
       publish_reply_redact_path(**args, id: document)].each do |url|
        get url
        expect(response).to have_http_status(:not_found), url
      end
      [disclosure_your_documents_path, check,
       publish_reply_status_path(**args)].each do |url|
        get url
        expect(response).to have_http_status(:ok), url
        expect(response.body).not_to include('routes.txt')
        expect(response.body).not_to include(document.public_id)
      end
      post check, params: fields
      expect(response).to have_http_status(:not_found)
      expect_private_draft
    end
  end

  include_examples 'sharing visible files only'

  context 'when the requester also has admin access' do
    let(:owner) { FactoryBot.create(:admin_user, name: 'Alex Requester') }

    include_examples 'sharing visible files only'

    it 'keeps a hidden reply out of sharing' do
      message.update!(prominence: 'hidden', prominence_reason: 'Check reply')
      sign_in(owner)
      get choices
      expect(response).to have_http_status(:not_found)
    end
  end

  it 'keeps the original suggestion but drops the admin’s Make buttons' do
    row = Disclosures::Suggestion.find_by!(foi_attachment_id: routes.id)
    change_visibility('hidden')
    get show_request_path(url_title: info_request.url_title)
    panel = Nokogiri::HTML(response.body).at_css('[data-documents-panel]')
    expect(panel.text).not_to include('routes.txt')
    expect(panel.text).to include('fleet.txt')

    change_visibility('requester_only')
    sign_in(owner)
    get choices
    expect(response.body).to include('routes.txt')
    expect(row.reload.fresh?(routes)).to be(true)
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
  end

  it 'stops a requester publication already in the queue' do
    document
    sign_in(owner)
    get_check(check)
    post check, params: form_fields(check)
    expect(response).to have_http_status(:see_other)
    change_visibility('hidden')
    perform_enqueued_jobs(only: Disclosures::PublishJob)
    work = Disclosures::DocumentWork.find_by!(document: document,
                                              kind: 'publish')
    expect(work.status).to eq('failed')
    expect_private_draft
  end

  it 'pauses a pending review while hidden' do
    review
    expect(queue).to include(document)
    change_visibility('hidden')
    expect(queue).not_to include(document)
    get admin_disclosure_document_reviews_path
    expect(response.body).not_to include(manage)
    change_visibility('requester_only')
    expect(queue).to include(document)
    expect(document.reload).to be_draft
    document_request(:get, manage)
    submit_work approve, params: form_fields(approve)
    expect(document.reload).to be_listed
  end

  it 'refuses a review opened before the hide' do
    fields = review
    change_visibility('hidden')
    submit_work approve, params: fields
    expect_private_draft
  end

  it 'stops an approval already in the queue' do
    fields = review
    document_request(:post, approve, params: fields)
    expect(response).to have_http_status(:see_other)
    change_visibility('hidden')
    perform_enqueued_jobs(only: Disclosures::PublishJob)
    work = Disclosures::DocumentWork.find_by!(document: document,
                                              kind: 'admin_publish')
    expect(work.status).to eq('failed')
    expect_private_draft
  end

  it 'keeps a never-published hidden file out of a new approval' do
    review
    change_visibility('hidden')
    document_request(:get, manage)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Only admins can see this file.')
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("form[action='#{approve}']")).to be_nil
    expect(page.at_css("a[href='#{edit_admin_foi_attachment_path(routes)}']")).
      to be_present
    submit_work approve, params: seen_params(document)
    expect(response).to have_http_status(:not_found)
    expect do
      Disclosures::Publication.new(document, user: admin).publish!
    end.to raise_error(Disclosures::Error::Refused, /hidden/)
    expect_private_draft
  end

  it 'leaves a masking alert visible without offering publication' do
    publish(document, by: admin)
    document.withdraw!(kind: 'source_changed', reason: 'Check the masking')
    routes.reload.hide_for_black_rule!(reason: 'Masking failed')
    reviews = Disclosures::ReviewQueue.new(Ability.new(admin))
    expect(reviews.source_changed).to include(document)
    expect(reviews.drafts).to be_empty
    expect(Ability.new(admin).can?(:publish_document, document.reload)).
      to be(false)
  end
end
