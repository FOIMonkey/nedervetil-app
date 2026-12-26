require 'spec_helper'

RSpec.describe 'Keeping a reply’s document suggestions', type: :request do
  include DisclosuresHelpers
  include_context 'with a separate Manage workspace'
  include_context 'with document OCR off'

  let(:owner) { FactoryBot.create(:user) }
  let(:admin) { FactoryBot.create(:admin_user) }
  let(:info_request) { FactoryBot.create(:info_request, user: owner) }
  let(:message) do
    page = AttachmentFixtures.letter_page(
      secret: 'Resident name', heading: 'Acknowledgement of your request'
    )
    page[:texts] << { x: 75, y: 350,
                      text: 'We logged your request and will be in touch.' }
    pdf = AttachmentFixtures.pdf(pages: [page])
    AttachmentFixtures.deliver(
      info_request, [['acknowledgement.pdf', 'application/pdf', pdf]],
      text: 'Thank you for your request about ferries. We do not hold ' \
            'the passenger numbers. Please contact the operator.'
    )
  end
  let(:pdf) { file_in(message, 'acknowledgement.pdf') }
  let(:reply) do
    { url_title: info_request.url_title, message_id: message.id }
  end
  let(:choices) { publish_reply_path(**reply) }
  let(:initial_rules) { %w[routine email_decision] }
  let(:suggestions) do
    Disclosures::Suggestion.where(incoming_message_id: message.id)
  end

  def draft(kind, **params)
    sign_in(admin)
    post admin_manage_attachment_revisions_path(pdf), params: {
      source_sha256: Digest::SHA256.hexdigest(pdf.reload.body),
      kind: kind, **params
    }
    perform_enqueued_jobs(only: AttachmentManagement::ProcessJob)
    pdf.attachment_management_revisions.order(:id).last.tap do |revision|
      expect(revision).to be_ready
    end
  end

  def apply(revision)
    post apply_admin_manage_attachment_revision_path(pdf, revision), params: {
      output_sha256: revision.output_sha256, reviewed: '1',
      reason: 'Update a synthetic attachment'
    }
    expect(revision.reload).to be_applied
  end

  def replacement(bytes = nil)
    bytes ||= DocumentFixtures.scanned_pdf(lines: ['Ferry numbers 2025'])
    file = Rack::Test::UploadedFile.new(StringIO.new(bytes), 'application/pdf',
                                        true, original_filename: pdf.filename)
    draft('upload', file: file)
  end

  before do
    message
    suggest_documents
    expect(suggestions.pluck(:rule)).to match_array(initial_rules)
    clear_enqueued_jobs
  end

  it 'still offers the email after an admin covers a name on the PDF' do
    # Legacy SHA-1 digest format.
    suggestions.update_all(fingerprint: 'a' * 40, rule_version: 5)
    before = suggestions.order(:id).pluck(:id, :rule, :updated_at)
    boxes = { '1' => [AttachmentFixtures.letter_secret_box] }
    apply(draft('pdf_redaction', boxes: boxes.to_json))
    expect(pdf.reload).to be_rasterized
    follow_redirect!
    expect(response.body).to include('data-documents-panel')
    expect(Disclosures::SuggestJob).not_to have_been_enqueued

    sign_in(owner)
    get choices
    expect(response.body).to include('Their email')
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
    # A queued SuggestJob must preserve the existing suggestion.
    Disclosures::SuggestJob.perform_now(message.id)
    expect(suggestions.order(:id).pluck(:id, :rule, :updated_at)).to eq(before)

    post choices, params: { all: '1' }
    expect(response).to redirect_to(publish_reply_check_path(**reply))
    expect(Disclosures::Document.where(incoming_message_id: message.id).
      pluck(:source_kind, :state)).to eq([%w[email_text draft]])
  end

  it 'keeps a hidden file out of sharing across an edit and an upload' do
    sign_in(admin)
    patch admin_foi_attachment_prominence_path(pdf), params: {
      foi_attachment: { prominence: 'hidden', prominence_reason: 'Check file' }
    }
    expect(pdf.reload.prominence).to eq('hidden')

    boxes = { '1' => [AttachmentFixtures.letter_secret_box] }
    apply(draft('pdf_redaction', boxes: boxes.to_json))
    expect(suggestions.find_by!(rule: 'routine').fresh?(pdf.reload)).to be(true)
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
    apply(replacement)
    perform_enqueued_jobs(only: Disclosures::SuggestJob)
    expect(suggestions.find_by!(foi_attachment_id: pdf.id).rule).
      to eq('no_text')
    expect(pdf.reload.prominence).to eq('hidden')

    sign_in(owner)
    get choices
    expect(response.body).not_to include(pdf.filename)
    expect(response.body).to include('Their email')
    post choices, params: { files: { pdf.id => 'released_records' } }
    expect(Disclosures::Document.where(foi_attachment_id: pdf.id)).to be_empty
  end

  it 'assesses only a confirmed replacement, even with the same filename' do
    email = suggestions.find_by!(rule: 'email_decision')
    cache = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(cache)
    revision = replacement
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
    expect(suggestions.find_by!(foi_attachment_id: pdf.id).rule).
      to eq('routine')

    apply(revision)
    follow_redirect!
    expect(Disclosures::SuggestJob).to have_been_enqueued.with(message.id)
    expect(response.body).
      not_to include('Its name says it is an acknowledgement.')
    perform_enqueued_jobs(only: Disclosures::SuggestJob)
    expect(suggestions.find_by!(foi_attachment_id: pdf.id).rule).
      to eq('no_text')
    expect(email.reload.rule).to eq('email_decision')
    get show_request_path(url_title: info_request.url_title)
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
  end

  it 'recovers a missed replacement check without showing the old advice' do
    allow(Rails).to receive(:cache).
      and_return(ActiveSupport::Cache::MemoryStore.new)
    suggestions.update_all(fingerprint: 'b' * 40, updated_at: 1.day.ago)
    revision = replacement
    get admin_request_path(info_request)
    expect(response.body).to include('Set aside')

    allow(Disclosures::SuggestJob).to receive(:perform_later).and_return(false)
    apply(revision)
    allow(Disclosures::SuggestJob).to receive(:perform_later).and_call_original
    get admin_request_path(info_request)
    expect(response.body).to include('admin-files')
    expect(response.body).not_to include('Set aside')

    get show_request_path(url_title: info_request.url_title)
    expect(Disclosures::SuggestJob).to have_been_enqueued.with(message.id)
    perform_enqueued_jobs(only: Disclosures::SuggestJob)
    row = suggestions.find_by!(foi_attachment_id: pdf.id)
    expect(row.rule).to eq('no_text')
    expect(suggestions.find_by!(rule: 'email_decision').fingerprint).
      to eq('b' * 40)

    # A legacy suggestion already made after the upload is still valid.
    row.update!(fingerprint: 'c' * 40)
    expect(row.fresh?(pdf.reload)).to be(true)
  end

  it 'checks a second upload promptly and then keeps it through redaction' do
    allow(Rails).to receive(:cache).
      and_return(ActiveSupport::Cache::MemoryStore.new)
    original = pdf.body
    apply(replacement)
    perform_enqueued_jobs(only: Disclosures::SuggestJob)
    row = suggestions.find_by!(foi_attachment_id: pdf.id)
    expect(row.rule).to eq('no_text')

    # Replace upload within the panel's 5-minute debounce window.
    apply(replacement(original))
    expect(Disclosures::SuggestJob).to have_been_enqueued.with(message.id)
    perform_enqueued_jobs(only: Disclosures::SuggestJob)
    expect(row.reload.rule).to eq('routine')

    boxes = { '1' => [AttachmentFixtures.letter_secret_box] }
    apply(draft('pdf_redaction', boxes: boxes.to_json))
    expect(row.fresh?(pdf.reload)).to be(true)
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
  end

  it 'drops the previous result when an upload lands during a first read' do
    revision = replacement
    pending = suggestions.where(foi_attachment_id: pdf.id)
    pending.delete_all
    reader = Disclosures::Suggester.new(message)
    allow(reader).to receive(:save).and_wrap_original do |save, *args|
      apply(revision)
      save.call(*args)
    end

    reader.run
    expect(pending).to be_empty
    perform_enqueued_jobs(only: Disclosures::SuggestJob)
    expect(pending.reload.sole.rule).to eq('no_text')
    expect(suggestions.count).to eq(2)
  end

  it 'keeps the decision when the PDF is published and a censor rule applies' do
    before = suggestions.order(:id).pluck(:id, :rule, :updated_at)
    document = document_from_attachment(pdf, by: owner)
    publish(document, by: admin)
    sign_in(owner)
    get choices
    expect(Disclosures::SuggestJob).not_to have_been_enqueued

    old_file = pdf.reload.file_revision
    rule = FactoryBot.create(:censor_rule, :blue, censorable: info_request,
                                                  text: 'Resident name',
                                                  replacement: '[redacted]')
    perform_enqueued_jobs(only: Disclosures::RuleJob)
    expect(rule.reload.masking_finished_at).to be_present
    expect(pdf.reload.file_revision).not_to eq(old_file)
    expect(document.reload).to be_listed
    expect(document.pages.pluck(:text).join).not_to include('Resident name')
    get choices
    expect(Disclosures::SuggestJob).not_to have_been_enqueued
    expect(suggestions.order(:id).pluck(:id, :rule, :updated_at)).to eq(before)
  end

  context 'when the decision is in the PDF' do
    let(:message) do
      letter = DocumentFixtures.decision_letter_pdf(
        requester: 'A Resident', authority: 'Ferry Authority', ref: 'FOI-37',
        paragraphs: ['We do not hold passenger numbers for this route.']
      )
      AttachmentFixtures.deliver(
        info_request, [['FOI-37 response.pdf', 'application/pdf', letter]]
      )
    end
    let(:pdf) { file_in(message, 'FOI-37 response.pdf') }
    let(:initial_rules) { %w[letter_pick email_with_letter] }

    it 'keeps the redacted letter when only the email needs a suggestion' do
      letter = suggestions.find_by!(rule: 'letter_pick')
      boxes = { '1' => [DocumentFixtures.officer_box] }
      apply(draft('pdf_redaction', boxes: boxes.to_json))
      expect(pdf.reload).to be_rasterized
      expect(Disclosures::SuggestJob).not_to have_been_enqueued

      suggestions.find_by!(rule: 'email_with_letter').destroy!
      expect(FoiAttachment::Content).not_to receive(:document_text)
      Disclosures::SuggestJob.perform_now(message.id)
      expect(suggestions.pluck(:rule)).to match_array(initial_rules)
      expect(letter.reload.suggestion).to eq('decision_letter')

      sign_in(owner)
      post choices, params: { all: '1' }
      expect(response).to redirect_to(publish_reply_check_path(**reply))
      document = Disclosures::Document.find_by!(incoming_message_id: message.id)
      expect(document).to have_attributes(foi_attachment_id: pdf.id,
                                          kind: 'decision_letter',
                                          state: 'draft')
    end
  end
end
