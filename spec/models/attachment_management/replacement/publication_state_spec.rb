require 'spec_helper'

RSpec.describe AttachmentManagement::Replacement::PublicationState do
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:admin) { FactoryBot.create(:admin_user) }
  let(:request) { FactoryBot.create(:info_request) }
  let(:document) do
    delivered_document(request, 'notes.txt', 'text/plain', 'Revised budget')
  end
  let(:attachment) { document.foi_attachment }
  let(:revision) do
    instance_double(AttachmentManagement::Revision, instructions: {})
  end
  let(:state) do
    described_class.new(attachment, revision: revision, editor: admin)
  end

  before do
    publish(document, by: admin)
    attachment.association(:disclosure_document).target = document
    attachment.make_requester_only! # The byte swap committed.
  end

  def settle(document_at_apply: document, applied_revision: attachment.file_revision)
    premask = AttachmentManagement::Replacement::PublicMask.new(
      bytes: 'Revised budget', masked: true
    )
    state.settle!(document: document_at_apply,
                  applied_revision: applied_revision,
                  publish: false, was_public: true, premask: premask)
  end

  it 'retains a manual withdrawal made after the byte swap' do
    copy = Disclosures::Document.find(document.id)
    Disclosures::Publication.new(copy, user: admin).withdraw!(reason: 'Hold')
    settle
    expect(attachment.reload.prominence).to eq('requester_only')
    expect(document.reload.withdrawal_kind).to eq('manual')
    expect(document.pages).to be_empty
  end

  it 'leaves an intervening in-place replacement private' do
    applied_revision = attachment.file_revision
    FoiAttachment.find(attachment.id).store_file!('A later edit')
    settle(applied_revision: applied_revision)
    expect(attachment.reload.prominence).to eq('requester_only')
    expect(attachment.file.download).to eq('A later edit')
  end

  it 'leaves a newly associated document in control of publication' do
    attachment.association(:disclosure_document).target = nil
    settle(document_at_apply: nil)
    expect(attachment.reload.prominence).to eq('requester_only')
  end

  context 'with a requester edit and no review required' do
    let(:revision) do
      instance_double(AttachmentManagement::Revision,
                      instructions: { 'by_requester' => true })
    end

    let(:state) do
      described_class.new(attachment, revision: revision, editor: request.user)
    end

    before do
      allow(Disclosures).
        to receive(:review_requester_redactions?).and_return(false)
    end

    it 'demotes a public document when the edit is saved without publishing' do
      expect(state.demote_on_apply?(was_public: true)).to be true
      settle
      expect(state).to be_demoted_from_public
      expect(attachment.reload.prominence).to eq('requester_only')
      expect(document.reload).to be_draft
      expect(document.pages).to be_empty
    end

    it 'keeps a later admin hide while removing the public pages' do
      applied_revision = attachment.file_revision
      FoiAttachment.find(attachment.id).update!(
        prominence: 'hidden', prominence_reason: 'Admin hold'
      )

      settle(applied_revision: applied_revision)

      expect(attachment.reload.prominence).to eq('hidden')
      expect(attachment.prominence_reason).to eq('Admin hold')
      expect(document.reload).to be_draft
      expect(document.pages).to be_empty
    end
  end
end
