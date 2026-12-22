require 'socket'

# Emits a bounded local journal event only after the terminal outcome commits.
# No output from a converter or user-controlled text is sent to the journal.
module ConversionFailure
  def self.record(attachment_id, error)
    return unless attachment_id.is_a?(Integer) && attachment_id.positive?

    reason = reason_for(error)
    return unless reason

    ActiveRecord.after_all_transactions_commit do
      Socket.open(:UNIX, :DGRAM) do |socket|
        socket.sendmsg_nonblock(
          "<12>alaveteli-conversion: #{attachment_id} #{reason}",
          0, Socket.sockaddr_un('/dev/log')
        )
      end
    rescue SystemCallError, IOError
      Rails.logger.error(
        '[conversion monitor] could not record terminal failure'
      )
    end
  end

  def self.reason_for(error)
    unsupported = false
    seen = {}.compare_by_identity
    while error && !seen[error]
      seen[error] = true
      case error
      when AttachmentManagement::Unsupported
        return 'failed' if error.reason == :conversion_failed

        unsupported = true
      when AlaveteliSandbox::TimedOut then return 'timeout'
      when AlaveteliSandbox::Refused, AlaveteliSandbox::ConfigurationError
        return 'unavailable'
      when AlaveteliSandbox::Failed then return unsupported ? nil : 'failed'
      end
      error = error.cause
    end
    nil
  end
end
