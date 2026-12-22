# Render summary template with unsaved sample rows (real delivery rechecks
# persisted notifications against recipient permissions).
class NotificationMailerPreview < ActionMailer::Preview
  class SampleMailer < ApplicationMailer
    def summary(user, rows, instant:)
      @summary = IncomingAttention::Summary.new(user, rows)
      @summary_instant = instant
      template = instant ? 'response_notification' : 'daily_summary'
      mail_user(user, subject: -> { @summary.subject },
                      template_path: 'notification_mailer',
                      template_name: template)
    end
  end

  def daily_summary
    rows = [notification('response'), notification('overdue', batch: true)]
    SampleMailer.summary(user, rows, instant: false)
  end

  def response_notification
    SampleMailer.summary(user, [notification('response')], instant: true)
  end

  def overdue_notification
    NotificationMailer.overdue_notification(notification('overdue'))
  end

  def very_overdue_notification
    NotificationMailer.very_overdue_notification(notification('very_overdue'))
  end

  private

  def notification(type, batch: false)
    request = InfoRequest.new(
      id: batch ? 124 : 123, title: 'Road repairs', user: user,
      public_body: PublicBody.new(name: 'Example Council'),
      described_state: 'successful'
    )
    if batch
      request.info_request_batch = InfoRequestBatch.new(
        id: 456, title: 'Road repairs by council', user: user
      )
    end
    event = InfoRequestEvent.new(event_type: type, info_request: request)
    if type == 'response'
      event.incoming_message = IncomingMessage.new(
        id: 789, info_request: request, raw_email: RawEmail.new,
        last_parsed: Time.current, sent_at: Time.current
      )
      event.incoming_message.association(:foi_attachments).loaded!
    end
    Notification.new(user: user, info_request_event: event)
  end

  def user
    @user ||= User.new(id: 123, name: 'Alex Example',
                       email: 'alex@example.test', confirmed_at: Time.current)
  end
end
