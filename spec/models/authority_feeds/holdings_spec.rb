require 'spec_helper'

RSpec.describe AuthorityFeeds::Holdings do
  it 'describes the kind of public body in a sentence' do
    holdings = described_class.new(FactoryBot.build(:public_body))
    allow(Topics::Holds).to receive(:nation).and_return('northern_ireland')
    { 'Central government' => 'a central government body',
      'NHS trust' => 'an NHS trust',
      'Unitary authority' => 'a unitary authority',
      'Academy' => 'an academy' }.each do |kind, phrase|
      allow(holdings).to receive(:kind).and_return(kind)
      expect(holdings.kind_phrase).to eq("#{phrase} in Northern Ireland")
    end
  end
end
