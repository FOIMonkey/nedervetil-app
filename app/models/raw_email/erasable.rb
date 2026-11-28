# Handles the erasure of RawEmail records.
module RawEmail::Erasable
  extend ActiveSupport::Concern

  class ErasedError < StandardError; end

  included do
    delegate :all_attachments_masked_or_erased?, to: :incoming_message
  end

  def erased?
    !file.attached? && erased_at.present?
  end

  def ensure_not_erased!
    raise ErasedError, "email has been erased (ID=#{id})" if erased? || expired?
  end

  def erasable?
    all_attachments_masked_or_erased?
  end

  def failed_parts
    incoming_message.foi_attachments.not_erased.
      where.not(masking_failed_at: nil)
  end

  def erase(editor:, reason:)
    return if erased?

    erasure_transaction { erase_raw_copy!(editor: editor, reason: reason) }
  end

  def erase_with_attachment(attachment, editor:, reason:)
    erasure_transaction do
      next false unless foi_attachments.exists?(attachment.id)

      attachment.erase_own_copy!(editor: editor, reason: reason)
      erase_raw_copy!(editor: editor, reason: 'FoiAttachment#erase')
      attachment.expire(preserve_attachment_masks: true)
      true
    end
  rescue RawEmail::UnmaskedAttachmentsError
    false
  end

  private

  # A single erasure can remove several failed parts of the same reply. Lock
  # their documents as a set before any attachment write, including when
  # FoiAttachment#erase starts the transaction. Parsing takes its advisory
  # lock before any row locks too.
  def with_erasure_locks(&block)
    message = incoming_message
    return transaction(requires_new: true, &block) unless message

    IncomingMessage::ParsingLock.synchronize(message) do
      transaction(requires_new: true) do |tx|
        info_request.lock!
        parts = message.foi_attachments.select(:id)
        Disclosures::Document.where(foi_attachment_id: parts).
          order(:id).lock.pluck(:id)
        message.lock!
        message.foi_attachments.order(:id).lock.pluck(:id)
        yield tx
      end
    end
  end

  def erasure_transaction
    rolled_back = false
    result = with_erasure_locks do |tx|
      tx.after_rollback { rolled_back = true }
      yield
    end
    rolled_back ? false : result
  rescue RawEmail::UnmaskedAttachmentsError
    raise
  rescue StandardError
    raise unless rolled_back

    false
  end

  def erase_raw_copy!(editor:, reason:)
    return true if self.class.where(id: id).where.not(erased_at: nil).exists?
    raise RawEmail::UnmaskedAttachmentsError unless erasable?

    failed_parts.find_each do |part|
      part.erase_own_copy!(editor: editor, reason: 'RawEmail#erase')
    end

    raise ActiveRecord::Rollback unless
      log_event(
        'erase_raw_email',
        editor: editor,
        reason: reason,
        raw_email: self,
        storage_key: storage_key
      )

    file.purge_later
    if forget_finished_inbound!(include_failed: true) == :routing
      ActiveRecord.after_all_transactions_commit do
        RawEmail::ForgetInboundJob.perform_later(self)
      end
    end
    touch(:erased_at)

    expire(preserve_database_cache: true, preserve_attachment_masks: true)

    true
  end
end
