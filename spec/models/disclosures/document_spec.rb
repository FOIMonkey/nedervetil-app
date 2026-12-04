require 'spec_helper'

RSpec.describe Disclosures::Document do
  include DisclosuresHelpers
  include_context 'with document OCR off'

  describe '#take_down_and_start_again!' do
    let(:request) { FactoryBot.create(:info_request) }
    let(:admin) { FactoryBot.create(:admin_user) }
    let(:document) do
      draft = delivered_document(request, 'budget.txt', 'text/plain', 'Budget')
      publish(draft, by: admin)
    end

    it 'keeps the file and pages offline when the original email cannot be read' do
      document
      allow_any_instance_of(FoiAttachment).to receive(:original_attributes).
        and_raise(IOError, 'Original email unavailable')
      expect { document.take_down_and_start_again!(by: admin) }.
        to raise_error(IOError, 'Original email unavailable')
      expect(document.reload).to be_draft
      expect(document.foi_attachment.prominence).to eq('requester_only')
      expect(document.pages).to be_empty
    end

    it 'refuses a stale take-down after another writer erases the document' do
      stale = document
      other = described_class.find(stale.id)
      Disclosures::Publication.new(other, user: admin).erase!
      expect { stale.take_down_and_start_again!(by: admin) }.
        to raise_error(Disclosures::Error::Refused, /erased/)
      expect(stale.reload).to be_erased
      expect(stale.withdrawal_kind).to eq('erased')
      expect(stale.pages).to be_empty
    end
  end

  describe '.listed' do
    let(:request) { FactoryBot.create(:info_request) }
    let(:admin) { FactoryBot.create(:admin_user) }

    it 'agrees with #listed? and public catalogue queries when no file is attached' do
      draft = delivered_document(request, 'budget.txt', 'text/plain', 'Budget')
      published = publish(draft, by: admin)
      expect(published).to be_listed
      expect(described_class.listed).to include(published)
      expect(Disclosures::Search.new({}).total).to eq(1)
      expect(Disclosures::Search.new({}).results).to eq([published])

      published.foi_attachment.file.detach
      expect(published.reload).not_to be_listed
      expect(described_class.listed).not_to include(published)
      expect(Disclosures::Search.new({}).total).to eq(0)
      expect(Disclosures::Search.new({}).results).to be_empty
    end
  end
end
