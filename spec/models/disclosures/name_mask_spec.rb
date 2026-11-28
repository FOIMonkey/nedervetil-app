require 'spec_helper'

RSpec.describe Disclosures::NameMask do
  describe '.apply!' do
    let(:request) { FactoryBot.create(:info_request) }
    let(:attachment) do
      AttachmentFixtures.deliver(request, [], text: 'A reply').
        get_main_body_text_part
    end
    let(:owner) { request.user }
    let(:document) do
      Disclosures::Document.create!(
        foi_attachment: attachment, info_request: attachment.info_request,
        incoming_message: attachment.incoming_message,
        source_kind: 'email_text',
        title: 'Reply', kind: 'released_records'
      )
    end

    before { attachment.replace_file!("Dear #{owner.name}, here is the file.") }

    def mask_name
      described_class.apply!(attachment, user: owner, document: document,
                                         publish: false)
    end

    def during_masking
      allow(described_class).to receive(:hide).
        and_wrap_original do |hide, *args|
          hide.call(*args).tap { yield FoiAttachment.find(attachment.id) }
        end
    end

    it 'refuses stale input even if the other writer kept the blob ID' do
      previous = attachment.file_blob.id
      during_masking { |part| part.store_file!('A newer edit') }
      expect { mask_name }.
        to raise_error(Disclosures::Error::Refused, /changed/)
      expect(attachment.reload.file_blob.id).to eq(previous)
      expect(attachment.file.download).to eq('A newer edit')
      expect(document.events.where(action: 'name_masked')).not_to exist
    end

    it 'refuses an erasure even if the stored bytes still have the same digest' do
      during_masking { |part| part.hide_as_erased!(at: Time.current) }
      expect { mask_name }.to raise_error(Disclosures::Error::Refused)
      expect(attachment.reload).to be_erased
      expect(attachment.file.download).to include(owner.name)
      expect(document.events.where(action: 'name_masked')).not_to exist
    end

    it 'locks the document before the attachment and commits the edit and event' do
      document
      locks = []
      subscriber = ->(event) do
        sql = event.payload[:sql]
        locks << sql[/FROM "([^"]+)"/, 1] if sql.include?('FOR UPDATE')
      end
      ActiveSupport::Notifications.subscribed(
        subscriber, 'sql.active_record'
      ) { mask_name }
      expect(locks).to eq(%w[disclosure_documents foi_attachments])
      expect(attachment.reload.file.download).to include('[redacted]')
      expect(document.events.where(action: 'name_masked').count).to eq(1)
    end

    { publish!: :published?, erase!: :erased? }.each do |action, state|
      it "refuses a document-less edit if #{action} wins first" do
        document
        attachment.association(:disclosure_document).target = nil
        during_masking do |part|
          publication = Disclosures::Publication.new(part.disclosure_document,
                                                     user: owner)
          publication.public_send(action)
        end
        expect do
          described_class.apply!(attachment, user: owner, publish: false)
        end.to raise_error(Disclosures::Error::Refused, /changed/)
        expect(document.reload.public_send(state)).to be(true)
        expect(attachment.reload.file.download).to include(owner.name)
        expect(document.events.where(action: 'name_masked')).not_to exist
      end
    end
  end

  describe '.pdf_had_name?' do
    context 'when the scan fails' do
      let(:logged) { [] }

      before do
        allow(Rails.logger).to receive(:warn) { |line| logged << line }
        allow(PDFRedactor::FinalScan).to receive(:check!).
          and_raise(PDFRedactor::Error, 'Text from the file')
      end

      it 'answers that the name wasn’t there' do
        expect(described_class.pdf_had_name?('%PDF-1.7', [])).to be(false)
      end

      it 'logs the error’s class, not its message' do
        described_class.pdf_had_name?('%PDF-1.7', [])

        expect(logged).to eq(['name_mask_pdf_scan_failed PDFRedactor::Error'])
      end
    end
  end
end
