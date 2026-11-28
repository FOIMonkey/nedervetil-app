require 'spec_helper'

RSpec.describe FoiAttachment::Maskable do
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:attachment) do
    FactoryBot.create(:body_text, :unmasked).tap do |part|
      part.replace_file!('Old words')
    end
  end

  def during_mask
    allow(attachment).to receive(:mask_bytes) do
      yield FoiAttachment.find(attachment.id)
      ['Old [removed]', true]
    end
    attachment.mask
  end

  it 'keeps the public bytes and mask metadata if publication wins the row lock' do
    during_mask(&:make_public!)
    expect(attachment.reload.file.download).to eq('Old words')
    expect(attachment).not_to be_black_masked
  end

  it 'locks the document before the attachment for a private mask write' do
    document = Disclosures::Document.create!(
      foi_attachment: attachment, info_request: attachment.info_request,
      incoming_message: attachment.incoming_message, source_kind: 'attachment',
      title: 'Notes', kind: 'released_records'
    )
    locks = []
    subscriber = ->(event) do
      sql = event.payload[:sql]
      if sql.include?('FOR UPDATE')
        locks << sql[/FROM "(disclosure_documents|foi_attachments)"/, 1]
      end
    end
    part = document.reload.foi_attachment
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
      part.mask
    end
    expect(locks.compact).to eq(%w[disclosure_documents foi_attachments])
  end

  it 'compares the checksum even when another writer kept the same blob ID' do
    id = attachment.file_blob.id
    during_mask { |part| part.store_file!('New private words') }
    expect(attachment.reload.file_blob.id).to eq(id)
    expect(attachment.file.download).to eq('New private words')
    expect(attachment).not_to be_black_masked
  end

  it 'compares blob identity even when the new blob has identical content' do
    id = attachment.file_blob.id
    during_mask { |part| part.replace_file!('Old words') }
    expect(attachment.reload.file_blob.id).not_to eq(id)
    expect(attachment.file.download).to eq('Old words')
    expect(attachment).not_to be_black_masked
  end

  it 'repairs an interrupted in-place upload on the next body read' do
    blob = attachment.file_blob
    bytes = 'Already masked'
    blob.upload(StringIO.new(bytes), identify: false) # Interrupted before save.
    checksum = ActiveStorage.checksum_implementation.base64digest(bytes)
    expect(blob.reload.checksum).not_to eq(checksum)

    expect(FoiAttachment.find(attachment.id).body).to eq(bytes)
    expect(attachment.reload).to be_masked
    expect(attachment.file_revision).to eq([blob.id, checksum])
    expect(blob.reload.open(&:read)).to eq(bytes)
  end

  it 'discards a stale fallback and its failure metadata after erasure' do
    allow(attachment).to receive(:mask_bytes) do
      FoiAttachment.find(attachment.id).hide_as_erased!(at: Time.current)
      raise Regexp::TimeoutError
    end
    attachment.mask
    expect(attachment.reload).to be_erased
    expect(attachment.masking_failed_at).to be_nil
    expect(attachment.masking_error).to be_nil
  end

  describe '#remask_from_email!' do
    let(:source) do
      { body: 'Released and Secret', content_type: 'text/plain',
        filename: 'notes.txt' }
    end

    before do
      allow(attachment).to receive(:original_attributes).and_return(source)
      allow(attachment).to receive(:main_body_part?).and_return(false)
    end

    it 'keeps the old blob readable until the new masked copy is ready' do
      FactoryBot.create(:censor_rule, censorable: attachment.info_request,
                                      text: 'Secret', replacement: '[hidden]')
      previous = attachment.file_blob
      previous.update!(metadata: { 'rasterized' => true, 'keep' => 'yes',
                                   'converted_from_extension' => 'doc',
                                   'unmasked_parts' => ['old part'] })
      allow(attachment).to receive(:mask_bytes).and_wrap_original do |fn, *args|
        current = FoiAttachment.find(attachment.id)
        expect(current.file.download).to eq('Old words')
        fn.call(*args)
      end

      expect(attachment.remask_from_email!).to be(true)
      expect(previous.download).to eq('Old words')
      expect(attachment.reload.file.download).to eq('Released and [hidden]')
      expect(attachment).to be_black_masked.and be_masked
      expect(attachment.masking_failed_at).to be_nil
      expect(attachment.file_blob.metadata).to include('keep' => 'yes')
      expect(attachment.file_blob.metadata.keys).not_to include(
        'rasterized', 'converted_from_extension', 'unmasked_parts'
      )
    end

    [Regexp::TimeoutError, AlaveteliTextMasker::PDFMaskingError].each do |fault|
      it "serves sanitised HTML and stamps a #{fault} on the replacement" do
        source.merge!(body: '<p>Hello</p><script>bad()</script>',
                      content_type: 'text/html', filename: 'part.html')
        allow(attachment).to receive(:mask_bytes).and_raise(fault, 'failed')

        expect(attachment.remask_from_email!).to be(true)
        expect(attachment.reload).to be_masked.and be_masking_failed
        expect(attachment.prominence).to eq('requester_only')
        expect(attachment.file.download).to include('Hello')
        expect(attachment.file.download).not_to include('bad()')
        expect(attachment.masking_fault).
          to eq([:as_it_came, "#{fault}: failed"])
      end
    end

    it 'serves the parts it could mask and records the parts it could not' do
      allow(attachment).to receive(:mask_bytes) do |_bytes, unmasked, *_|
        unmasked << 'embedded file'
        ['[hidden] and embedded file', true]
      end

      attachment.remask_from_email!
      expect(attachment.reload.file.download).
        to eq('[hidden] and embedded file')
      expect(attachment.masking_failed_at).to be_nil
      expect(attachment).to be_black_masked
      expect(attachment.unmasked_parts).to eq(['embedded file'])
      expect(attachment.prominence).to eq('requester_only')
    end

    it 'keeps the original bytes and metadata if the transaction rolls back' do
      previous = attachment.file_blob
      FoiAttachment.transaction(requires_new: true) do
        attachment.remask_from_email!
        raise ActiveRecord::Rollback
      end

      expect(attachment.reload.file_blob.id).to eq(previous.id)
      expect(attachment.file.download).to eq('Old words')
      expect(attachment.masked_at).to be_nil
    end

    it 'rechecks a manual black redaction under the write lock' do
      allow(attachment).to receive(:mask_bytes).and_wrap_original do |fn, *args|
        blob = FoiAttachment.find(attachment.id).file_blob
        blob.update!(metadata: blob.metadata.merge('manual_black_mask' => true))
        fn.call(*args)
      end

      expect(attachment.remask_from_email!).to be(false)
      expect(attachment.reload).to be_manual_black_mask
      expect(attachment.file.download).to eq('Old words')
    end
  end

  it 'can publish a restored Office file with an unmasked ZIP note' do
    type = Disclosures::Formats::DOCUMENT.fetch('.docx')
    bytes = DocumentFixtures.docx(paragraphs: ['Library budget'])
    request = attachment.info_request
    FactoryBot.create(:info_request_censor_rule,
                      censorable: request, text: 'Zebracorn', colour: 'black')
    document = delivered_document(request, 'notes.docx', type, bytes)
    part = document.foi_attachment
    expect(part.remask_from_email!).to be(true)
    expect(part.reload.unmasked_parts).
      to eq([AlaveteliTextMasker::UNMASKED_ZIP])
    expect(part.masking_failed_at).to be_nil
    expect(publish(document, by: FactoryBot.create(:admin_user))).to be_listed
  end
end
