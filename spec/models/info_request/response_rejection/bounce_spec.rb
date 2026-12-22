require 'spec_helper'

RSpec.describe InfoRequest::ResponseRejection::Bounce do
  it 'inherits from Base' do
    expect(described_class.superclass).
      to eq(InfoRequest::ResponseRejection::Base)
  end

  describe '#reject' do
    it 'does nothing and returns true if the mail has no From address' do
      inbound_email = <<-EOF.strip_heredoc
      To: Requester <request-333-xxx@example.com>
      Subject: No From header
      Hello, World
      EOF
      mail = Mail.from_source(inbound_email)
      args = [double('info_request'), mail]

      expect(described_class.new(*args).reject).to eq(true)
    end

    it 'does nothing and returns true if the mail is from the ' \
       'request address' do
      info_request = object_double(
        InfoRequest.new, incoming_email: 'request-333-xxx@example.com'
      )
      inbound_email = <<-EOF.strip_heredoc
      To: Requester <request-333-xxx@example.com>
      From: Bad person <request-333-xxx@example.com>
      Subject: Spoofed from address
      Hello, World
      EOF
      mail = Mail.from_source(inbound_email)
      args = [info_request, mail]

      expect(described_class.new(*args).reject).to eq(true)
    end

    it 'does nothing and returns true if the mail is from the ' \
       'request address regardless of case' do
      info_request = object_double(
        InfoRequest.new, incoming_email: 'request-333-xxx@example.com'
      )
      inbound_email = <<-EOF.strip_heredoc
      To: Requester <Request-333-xxx@example.com>
      From: Bad person <Request-333-xxx@example.com>
      Subject: Spoofed from address
      Hello, World
      EOF
      mail = Mail.from_source(inbound_email)
      args = [info_request, mail]

      expect(described_class.new(*args).reject).to eq(true)
    end

    context 'when replying would send another automated message' do
      let(:info_request) { FactoryBot.create(:info_request) }

      def reject(sender: 'person@example.org', header: nil)
        source = ["From: #{sender}", header, 'Subject: Response', '', 'Test'].
          compact.join("\r\n")
        described_class.new(info_request, Mail.from_source(source)).reject
      end

      ['Return-Path: <>', 'Return-Path: ', 'Auto-Submitted: auto-replied',
       'Auto-Submitted: Auto-Generated; owner-email=person@example.org',
       'Auto-Submitted: extension', 'List-Id: Example <mail.example.org>',
       'Precedence: Bulk', 'Precedence: list', 'Precedence: junk',
       'Precedence: auto_reply', 'Precedence: auto-reply', 'X-Autoreply: yes',
       'X-Autorespond: yes', 'List-Unsubscribe: <mailto:off@example.org>',
       'List-Help: <mailto:help@example.org>', 'List-Post: NO',
       'List-Owner: <mailto:owner@example.org>',
       'List-Subscribe: <mailto:on@example.org>',
       'Content-Type: multipart/report; report-type=delivery-status',
       'X-Auto-Response-Suppress: OOF, AutoReply'].each do |header|
        it "discards #{header} without replying" do
          expect(RequestMailer).not_to receive(:stopped_responses)
          expect(reject(header: header)).to be(true)
        end
      end

      it 'ignores local senders, no-reply mailboxes and multiple authors' do
        domain = AlaveteliConfiguration.incoming_email_domain
        expect(RequestMailer).not_to receive(:stopped_responses)
        ["another-request@#{domain.upcase}", 'No-Reply@example.org',
         'MAILER-DAEMON@example.org', AlaveteliConfiguration.contact_email,
         'first@example.org, second@example.org'].each do |address|
          expect(reject(sender: address)).to be(true)
        end
      end

      it 'skips unsuitable senders and the site’s other mailboxes' do
        allow(AlaveteliConfiguration).to receive_messages(
          exception_notifications_to: ['alerts@example.org'],
          forward_nonbounce_responses_to: 'support@example.org'
        )
        expect(RequestMailer).not_to receive(:stopped_responses)
        ['ALERTS@example.org', 'Support@example.org', 'office@localhost',
         '"a b"@example.org', '"a@b"@example.org', '"a<b"@example.org',
         "#{'a' * 244}@example.org", 'no.reply-team@example.org',
         'daemon@example.org', 'bounce+tag@example.org',
         'bounces-482@example.org', 'auto-reply@example.org',
         'autoreply@example.org'].each do |sender|
          expect(reject(sender: sender)).to be(true)
        end
      end

      it 'logs only the failure class if the notice cannot be sent' do
        delivery = instance_double(ActionMailer::MessageDelivery)
        allow(RequestMailer).to receive(:stopped_responses).and_return(delivery)
        allow(delivery).to receive(:deliver_now).
          and_raise(Net::ProtocolError, 'private details')
        expect(Rails.logger).to receive(:warn).
          with('stopped_responses_failed error=Net::ProtocolError')
        expect(reject).to be(true)
      end

      it 'can still tell a person why their response did not arrive' do
        expect do
          reject(header: 'Auto-Submitted: No')
        end.to change(ActionMailer::Base.deliveries, :size).by(1)
        notice = ActionMailer::Base.deliveries.last
        expect(notice.to).to eq(['person@example.org'])
        expect(notice['Auto-Submitted'].value).to eq('auto-replied')
        expect(notice.body.decoded).to include('/help/contact')
        expect(notice.body.decoded).not_to include(info_request.incoming_email)
      end
    end

    it 'bounces the email' do
      info_request = FactoryBot.create(:info_request)
      inbound_email = <<-EOF.strip_heredoc
      From: sender@example.com
      To: Requester <request-333-xxx@example.com>
      Subject: External
      Hello, World
      EOF
      mail = Mail.from_source(inbound_email)
      args = [info_request, mail]

      described_class.new(*args).reject

      expect(ActionMailer::Base.deliveries.first.to).
        to eq(['sender@example.com'])

      ActionMailer::Base.deliveries.clear
    end
  end
end
