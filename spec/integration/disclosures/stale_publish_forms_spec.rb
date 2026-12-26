require 'spec_helper'

RSpec.describe 'Publish forms from an old page', type: :request do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:admin) { FactoryBot.create(:admin_user, name: 'Avery Admin') }
  let(:other_admin) { FactoryBot.create(:admin_user, name: 'Petra Admin') }
  let(:info_request) { FactoryBot.create(:info_request, user: owner) }
  let(:document) do
    delivered_document(info_request, 'repairs.txt', 'text/plain',
                       "Repairs: 12\nWard: North Lane\n", by: owner)
  end
  let(:manage_path) { admin_disclosure_manage_document_path(document) }
  let(:publish_path) { admin_disclosure_publish_document_path(document) }
  let(:reply_args) do
    { url_title: info_request.url_title,
      message_id: document.incoming_message_id }
  end
  let(:check_path) { publish_reply_check_path(**reply_args) }

  def admin_page(user)
    sign_in(user)
    document_request(:get, manage_path)
    expect(response).to have_http_status(:ok)
    form_fields(publish_path)
  end

  def requester_page
    sign_in(owner)
    get_check(check_path)
    form_fields(check_path)
  end

  def visitor_status(record = document)
    reset!
    get disclosure_document_path(record)
    response.status
  end

  def admin_edit(record, text)
    attachment = FoiAttachment.find(record.foi_attachment_id)
    type = attachment.content_type
    revision = AttachmentManagement::Revision.create!(
      foi_attachment: attachment, user: admin, kind: 'text_edit',
      status: 'ready', instructions: {},
      source_sha256: Digest::SHA256.hexdigest(attachment.body.to_s),
      source_content_type: type,
      source_filename: attachment.display_filename,
      output_sha256: Digest::SHA256.hexdigest(text), output_content_type: type,
      output_filename: attachment.display_filename,
      output_byte_size: text.bytesize
    )
    revision.output.attach(io: StringIO.new(text),
                           filename: revision.output_filename,
                           content_type: type)
    AttachmentManagement::Replacement.new(revision, editor: admin,
                                                    reason: 'Synthetic edit').
      apply!
  end

  def object_as_requester
    sign_in(owner)
    post disclosure_document_unwanted_path(document)
    expect(Disclosures::ReviewSubmission.unwanted(document.reload)).
      to be_present
  end

  # Runs just before the job's prepared snapshot of the file.
  def during_publication
    allow_any_instance_of(Disclosures::Publication).
      to receive(:prepare).and_wrap_original do |original, *args|
        yield
        original.call(*args)
      end
  end

  describe 'an admin’s Publish form' do
    it 'publishes from an unchanged page' do
      fields = admin_page(admin)
      submit_work publish_path, params: fields

      expect(flash[:notice]).
        to eq('Published for the requester. It is now public.')
      expect(document.reload).to be_listed
      expect(visitor_status).to eq(200)
    end

    it 'accepts the preview when reading it first masked the file' do
      document.foi_attachment.update_columns(masked_at: nil)
      fields = admin_page(admin)
      expect(document.foi_attachment.reload.masked_at).to be_present
      submit_work publish_path, params: fields
      expect(document.reload).to be_listed
    end

    it 'does not approve a replacement made while rendering the preview' do
      allow(Disclosures::Seen).to receive(:token).
        and_wrap_original do |original, record|
          admin_edit(document, "Ward: New Ward")
          original.call(record)
        end
      fields = admin_page(admin)
      expect(response.body).to include('Ward: North Lane')
      submit_work publish_path, params: fields
      expect(flash[:error]).to eq(_(Disclosures::Seen::ADMIN_CHANGED))
      expect(visitor_status).to eq(404)
    end

    it 'shows what the requester asked to hide when an approval pauses' do
      fields = admin_page(admin)
      document_request(:post, publish_path, params: fields)
      sign_in(owner)
      note = 'Hide the road name on line two'
      post publish_reply_ask_admin_path(**reply_args, id: document),
           params: { note: note }
      perform_enqueued_jobs(only: Disclosures::PublishJob)
      expect(document.reload).to be_draft
      admin_page(admin)
      expect(response.body).to include(note)
    end

    it 'shows the withdrawal to the same admin’s other tab, then lets them republish' do
      old_tab = admin_page(admin)
      submit_work publish_path, params: admin_page(admin)
      Disclosures::Publication.new(document.reload, user: admin).
        withdraw!(reason: 'Holds a resident’s address')
      expect(visitor_status).to eq(410)

      sign_in(admin)
      expect do
        document_request(:post, publish_path, params: old_tab)
      end.not_to have_enqueued_job(Disclosures::PublishJob)
      expect(response).to redirect_to(manage_path)
      expect(flash[:error]).to eq(_(Disclosures::Seen::ADMIN_CHANGED))
      expect(visitor_status).to eq(410)

      fresh = admin_page(admin)
      expect(response.body).to include('Holds a resident’s address')
      submit_work publish_path, params: fresh
      expect(document.reload).to be_listed
      expect(visitor_status).to eq(200)
    end

    it 'refuses a page from before another admin withdrew it' do
      old_page = admin_page(admin)
      submit_work publish_path, params: admin_page(other_admin)
      Disclosures::Publication.new(document.reload, user: other_admin).
        withdraw!(reason: 'Holds a resident’s address')

      sign_in(admin)
      document_request(:post, publish_path, params: old_page)
      expect(flash[:error]).to eq(_(Disclosures::Seen::ADMIN_CHANGED))
      expect(document.reload).not_to be_listed
      expect(visitor_status).to eq(410)
    end

    it 'refuses a page that carried no record of what it showed' do
      sign_in(admin)
      document_request(:post, publish_path)
      expect(response).to redirect_to(manage_path)
      expect(document.reload).to be_draft
    end

    it 'does not publish a file changed after Publish was clicked' do
      fields = admin_page(admin)
      document_request(:post, publish_path, params: fields)
      receipt = response.location
      admin_edit(document, "Repairs: 12\nWard: [redacted]\n")

      perform_enqueued_jobs(only: Disclosures::PublishJob)
      get receipt
      expect(document.reload).to be_draft
      expect(visitor_status).to eq(404)
    end

    it 'checks the file again when committing publication' do
      fields = admin_page(admin)
      during_publication do
        FoiAttachment.where(id: document.foi_attachment_id).
          update_all(masked_at: 1.minute.from_now)
      end
      submit_work publish_path, params: fields

      expect(flash[:error]).to eq('The attachment changed. Check it again.')
      expect(document.reload).to be_draft
      expect(visitor_status).to eq(404)
    end
  end

  describe 'a requester’s Share form' do
    it 'keeps the version checked for the requester’s name' do
      allow(Disclosures::Seen).to receive(:tokens).
        and_wrap_original do |original, records|
          admin_edit(document, "Contact: Rowan Requester")
          original.call(records)
        end
      fields = requester_page
      submit_work check_path, params: fields
      expect(document.reload).to be_draft
      expect(visitor_status).to eq(404)
    end

    it 'asks again when an administrator updated the file after the page was shown' do
      fields = requester_page
      admin_edit(document, "Repairs: 12\nWard: [redacted]\n")

      sign_in(owner)
      expect do
        post check_path, params: fields
      end.not_to have_enqueued_job(Disclosures::PublishJob)
      expect(response).to redirect_to(check_path)
      expect(flash[:error]).to eq(
        'An administrator has updated this file since you last reviewed ' \
        'it. Please check the latest version before sharing.'
      )
      expect(document.reload).to be_draft
      expect(document.foi_attachment.body).to include('[redacted]')

      submit_work check_path, params: requester_page
      expect(document.reload).to be_listed
      expect(visitor_status).to eq(200)
    end

    it 'uses neutral wording when it can’t tell who changed the file' do
      fields = requester_page
      document.foi_attachment.replace_file!("Repairs: 13\nWard: North\n")

      sign_in(owner)
      post check_path, params: fields
      expect(flash[:error]).to eq(_(Disclosures::Seen::CHANGED))
      expect(document.reload).to be_draft
    end

    it 'publishes neither file of two when one changed, then both from a fresh page' do
      message = AttachmentFixtures.deliver(
        info_request, [['hours.txt', 'text/plain', "Open: 9 to 5\n"],
                       ['dates.txt', 'text/plain', "Closed: 25 December\n"]]
      )
      hours, dates = %w[hours.txt dates.txt].map do |name|
        attachment = file_in(message, name)
        read_by_analyzer(attachment)
        document_from_attachment(attachment, by: owner)
      end
      path = publish_reply_check_path(url_title: info_request.url_title,
                                      message_id: message.id)
      sign_in(owner)
      get_check(path)
      fields = form_fields(path)
      expect(fields['documents']).to contain_exactly(hours.public_id,
                                                     dates.public_id)

      admin_edit(dates, "Closed: [redacted]\n")
      sign_in(owner)
      post path, params: fields
      expect(response).to redirect_to(path)
      expect([hours.reload, dates.reload]).to all(be_draft)

      get_check(path)
      submit_work path, params: form_fields(path)
      expect([hours.reload, dates.reload]).to all(be_listed)
      expect(visitor_status(dates)).to eq(200)
    end

    it 'stops Hide my name and share from an old page' do
      seen = seen_params(document)
      admin_edit(document, "Repairs: 12\nWard: [redacted]\n")

      sign_in(owner)
      post publish_reply_hide_name_path(**reply_args, id: document),
           params: seen
      expect(response).to redirect_to(check_path)
      expect(flash[:error]).to eq(_(Disclosures::Seen::ADMIN_EDITED))
      expect(document.reload).to be_draft
    end

    it 'does not publish a file changed after Share was clicked' do
      fields = requester_page
      post check_path, params: fields
      receipt = response.location
      admin_edit(document, "Repairs: 12\nWard: [redacted]\n")

      perform_enqueued_jobs(only: Disclosures::PublishJob)
      get receipt
      expect(document.reload).to be_draft
      expect(visitor_status).to eq(404)
    end

    it 'checks the file again when committing publication' do
      fields = requester_page
      during_publication do
        FoiAttachment.where(id: document.foi_attachment_id).
          update_all(masked_at: 1.minute.from_now)
      end
      submit_work check_path, params: fields

      expect(flash[:error][:locals][:message]).
        to eq('The attachment changed. Check it again.')
      expect(document.reload).to be_draft
      expect(visitor_status).to eq(404)
    end
  end

  describe 'a requester objecting to publication' do
    before do
      Disclosures::ReviewSubmission.submit!(document, user: owner)
    end

    def queue
      Disclosures::ReviewQueue.new(Ability.new(admin)).drafts.
        find { |draft| draft.document == document }
    end

    it 'publishes an unchanged approval' do
      submit_work publish_path, params: admin_page(admin)
      expect(document.reload).to be_listed
      expect(Disclosures::ReviewSubmission.pending?(document)).to be(false)
    end

    it 'does not count an objection the admin page missed while rendering' do
      allow(Disclosures::Seen).to receive(:token).
        and_wrap_original do |original, record|
          Disclosures::ReviewSubmission.unwanted!(document, user: owner)
          original.call(record)
        end
      fields = admin_page(admin)
      expect(response.body).not_to include('no longer want it published')
      submit_work publish_path, params: fields
      expect(flash[:error]).to eq(_(Disclosures::Seen::OBJECTED))
      expect(visitor_status).to eq(404)
    end

    it 'checks objections even for approvals queued before event tracking' do
      work = Disclosures::DocumentWork.enqueue!(
        'admin_publish', [document.reload], user: admin
      )
      object_as_requester
      Disclosures::PublishJob.perform_now(work.id)
      expect(work.reload.status).to eq('failed')
      expect(visitor_status).to eq(404)
    end

    it 'shows an objection made after the admin opened the page' do
      old_page = admin_page(admin)
      object_as_requester

      sign_in(admin)
      expect do
        document_request(:post, publish_path, params: old_page)
      end.not_to have_enqueued_job(Disclosures::PublishJob)
      expect(response).to redirect_to(manage_path)
      expect(flash[:error]).to eq(_(Disclosures::Seen::OBJECTED))
      expect(document.reload).to be_draft

      fresh = admin_page(admin)
      expect(response.body).to include('no longer want it published')
      submit_work publish_path, params: fresh
      expect(document.reload).to be_listed
      expect(visitor_status).to eq(200)
    end

    it 'pauses a queued approval when the objection comes before it runs' do
      fields = admin_page(admin)
      document_request(:post, publish_path, params: fields)
      receipt = response.location
      work = Disclosures::DocumentWork.find_by!(document: document,
                                                kind: 'admin_publish')
      object_as_requester

      perform_enqueued_jobs(only: Disclosures::PublishJob)
      expect(document.reload).to be_draft
      expect(Disclosures::ReviewSubmission.pending?(document)).to be(true)
      expect(queue).to be_present
      expect(Disclosures::ReviewSubmission.unwanted(document)).to be_present

      sign_in(admin)
      get receipt
      expect(response).to redirect_to(manage_path)
      expect(flash[:error]).
        to eq(_(Disclosures::PublishJob::PAUSED_FOR_OBJECTION))

      Disclosures::PublishJob.perform_now(work.id)
      expect(work.reload.status).to eq('failed')
      expect(document.reload).to be_draft
      expect(visitor_status).to eq(404)

      submit_work publish_path, params: admin_page(admin)
      expect(document.reload).to be_listed
    end

    it 'pauses an approval when the objection comes during processing' do
      fields = admin_page(admin)
      during_publication do
        Disclosures::ReviewSubmission.unwanted!(document, user: owner)
      end
      sign_in(admin)
      submit_work publish_path, params: fields

      expect(flash[:error]).
        to eq(_(Disclosures::PublishJob::PAUSED_FOR_OBJECTION))
      expect(document.reload).to be_draft
      expect(Disclosures::ReviewSubmission.pending?(document)).to be(true)
      expect(queue).to be_present
      expect(visitor_status).to eq(404)
    end
  end
end
