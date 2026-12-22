require 'spec_helper'

RSpec.describe OutgoingMailer, 'the footer for FOI teams' do
  let(:request_record) { FactoryBot.create(:info_request) }
  let(:body) do
    "Dear FOI team,\n\nHow much did you spend on parks & gardens?\n\nAlex"
  end

  before do
    allow(AlaveteliConfiguration).to receive(:site_name).
      and_return('Example FOI')
  end

  %w[initial_request followup].each do |kind|
    it "adds reply, help and reporting details to the #{kind}" do
      letter = OutgoingMessage.new(info_request: request_record,
                                   id: 9876,
                                   message_type: kind,
                                   body: body,
                                   what_doing: 'normal_sort')
      args = [request_record, letter]
      args << nil if kind == 'followup'
      message = described_class.public_send(kind, *args).message
      origin = "https://#{AlaveteliConfiguration.domain}"

      expect(message.body.decoded.gsub("\r\n", "\n")).to eq(<<~TEXT)
        #{body}

        ------------------------------------------------------------
        Sent via Example FOI

        Reply address for this request
        #{request_record.incoming_email}

        Help for FOI teams
        #{origin}/help/officers

        Report an inappropriate request
        #{origin}/help/contact
        Please include the full reply address above.
      TEXT
      expect(letter.body).to eq(body)
      expect(message.subject).to eq(letter.subject)
      expect(message.from).to eq([request_record.incoming_email])
      expect(message.to).
        to eq(Mail::AddressList.new(letter.to).addresses.map(&:address))
    end
  end
end
