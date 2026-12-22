module AttachmentManagement
  # Applies a ready Revision in place onto FoiAttachment#file and purges drafts.
  # Masks bytes before locking, verifies and writes under attachment + revision
  # row locks, then cleans up and delegates visibility to PublicationState.
  class Replacement
    Refused = Class.new(StandardError)
    Stale = Class.new(Refused)

    Identity = Data.define(:content_type, :filename)

    # Black-rule masking outcome (:none, :unmaskable, :applied, or :failed).
    BlackMask = Data.define(:status, :bytes, :black_matched, :fault,
                            :unmasked) do
      def initialize(status:, bytes:, black_matched: false, fault: nil,
                     unmasked: [])
        super
      end
    end

    # Bytes to store and whether pre-lock public masking succeeded or failed.
    PublicMask = Data.define(:bytes, :masked, :failed, :black_matched) do
      def initialize(bytes:, masked: false, failed: false, black_matched: false)
        super
      end
    end

    Prepared = Data.define(:source, :source_sha256, :output, :raw_sha256,
                           :was_public, :black, :premask, :file)
    Applied = Data.define(:document, :was_public, :file_revision, :event)

    attr_reader :editor, :reason, :confirmed_sha256, :black_mask_status
    attr_accessor :revision

    def initialize(revision, editor:, reason: nil, confirmed_sha256: nil)
      @revision = revision
      @editor = editor
      @reason = reason.to_s.strip
      @confirmed_sha256 = confirmed_sha256
      @black_mask_status = :none
      @demoted_from_public = false
    end

    def demoted_from_public?
      @demoted_from_public
    end

    def apply!(publish: false)
      prepared = nil
      attachment = FoiAttachment.find(revision.foi_attachment_id)
      applied = Disclosures::Blobs::Staging.open(nil) do |staging|
        prepared = prepare_outside_lock(attachment, staging)

        with_apply_locks(attachment) do |document|
          @revision = Revision.lock.find(revision.id)
          yield document if block_given?
          check!(attachment, prepared)
          check_draft_unchanged!(prepared)
          was_public = attachment.is_public?
          demote = publication_state(attachment).
            demote_on_apply?(was_public: was_public)
          apply_bytes!(attachment, prepared, demote_to_requester_only: demote)
          event = record_applied!(attachment)
          Applied.new(document, was_public, attachment.file_revision, event)
        end
      end
      raise Refused, _('The attachment changed. Try again.') unless applied

      @black_mask_status = prepared.black.status
      cleanup_working_copies!(attachment)
      handle_publication_state!(
        attachment,
        document: applied.document, publish: publish,
        was_public: applied.was_public, applied_revision: applied.file_revision,
        premask: premask_to_trust(prepared, applied.was_public)
      )
      applied.event
    rescue Stale
      revision.leave!('superseded')
      raise
    end

    private

    def with_apply_locks(attachment)
      attachment.transaction(requires_new: true) do
        # log_edit_event advances the request's last_event_time.
        if (request_id = attachment.incoming_message&.info_request_id)
          InfoRequest.where(id: request_id).lock('FOR NO KEY UPDATE').pick(:id)
        end
        document = attachment.reload_disclosure_document
        attachment.with_publication_lock(document) { yield document }
      end
    end

    def prepare_outside_lock(initial_attachment, staging)
      @revision = Revision.find(revision.id)
      return unless precheck_ready?(initial_attachment, revision)

      source = initial_attachment.file_revision
      source_bytes = source ? initial_attachment.file.download : ''
      source_sha256 = Digest::SHA256.hexdigest(source_bytes)
      output = output_revision(revision)

      raw_bytes = revision.output_bytes
      raw_sha256 = Digest::SHA256.hexdigest(raw_bytes)
      recorded = revision.output_sha256
      return if recorded.present? && raw_sha256 != recorded

      target = target_identity(initial_attachment, revision)
      raster = revision.kind == 'pdf_redaction'
      was_public = initial_attachment.is_public?
      black = best_effort_black_mask(initial_attachment, raw_bytes, target,
                                     raster: raster)
      premask = prepare_public_bytes(initial_attachment, black, target,
                                     was_public: was_public, raster: raster)
      previous = Identity.new(content_type: initial_attachment.content_type,
                              filename: initial_attachment.filename)
      initial_attachment.content_type = target.content_type
      if revision.output_filename.present?
        initial_attachment.filename = target.filename
      end
      initial_attachment.ensure_filename!
      notes = replacement_metadata(initial_attachment, black,
                                   previous: previous)
      file = staging.copy_file(initial_attachment, premask.bytes,
                               metadata: notes)
      Prepared.new(source, source_sha256, output, raw_sha256, was_public,
                   black, premask, file)
    end

    def precheck_ready?(attachment, rev)
      return false unless rev.ready? && !attachment.erased? &&
                          rev.output.attached?

      confirmed_sha256.nil? ||
        ActiveSupport::SecurityUtils.secure_compare(
          confirmed_sha256.to_s, rev.output_sha256.to_s
        )
    end

    def target_identity(attachment, rev)
      Identity.new(
        content_type: rev.output_content_type.presence ||
                      attachment.content_type,
        filename: rev.output_filename.presence || attachment.filename
      )
    end

    def check!(attachment, prepared)
      unless revision.ready?
        raise Refused, _('This draft is not ready to apply.')
      end
      raise Stale, _('This attachment has been erased.') if attachment.erased?
      unless confirmed_sha256.nil? ||
             ActiveSupport::SecurityUtils.secure_compare(
               confirmed_sha256.to_s, revision.output_sha256.to_s
             )
        raise Refused, _('The confirmation is for a different version of ' \
                         'this draft. Review it again.')
      end

      return unless prepared
      return if attachment.file_revision == prepared.source &&
                revision.source_sha256 == prepared.source_sha256

      raise Stale, _('The attachment has changed since this draft was made. ' \
                     'Make a new draft.')
    end

    def check_draft_unchanged!(prepared)
      recorded = revision.output_sha256
      return if prepared && prepared.output == output_revision(revision) &&
                (recorded.blank? || recorded == prepared.raw_sha256)

      raise Refused, _('The stored draft no longer matches what was reviewed.')
    end

    def output_revision(draft)
      blob = draft.reload_output_blob
      [blob&.id, blob&.checksum, draft.output_content_type,
       draft.output_filename, draft.instructions]
    end

    def publication_state(attachment)
      PublicationState.new(attachment, revision: revision, editor: editor)
    end

    # Drop premask if the attachment became public during unlocked masking.
    def premask_to_trust(prepared, was_public)
      premask = prepared.premask
      return premask unless was_public && !prepared.was_public &&
                            !requester_edit?

      premask.with(masked: false)
    end

    def best_effort_black_mask(attachment, bytes, target, raster:)
      black_set = Masks.black_set(attachment, attachment.disclosure_document)
      if black_set.censor_rules.empty? || bytes.blank?
        return BlackMask.new(status: :none, bytes: bytes)
      end

      format = Disclosures::Formats.for(target.content_type, target.filename,
                                        bytes)
      unless Disclosures::RuleRemask::MASKABLE.include?(format) && !raster
        return BlackMask.new(status: :unmaskable, bytes: bytes)
      end

      masked, black_matched, unmasked = Masks.apply(
        bytes, black_set,
        content_type: target.content_type, filename: target.filename
      )
      if unmasked.any?
        return black_mask_failure(attachment, bytes, target,
                                  fault: unmasked.join('; ').truncate(300),
                                  unmasked: unmasked)
      end

      final = if html_file?(target) && masked != bytes.b
                attachment.sanitise_html(masked)
              else
                masked
              end
      BlackMask.new(status: :applied, bytes: final,
                    black_matched: black_matched)
    rescue AlaveteliTextMasker::PDFMaskingError, Regexp::TimeoutError => e
      fault = "#{e.class}: #{e.message.lines.first.to_s.strip}".truncate(300)
      black_mask_failure(attachment, bytes, target, fault: fault, unmasked: [])
    end

    def black_mask_failure(attachment, bytes, target, fault:, unmasked:)
      fallback = if html_file?(target)
                   attachment.sanitise_html(bytes)
                 else
                   bytes
                 end
      BlackMask.new(status: :failed, bytes: fallback, fault: fault,
                    unmasked: unmasked)
    end

    def prepare_public_bytes(attachment, black, target, was_public:, raster:)
      bytes = black.bytes
      unchanged = PublicMask.new(bytes: bytes, failed: black.status == :failed)
      return unchanged if unchanged.failed
      return unchanged unless was_public && !requester_edit?

      bytes = Disclosures::Tidy.apply(bytes, target.content_type,
                                      target.filename)
      unchanged = unchanged.with(bytes: bytes)
      format = Disclosures::Formats.for(target.content_type, target.filename,
                                        bytes)
      return unchanged unless Disclosures::RuleRemask::MASKABLE.include?(format)
      return unchanged if raster

      mask_set = Masks.public_set(attachment, attachment.disclosure_document)
      return unchanged.with(masked: true) if mask_set.none? || bytes.blank?

      masked, black_matched, unmasked = Masks.apply(
        bytes, mask_set,
        content_type: target.content_type, filename: target.filename
      )
      return unchanged.with(failed: true) if unmasked.any?

      PublicMask.new(bytes: masked, masked: true, black_matched: black_matched)
    rescue AlaveteliTextMasker::PDFMaskingError, Regexp::TimeoutError,
           Disclosures::Tidy::Refused
      unchanged.with(failed: true)
    end

    def apply_bytes!(attachment, prepared, demote_to_requester_only:)
      black = prepared.black
      now = Time.zone.now
      attachment.masked_at = now
      attachment.masking_failed_at = black.status == :failed ? now : nil
      if admin_black_mask? || black.black_matched ||
         prepared.premask.black_matched
        attachment.black_masked = true
      end
      attachment.prominence = 'requester_only' if demote_to_requester_only
      attachment.attach_prepared_file!(prepared.file)
    end

    def replacement_metadata(attachment, black, previous:)
      existing = attachment.file_blob&.metadata || {}
      notes = existing.except(*FoiAttachment::Maskable::FAULT_NOTES,
                              'unmasked_parts', 'identified', 'analyzed')
      if revision.kind == 'pdf_redaction'
        notes['rasterized'] = true
      else
        notes.delete('rasterized')
      end
      notes['manual_black_mask'] = true if admin_black_mask?
      note_black_mask_fault(notes, black) if black.status == :failed
      Disclosures::Formats.record_conversion(
        notes,
        from_content_type: previous.content_type ||
                           revision.source_content_type,
        from_filename: previous.filename || revision.source_filename,
        to_content_type: attachment.content_type,
        to_filename: attachment.filename
      )
    end

    def note_black_mask_fault(notes, black)
      notes['masking_fault'] = black.fault
      notes['served_after_fault'] = 'as_it_came'
      notes['unmasked_parts'] = black.unmasked if black.unmasked.any?
    end

    def html_file?(identity)
      return true if identity.content_type == 'text/html'
      return false if identity.filename.blank?

      filename = identity.filename
      [filename, FoiAttachment.display_form(filename)].any? do |name|
        AlaveteliFileTypes.filename_to_mimetype(name) == 'text/html'
      end
    end

    def admin_black_mask?
      return false if requester_edit?

      revision.instructions['black_mask'] == true || revision.kind == 'upload'
    end

    def requester_edit?
      revision.instructions['by_requester'] == true
    end

    def record_applied!(attachment)
      event = log_edit_event(attachment)
      revision.update!(status: 'applied',
                       applied_by: editor,
                       applied_at: Time.current,
                       reason: reason.presence,
                       info_request_event: event)
      if revision.kind == 'upload'
        Disclosures::SuggestJob.after_upload(attachment)
      end
      event
    end

    def log_edit_event(attachment)
      return unless attachment.info_request

      attachment.info_request.log_event(
        'edit_attachment',
        editor: editor,
        reason: reason.presence || 'Redacted in editor',
        foi_attachment_id: attachment.id,
        attachment_management_revision_id: revision.id,
        attachment_management_kind: revision.kind,
        output_sha256: revision.output_sha256,
        engine: revision.engine
      )
    end

    def cleanup_working_copies!(attachment)
      Revision.open.where(foi_attachment_id: attachment.id).
        where.not(id: revision.id).find_each { _1.leave!('superseded') }
      revision.output.purge if revision.output.attached?
      Previews.clear(attachment.id)
      return unless attachment.info_request

      RegulatorPack.purge_for_request!(attachment.info_request.id)
    end

    def handle_publication_state!(attachment, **options)
      state = publication_state(attachment)
      state.settle!(**options)
      @demoted_from_public = state.demoted_from_public?
    end
  end
end
