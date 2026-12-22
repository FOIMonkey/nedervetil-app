require 'spec_helper'

RSpec.describe 'Disclosures erasure' do
  include ActiveJob::TestHelper
  include DisclosuresHelpers
  include_context 'with document OCR off'
  include_context 'with production error pages'

  let(:owner) { FactoryBot.create(:user, name: 'Synthetic Requester') }
  let(:admin) { FactoryBot.create(:admin_user) }
  let(:info_request) do
    FactoryBot.create(:info_request,
                      user: owner,
                      title: 'Synthetic ward figures')
  end

  def make_document(page_count = 1)
    pages = Array.new(page_count) do
      AttachmentFixtures.letter_page(secret: 'North: 12')
    end
    bytes = AttachmentFixtures.pdf(pages: pages)
    document = delivered_document(
      info_request, 'figures.pdf', 'application/pdf', bytes, by: owner
    )
    publish(document, by: admin)
    document.reload
  end

  def erase(document)
    sign_in(admin)
    document_request :post, "/documents/#{document.public_id}/erase",
                     params: { confirm: '1' }
    expect(response).to redirect_to("/documents/#{document.public_id}/manage")
    perform_enqueued_jobs(only: ActiveStorage::PurgeJob)
  end

  it 'tells its requester an erased document is erased and purges public pages' do
    document = make_document(3)
    page_blobs = document.pages.filter_map { |page| page.image.blob }
    page_blobs << document.pages.first.preview_strip.blob
    thumb_blob = document.thumbnail.blob
    expect(page_blobs).to be_present
    expect(thumb_blob).to be_present

    erase(document)

    document.reload
    expect(document).to be_erased
    expect(document).not_to be_listed
    expect(document.pages).to be_empty
    expect(document.thumbnail).not_to be_attached
    expect(page_blobs.map { |b| b.service.exist?(b.key) }).to all(be false)
    expect(thumb_blob.service.exist?(thumb_blob.key)).to be false
    expect(document.foi_attachment.reload.prominence).to eq('requester_only')
    expect(document.events.where(action: 'erased').count).to eq(1)

    sign_in(owner)
    document_request :get, "/documents/#{document.public_id}/manage"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('It has been erased.')
    expect(Disclosures::RequesterPublication.problems(document).map(&:text)).
      to eq(['It has been erased.'])

    document_request :get, "/documents/#{document.public_id}/download"
    expect(response).to have_http_status(:not_found)
  end

  it 'purges the stored attachment file when the document is detached from its request' do
    document = make_document
    attachment = document.foi_attachment
    file_blob = attachment.file.blob
    Disclosures::RequestDeletion.new(info_request, owner).delete!
    expect(attachment.reload.incoming_message_id).to be_nil

    erase(document)

    expect(document.reload).to be_erased
    expect(attachment.reload).to be_erased
    expect(attachment.file).not_to be_attached
    expect(file_blob.service.exist?(file_blob.key)).to be false
  end

  it 'keeps a document erased when a publisher holding an old copy resumes' do
    stale = make_document
    current = Disclosures::Document.find(stale.id)
    Disclosures::Publication.new(current, user: admin).erase!

    expect { Disclosures::Publication.new(stale, user: admin).publish! }.
      to raise_error(Disclosures::Error::Refused)
    expect(current.reload.state).to eq('withdrawn')
    expect(current.foi_attachment.prominence).to eq('requester_only')
  end

  it 'removes work that references the erased document anywhere in the batch' do
    document = make_document
    other = delivered_document(info_request, 'figures.txt', 'text/plain',
                               'South: 19')
    work = Disclosures::DocumentWork
    batch = work.enqueue!('name_check', [other, document], user: owner)
    receipt = work.enqueue!('name_check', [document], user: owner)
    unrelated = work.enqueue!('name_check', [other], user: owner)

    erase(document)

    expect(work.where(id: [batch.id, receipt.id])).to be_empty
    expect(work.find(unrelated.id).document).to eq(other)
  end

  it 'erases a public attachment, its document pages and its raw email together' do
    document = make_document
    part = document.foi_attachment

    expect(part.erase(editor: admin, reason: 'Remove file')).to be(true)
    expect(part.reload).to be_erased
    expect(part.prominence).to eq('hidden')
    expect(part.file).not_to be_attached
    expect(document.reload).to be_erased
    expect(document.pages).to be_empty
    expect(part.raw_email).to be_erased
  end

  it 'rolls back document and email erasure if the attachment audit fails' do
    document = make_document
    part = document.foi_attachment
    allow(part).to receive(:log_event).and_return(false)

    expect(part.erase(editor: admin, reason: 'Remove file')).to be(false)
    expect(document.reload).to be_listed
    expect(part.reload.file).to be_attached
    expect(part.raw_email).not_to be_erased
  end

  it 'still erases a sibling attachment after info_request.expire on a published document' do
    document = make_document
    part = document.foi_attachment
    sibling = part.incoming_message.foi_attachments.where.not(id: part.id).first
    expect(sibling).to be_present

    info_request.expire

    expect(part.reload.masked_at).to be_present
    expect(sibling.erase(editor: admin, reason: 'Remove sibling')).to be(true)
    expect(sibling.reload).to be_erased
    expect(part.raw_email.reload).to be_erased
    expect(document.reload).to be_listed
  end

  it 'keeps page and thumbnail blobs when raw-email erasure rolls back' do
    document = make_document(3)
    part = document.foi_attachment
    page_blobs = document.pages.filter_map { |page| page.image.blob }
    page_blobs << document.pages.first.preview_strip.blob
    thumb_blob = document.thumbnail.blob
    allow(part.raw_email).to receive(:log_event).and_return(false)

    perform_enqueued_jobs do
      expect(part.erase(editor: admin, reason: 'Remove file')).to be(false)
    end

    expect(document.reload).to be_listed
    expect(document.pages).to be_present
    expect(page_blobs.map { |b| b.service.exist?(b.key) }).to all(be true)
    expect(thumb_blob.service.exist?(thumb_blob.key)).to be true
  end
end
