require 'spec_helper'

RSpec.describe RequestLetter::Length do
  describe '.count' do
    it 'counts Unicode code points and preserves internal spaces and lines' do
      expect(described_class.count(" \tA  🚍\r\n\r\n\r\nB\u0301 ")).to eq(9)
      expect(described_class.count("\u200bCafé\rB\u00a0")).to eq(6)
      expect(described_class.count(nil)).to eq(0)
    end
  end

  describe '.error' do
    [3_000, 10_000].each do |limit|
      it "only objects above #{limit} characters" do
        text = '🚍' * (limit - 1)
        expect(described_class.error(text, limit)).to be_nil
        expect(described_class.error(text + 'é', limit)).to be_nil
        expect(described_class.error(text + 'é!', limit)).
          to include('1 character over')
        expect(described_class.error(text + 'é!!', limit)).
          to include('2 characters over')
      end
    end
  end

  it 'does not prevent a status update to an existing long letter' do
    message = FactoryBot.create(:initial_request)
    historic = 'Park 2025.' * 500
    message.update_column(:body, historic)
    message.reload.update!(status: 'failed')
    expect(message.reload.body).to eq(historic)
  end
end
