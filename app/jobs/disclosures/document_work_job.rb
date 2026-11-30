require 'concurrent/timer_task'

module Disclosures
  # Runs one persisted request, renewing its claim during long-running work.
  class DocumentWorkJob < ApplicationJob
    queue_as :documents

    HEARTBEAT_INTERVAL = 1.minute

    retry_on StandardError, wait: :polynomially_longer,
                            attempts: 5 do |job, error|
      work = DocumentWork.find_by(id: job.arguments.first)
      work&.fail!(_('Couldn’t process the document. Please try again.'))
      Rails.logger.error("#{job.class} #{job.job_id}: #{error.class}")
      if job.send_exception_notifications?
        ExceptionNotifier.notify_exception(
          error, data: { job: job.class.to_s, job_id: job.job_id }
        )
      end
    end

    def perform(work_id)
      work = DocumentWork.find_by(id: work_id)
      return unless work&.start!

      heartbeat = Concurrent::TimerTask.new(
        execution_interval: HEARTBEAT_INTERVAL
      ) do
        Rails.application.executor.wrap { work.heartbeat! }
      end
      heartbeat.execute
      process(work.reload, work.documents!)
      AttachmentManagement::CleanupJob.enqueue_if_due
    rescue Error, AttachmentManagement::NewRevision::Invalid,
           AttachmentManagement::Boxes::Invalid,
           AttachmentManagement::TextRedaction::Rejected,
           AttachmentManagement::Replacement::Refused,
           AttachmentManagement::Unsupported,
           ActiveStorage::FileNotFoundError, FoiAttachment::MissingError => e
      work&.fail!(e.message)
    rescue ActiveRecord::RecordNotFound
      work&.fail!(_('The document or draft is no longer there.'))
    rescue Sidekiq::Shutdown, StandardError
      work&.retry!
      raise
    ensure
      heartbeat&.shutdown
    end
  end
end
