require 'net/smtp'

class InfoRequest
  module ResponseRejection
    # Only the bounce action sends a notice; always return true since the
    # incoming message was still rejected.
    class Bounce < Base
      AUTOMATED = /\A(?:auto[._-]?reply|bounces?|(?:mailer[._-]?)?daemon|
                     (?:do[._-]?not|no)[._-]?reply|postmaster)[+._=@-]/ix

      def reject(reason = nil)
        sender = reply_address
        send_notice(sender) if sender
        super
      end

      private

      # Do not abort multi-recipient delivery on notice failure, and avoid
      # logging provider error bodies.
      def send_notice(sender)
        RequestMailer.stopped_responses(sender).deliver_now
      rescue IOError, SystemCallError, SocketError, Timeout::Error,
             Net::SMTPError, Net::ProtocolError, OpenSSL::SSL::SSLError => e
        Rails.logger.warn("stopped_responses_failed error=#{e.class}")
      end

      def reply_address
        return if automatic? || mail[:from].is_a?(Array)

        sender = MailHandler.get_from_address(mail)
        return unless suitable_sender?(sender)
        return unless mail.from_addrs.one?
        return if our_address?(sender)

        sender
      end

      # Only send automatic notices to unambiguous, external mailboxes.
      def suitable_sender?(sender)
        sender && sender.ascii_only? && sender.bytesize <= 254 &&
          sender.match?(/\A[^"<>\x00-\x20\x7f@]+@[^@]+\.[^@]+\z/) &&
          !sender.match?(AUTOMATED) && ReplyToAddressValidator.valid?(sender)
      end

      def our_address?(sender)
        config = AlaveteliConfiguration
        return true if sender.split('@').last.
          casecmp?(config.incoming_email_domain.to_s)

        [info_request.incoming_email, config.contact_email,
         config.exception_notifications_from,
         config.forward_nonbounce_responses_to,
         *config.exception_notifications_to].compact.any? do |address|
          sender.casecmp?(address)
        end
      end

      # Suppress auto-replies per RFC 3834 using headers only.
      def automatic?
        mail.header.fields.any? do |field|
          case field.name.downcase
          when 'return-path'
            field.value.to_s.b.strip.match?(/\A(?:<\s*>)?\z/)
          when 'auto-submitted'
            !field.value.to_s.b.match?(/\A\s*no\s*(?:;|\z)/i)
          when 'precedence'
            field.value.to_s.b.
              match?(/\A\s*(?:bulk|list|junk|auto[-_]?reply)\b/i)
          when 'list-id', 'list-unsubscribe', 'list-post', 'list-help',
               'list-subscribe', 'list-owner', 'x-autoreply', 'x-autorespond'
            true
          when 'x-auto-response-suppress'
            field.value.to_s.b.match?(/\b(?:all|autoreply|oof)\b/i)
          when 'content-type'
            field.value.to_s.b.match?(%r{\A\s*multipart/report\b}i)
          end
        end
      end
    end
  end
end
