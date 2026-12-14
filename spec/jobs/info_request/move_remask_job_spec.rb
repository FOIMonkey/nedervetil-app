require 'spec_helper'

RSpec.describe InfoRequest::MoveRemaskJob do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:admin) { FactoryBot.create(:admin_user) }
  let(:owner_a) { FactoryBot.create(:user) }
  let(:owner_b) { FactoryBot.create(:user) }
  let(:body_a) { FactoryBot.create(:public_body) }
  let(:body_b) { FactoryBot.create(:public_body) }

  describe 'moving a request to another user' do
    it 'expires non-public masks immediately so the new owner’s black rule applies on next read' do
      FactoryBot.create(:user_censor_rule, censorable: owner_a,
                                           colour: 'black',
                                           text: 'A_MARK',
                                           replacement: '[A]')
      FactoryBot.create(:user_censor_rule, censorable: owner_b,
                                           colour: 'black',
                                           text: 'B_MARK',
                                           replacement: '[B]')
      request = FactoryBot.create(:info_request, user: owner_a,
                                                 public_body: body_a)
      message = AttachmentFixtures.deliver(
        request,
        [['notes.txt', 'text/plain', 'Contains A_MARK and B_MARK.']]
      )
      attachment = message.foi_attachments.find_by!(filename: 'notes.txt')
      expect(attachment.body).to include('[A]', 'B_MARK')
      expect(attachment.body).not_to include('A_MARK')
      expect(attachment.reload.masked_at).to be_present

      clear_enqueued_jobs
      request.move_to_user(owner_b, editor: admin)

      expect(attachment.reload.masked_at).to be_nil
      expect(described_class).to have_been_enqueued.with(
        request.id,
        old_had_black_rules: true,
        new_scope_type: 'User',
        new_scope_id: owner_b.id
      )

      # Even before the background job runs, reading applies owner_b's rule.
      expect(attachment.body).to include('[B]')
      expect(attachment.body).not_to include('B_MARK')
    end

    it 'commits ownership change and mask invalidation in one transaction' do
      request = FactoryBot.create(:info_request, user: owner_a,
                                                 public_body: body_a)
      message = AttachmentFixtures.deliver(
        request,
        [['notes.txt', 'text/plain', 'Contains A_MARK and B_MARK.']]
      )
      attachment = message.foi_attachments.find_by!(filename: 'notes.txt')
      attachment.mask
      original_masked_at = attachment.reload.masked_at

      starting_depth = InfoRequest.connection.open_transactions
      saw_open_tx = false
      allow(request).to receive(:clear_attachment_masks!).
        and_wrap_original do |method|
          saw_open_tx = InfoRequest.connection.open_transactions >
                        starting_depth
          method.call
        end
      allow(request).to receive(:log_event).
        and_raise(ActiveRecord::StatementInvalid, 'synthetic failure')

      expect { request.move_to_user(owner_b, editor: admin) }.
        to raise_error(ActiveRecord::StatementInvalid, 'synthetic failure')
      expect(saw_open_tx).to be(true)
      expect(request.reload.user_id).to eq(owner_a.id)
      expect(attachment.reload.masked_at).to eq(original_masked_at)
      expect(described_class).not_to have_been_enqueued
    end

    it 'strips the former owner’s black masks from RawEmail and keeps only the new owner’s' do
      FactoryBot.create(:user_censor_rule, censorable: owner_a,
                                           colour: 'black',
                                           text: 'A_MARK',
                                           replacement: '[A]')
      FactoryBot.create(:user_censor_rule, censorable: owner_b,
                                           colour: 'black',
                                           text: 'B_MARK',
                                           replacement: '[B]')
      request = FactoryBot.create(:info_request, user: owner_a,
                                                 public_body: body_a)
      message = AttachmentFixtures.deliver(
        request,
        [['notes.txt', 'text/plain', 'Contains A_MARK and B_MARK.']]
      )
      attachment = message.foi_attachments.find_by!(filename: 'notes.txt')
      attachment.mask
      expect(attachment.reload.file.download).to include('[A]', 'B_MARK')

      request.move_to_user(owner_b, editor: admin)
      perform_enqueued_jobs(only: described_class)

      body = attachment.reload.file.download
      expect(body).to include('A_MARK', '[B]')
      expect(body).not_to include('B_MARK')
    end

    it 'preserves attachments that have applied redaction revisions' do
      FactoryBot.create(:user_censor_rule, censorable: owner_a,
                                           colour: 'black',
                                           text: 'A_MARK',
                                           replacement: '[A]')
      request = FactoryBot.create(:info_request, user: owner_a,
                                                 public_body: body_a)
      message = AttachmentFixtures.deliver(
        request,
        [['notes.txt', 'text/plain', 'Contains A_MARK and KEEP_MANUAL.']]
      )
      attachment = message.foi_attachments.find_by!(filename: 'notes.txt')
      attachment.mask
      attachment.replace_file!('Contains [A] and [MANUAL].')
      AttachmentManagement::Revision.create!(
        foi_attachment: attachment,
        user: admin,
        kind: 'pdf_redaction',
        status: 'applied',
        source_content_type: 'text/plain',
        source_filename: 'notes.txt',
        source_sha256: 'a' * 64,
        output_sha256: 'b' * 64,
        applied_at: Time.current
      )

      request.move_to_user(owner_b, editor: admin)
      perform_enqueued_jobs(only: described_class)

      expect(attachment.reload.file.download).
        to eq('Contains [A] and [MANUAL].')
    end
  end

  describe 'moving a request to another public body' do
    it 'syncs document public_body_id and applies destination rules to public documents' do
      FactoryBot.create(:public_body_censor_rule, censorable: body_b,
                                                  colour: 'blue',
                                                  text: 'BODY_B_SECRET',
                                                  replacement: '[redacted]')
      request = FactoryBot.create(:info_request, user: owner_a,
                                                 public_body: body_a)
      document = delivered_document(request, 'notes.txt', 'text/plain',
                                    "Public text mentioning BODY_B_SECRET.\n")
      publish(document, by: admin)
      attachment = document.foi_attachment.reload

      request.move_to_public_body(body_b, editor: admin)

      expect(document.reload.public_body_id).to eq(body_b.id)
      expect(Disclosures::SearchEntry.find(document.id).public_body_id).
        to eq(body_b.id)

      perform_enqueued_jobs(only: described_class)

      expect(attachment.reload.file.download).not_to include('BODY_B_SECRET')
      expect(attachment.file.download).to include('[redacted]')
    end

    it 'skips stale jobs when the request has moved again' do
      request = FactoryBot.create(:info_request, user: owner_a,
                                                 public_body: body_a)
      message = AttachmentFixtures.deliver(
        request,
        [['notes.txt', 'text/plain', 'Synthetic body.']]
      )
      attachment = message.foi_attachments.find_by!(filename: 'notes.txt')
      attachment.mask
      original_masked_at = attachment.reload.masked_at

      described_class.perform_now(
        request.id,
        old_had_black_rules: true,
        new_scope_type: 'PublicBody',
        new_scope_id: body_b.id
      )

      expect(attachment.reload.masked_at).to eq(original_masked_at)
    end
  end
end
