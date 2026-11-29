# Removes Action Mailbox's InboundEmail once RawEmail has been read.
class RawEmail::ForgetInboundJob < ApplicationJob
  queue_as :low

  StillRouting = Class.new(StandardError)

  WAIT = 30.minutes

  retry_on StillRouting,
           wait: WAIT,
           attempts: (RequestMailbox::ROUTE_AGAIN_FOR / WAIT) + 2 do |job, _|
    Rails.logger.info("RawEmail #{job.arguments.first&.id}: inbound copy " \
                      'still being routed; left to Action Mailbox')
  end

  def perform(raw_email)
    return unless raw_email.read? || raw_email.erased?

    include_failed = raw_email.erased?
    outcome = raw_email.forget_finished_inbound!(include_failed: include_failed)
    raise StillRouting if outcome == :routing
  end
end
