# Handles the erasure of FoiAttachment records.
module FoiAttachment::Erasable
  extend ActiveSupport::Concern

  ErasedError = Class.new(StandardError)

  included do
    scope :erased, -> { where.not(erased_at: nil) }
    scope :not_erased, -> { where(erased_at: nil) }

    delegate :erased?, :ensure_not_erased!, to: :raw_email, prefix: :raw_email
  end

  def erased?
    erased_at.present?
  end

  def ensure_not_erased!
    raise ErasedError, "attachment has been erased (ID=#{id})" if erased?
  end

  def erase_later(editor:, reason:)
    FoiAttachment::EraseJob.perform_later(self, editor: editor, reason: reason)
  end

  def erase(editor:, reason:)
    return if erased?

    email = raw_email
    return false unless email

    mask_siblings

    email.erase_with_attachment(self, editor: editor, reason: reason)
  end

  # Erases this attachment within the caller's transaction; also called by
  # RawEmail#erase for failed_parts.
  def erase_own_copy!(editor:, reason:)
    if (document = reload_disclosure_document)
      completed = document.with_lock do
        erase_file!(editor: editor, reason: reason)
        unless document.erased?
          document.purge_public_pages!(later: true)
          document.purge_document_work!
          document.update_columns(state: 'withdrawn',
                                  withdrawal_kind: 'erased',
                                  erased_at: Time.current,
                                  updated_at: Time.current)
        end
        true
      end
      raise ActiveRecord::Rollback unless completed
    else
      erase_file!(editor: editor, reason: reason)
    end
  end

  private

  def erase_file!(editor:, reason:)
    lock!
    return if erased?

    raise ActiveRecord::Rollback unless
      log_event(
        'erase_attachment',
        editor: editor,
        reason: reason,
        attachment: self,
        storage_key: storage_key
      )

    self.filename = nil
    ensure_filename!

    self.erased_at = Time.zone.now
    self.prominence = 'hidden'
    save!

    delete_cached_file!
    purge_revisions_and_previews!
    incoming_message&.clear_in_database_caches! if main_body_part?
  end

  def purge_revisions_and_previews!
    blobs = []
    AttachmentManagement::Revision.where(foi_attachment_id: id).
      find_each do |revision|
        revision.leave!('discarded', from: %w[processing ready failed])
        if revision.output.attached?
          blobs << revision.output.blob
          revision.output.detach
        end
      end
    attachment_id = id
    ActiveRecord.after_all_transactions_commit do
      blobs.each(&:purge_later)
      AttachmentManagement::Previews.clear(attachment_id)
    end
  end
end
