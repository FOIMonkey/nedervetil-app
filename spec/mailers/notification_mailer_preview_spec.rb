require 'spec_helper'
require_relative 'previews/notification_mailer_preview'

RSpec.describe NotificationMailerPreview do
  { response_notification: 'replies/789', daily_summary: 'batches/456',
    overdue_notification: 'followups/123',
    very_overdue_notification: 'followups/123' }.each do |action, path|
    it "renders #{action} from sample data without sending" do
      expect do
        mail = described_class.new.public_send(action)
        expect(mail.to).to eq(['alex@example.test'])
        expect(mail.body.decoded).to include("/inbox/#{path}")
      end.not_to change(ActionMailer::Base.deliveries, :size)
    end
  end
end
