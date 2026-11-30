require 'spec_helper'

RSpec.describe Disclosures::Publication do
  include DisclosuresHelpers
  include_context 'with document OCR off'

  let(:owner) { FactoryBot.create(:user, name: 'Rowan Requester') }
  let(:info_request) do
    FactoryBot.create(:info_request, user: owner, title: 'Library budget 2026')
  end

  describe '#publish!' do
    it 'refuses publication when a censor rule is added during preparation' do
      document = delivered_document(info_request, 'budget.txt', 'text/plain',
                                    'Books: 400 pounds.')
      publication = described_class.new(document, user: owner)
      allow(publication).to receive(:prepare_copy).and_wrap_original do
        |prepare, attachment|
        copy = prepare.call(attachment)
        FactoryBot.create(:censor_rule, censorable: info_request,
                                        colour: 'blue', text: '400 pounds')
        copy
      end

      expect { publication.publish! }.
        to raise_error(Disclosures::Error::Refused, /Censoring rules changed/)
      expect(document.reload).to be_draft
      expect(document.pages).to be_empty
      expect(document.foi_attachment.prominence).to eq('requester_only')
    end

    it 'publishes a workbook when Excel analysis updates its blob mid-render' do
      workbook = DocumentFixtures.xlsx(
        sheets: [{ name: 'Budget', rows: [['Books', 400]] }]
      )
      document = delivered_document(
        info_request, 'figures.xlsx', ExcelAnalyzer::XlsxAnalyzer::CONTENT_TYPE,
        workbook
      )
      blob = document.foi_attachment.file.blob
      expect(blob.metadata['excel']).to be_nil
      allow_any_instance_of(Disclosures::Renderer).
        to receive(:prepare).and_wrap_original do |prepare, *args|
          ActiveStorage::AnalyzeJob.perform_now(blob)
          prepare.call(*args)
        end

      described_class.new(document, user: owner).publish!

      expect(blob.reload.metadata['excel']).to be_present
      expect(document.reload).to be_listed
      expect(document.pages).not_to be_empty
    end

    context 'when a refused attempt’s uploads can’t be deleted' do
      let(:document) do
        pdf = DocumentFixtures.text_pdf(title: 'Budget',
                                        paragraphs: ['Books: 400 pounds.'])
        delivered_document(info_request, 'budget.pdf', 'application/pdf', pdf)
      end
      let(:logged) { [] }

      before do
        allow(Rails.logger).to receive(:warn) { |line| logged << line }
        storage = ActiveStorage::Blob.services.fetch(:attachments)
        allow(Disclosures::TopicMatch).to receive(:record) do
          allow(storage).to receive(:delete).
            and_raise(Errno::EACCES, 'a storage path')
          raise Disclosures::Error::Refused, 'Stopped after rendering'
        end
      end

      it 'still raises the refusal' do
        expect { described_class.new(document, user: owner).publish! }.
          to raise_error(Disclosures::Error::Refused, 'Stopped after rendering')
        expect(document.reload.state).to eq('draft')
      end

      it 'logs the document and the error’s class, not its message' do
        expect { described_class.new(document, user: owner).publish! }.
          to raise_error(Disclosures::Error::Refused)

        expect(logged).to include(
          "publication_upload_cleanup_failed document_id=#{document.id} " \
          'Errno::EACCES'
        )
        expect(logged.join("\n")).not_to include('a storage path')
      end
    end
  end
end
