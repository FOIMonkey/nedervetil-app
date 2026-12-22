module Disclosures
  # Suggests disclosure documents asynchronously (reading files can parse/mask).
  class SuggestJob < ApplicationJob
    queue_as :low

    def self.after_upload(attachment)
      message_id = attachment.incoming_message_id or return
      return if attachment.info_request&.holding_pen_request?(read_only: true)

      ActiveRecord.after_all_transactions_commit do
        enqueue_missing(message_id, replacement: true)
      end
    end

    # Allow panel recovery of missed jobs while avoiding duplicate enqueues
    # right after a replacement redirect.
    def self.enqueue_missing(message_id, replacement: false)
      key = "disclosures/suggest-enqueued/#{message_id}"
      return if !replacement && Rails.cache.read(key)

      if perform_later(message_id)
        Rails.cache.write(key, true, expires_in: 5.minutes)
      end
    rescue StandardError => e
      Rails.logger.error("Disclosures::SuggestJob enqueue failed: " \
                         "#{e.class}: #{e.message}")
    end

    # Retries refused mail reads briefly, then stops without alerting; the
    # documents panel re-enqueues on next view (doc/FORK.md).
    retry_on MailHandler::ReadRefused,
             wait: :polynomially_longer, attempts: 5 do |_job, error|
      Rails.logger.warn("Disclosures::SuggestJob: #{error.message}; left " \
                        'to the documents panel')
    end

    def perform(incoming_message_id)
      message = IncomingMessage.find_by(id: incoming_message_id) or return
      Suggester.new(message).run
    end
  end
end
