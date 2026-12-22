require 'spec_helper'

RSpec.describe 'Background disclosure work', type: :request do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:request_record) { FactoryBot.create(:info_request, user: owner) }
  let(:document) do
    text = "Dear #{owner.name}, records attached."
    pdf = DocumentFixtures.text_pdf(title: 'Reply', paragraphs: [text])
    delivered_document(request_record, 'records.pdf', 'application/pdf', pdf)
  end
  let(:arguments) do
    { url_title: request_record.url_title,
      message_id: document.incoming_message_id }
  end

  it 'queues publication, serves private Turbo Stream progress, and publishes in the job' do
    sign_in(owner)
    path = publish_reply_check_path(**arguments)
    expect do
      post path, params: { documents: [document.public_id] }.
                         merge(seen_params(document))
    end.to have_enqueued_job(Disclosures::PublishJob).on_queue('documents')
    expect(response).to have_http_status(:see_other)
    receipt = response.location
    expect(document.reload).to be_draft

    get receipt, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
    expect(response.media_type).to eq('text/vnd.turbo-stream.html')
    expect(response.headers['Cache-Control']).to eq('private, no-store')
    expect(response.body).to include('action="update"', 'Waiting to start')

    sign_in(FactoryBot.create(:user))
    get receipt
    expect(response).to have_http_status(:not_found)

    perform_enqueued_jobs(only: Disclosures::PublishJob)
    expect(document.reload).to be_listed
    sign_in(owner)
    get receipt, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
    expect(response.body).to include('data-disclosure-work-finished')
    get receipt
    expect(response).to redirect_to(publish_reply_published_path(**arguments))
  end

  it 'refuses queued publication when the attachment has been replaced' do
    sign_in(owner)
    post publish_reply_check_path(**arguments),
         params: { documents: [document.public_id] }.
           merge(seen_params(document))
    receipt = response.location

    replacement = document.foi_attachment.file.download
    document.foi_attachment.replace_file!(replacement)
    perform_enqueued_jobs(only: Disclosures::PublishJob)

    expect(document.reload).to be_draft
    expect(document.pages).to be_empty
    get receipt
    expect(response).to redirect_to(publish_reply_check_path(**arguments))
    expect(flash[:error][:locals][:message]).to match(/changed/i)
  end

  it 'opens the HTML progress page after a Turbo form redirect' do
    sign_in(owner)
    get publish_reply_check_path(**arguments),
        headers: { 'Accept' => 'text/vnd.turbo-stream.html, text/html' }

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq('text/html')
    expect(response.headers['Cache-Control']).to eq('private, no-store')
    expect(response.body).to include('data-disclosure-progress-url-value',
                                     'Waiting to start')
    expect(document.reload).to be_draft
  end

  it 'runs a name scan once per file version rather than once per check request' do
    allow(Disclosures::Checks).to receive(:personal).and_call_original
    sign_in(owner)
    path = publish_reply_check_path(**arguments)

    expect do
      2.times { get path }
    end.to have_enqueued_job(Disclosures::RenderJob).on_queue('documents').once
    expect(Disclosures::Checks).not_to have_received(:personal)

    perform_enqueued_jobs(only: Disclosures::RenderJob)
    2.times do
      get path
      expect(response.body).to include('Your name or email is on page 1')
    end
    expect(Disclosures::Checks).to have_received(:personal).once
  end

  it 'warns and still lets the requester share when a name check fails' do
    allow(Disclosures::Checks).to receive(:personal).
      and_raise(Disclosures::Error::Refused, 'Could not read the document')
    sign_in(owner)
    path = publish_reply_check_path(**arguments)

    get path
    perform_enqueued_jobs(only: Disclosures::RenderJob)
    get path
    expect(response.body).
      to include('We couldn’t check these files for your name')
    expect(response.body).to include('Share document')

    post path, params: form_fields(path)
    perform_enqueued_jobs(only: Disclosures::PublishJob)
    expect(document.reload).to be_listed
  end

  it 'refuses a queued redaction without altering bytes when the document is taken down' do
    original_bytes = document.foi_attachment.file.download
    work = Disclosures::DocumentWork.enqueue!(
      'redact',
      [document],
      user: owner,
      input: {
        kind: 'pdf_redaction',
        boxes: [{ 'page' => 1, 'x' => 0.1, 'y' => 0.1,
                  'width' => 0.2, 'height' => 0.1 }]
      }
    )
    admin = FactoryBot.create(:admin_user)
    document.withdraw!(by: admin, kind: 'manual', reason: 'Admin takedown')

    perform_enqueued_jobs(only: Disclosures::PublishJob)

    expect(work.reload.status).to eq('failed')
    expect(document.foi_attachment.reload.file.download).to eq(original_bytes)
  end
end
