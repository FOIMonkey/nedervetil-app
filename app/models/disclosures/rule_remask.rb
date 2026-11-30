module Disclosures
  # Applies a saved censor rule to an attachment.
  module RuleRemask
    MASKABLE = %w[pdf text csv].freeze

    module_function

    def apply_to_attachment!(attachment, rule)
      return :skipped if attachment.erased? || !attachment.file.attached?

      unless attachment.is_public?
        return :skipped unless rule.black?

        FoiAttachment::MaskJob.unlock!(attachment)
        FoiAttachment::MaskJob.perform_now(attachment)
        return :masked
      end

      apply_to_public!(attachment, rule)
    end

    def remask_after_removal!(attachment)
      return false if attachment.erased? || attachment.is_public?
      return false unless attachment.black_masked?
      return false if attachment.manual_black_mask?

      attachment.remask_from_email!
    end

    Match = Data.define(:file_hit, :details_hit, :format, :raster) do
      def any? = file_hit || details_hit
      def maskable? = file_hit && MASKABLE.include?(format) && !raster
    end
    Takedown = Data.define(:match, :source, :withdrawn_at)
    Prepared = Data.define(:file, :masked, :render, :problem, :rules)

    def source_revision(attachment, document)
      [SourceRevision.of(attachment, document), document&.updated_at]
    end

    def apply_to_public!(attachment, rule)
      document = attachment.disclosure_document ||
                 attachment.reload_disclosure_document
      attachment.reload
      document&.reload
      down = hide_for_remask!(attachment, document, rule)
      return down unless down.is_a?(Takedown)

      remask_public_file!(attachment, document, down, rule)
    rescue ActiveRecord::RecordNotFound
      :skipped
    end

    def match_for(attachment, document, rules)
      bytes = attachment.file.download
      format = Formats.for(attachment.content_type, attachment.filename, bytes)
      raster = attachment.rasterized?
      file_hit = if raster
                   raster_match?(attachment, document, rules)
                 else
                   file_match?(attachment, document, bytes, format, rules)
                 end
      details_hit = document && details_match?(document, rules)
      Match.new(file_hit, details_hit, format, raster)
    end

    def leave_private_without_masking!(attachment, document, down, rule)
      match = down.match
      if rule.black? && match.file_hit
        if match.raster
          attachment.with_publication_lock(document) do
            if down.source == source_revision(attachment, document) &&
               still_down?(attachment, document, down) && current_rule?(rule)
              hide_unmaskable_black_match!(attachment)
            end
          end
        else
          FoiAttachment::MaskJob.unlock!(attachment)
          FoiAttachment::MaskJob.perform_now(attachment)
        end
      end
      :left_private
    end

    def remask_public_file!(attachment, document, down, rule)
      attachment.reload
      document&.reload
      source = source_revision(attachment, document)
      return :left_private unless down.source == source
      return :left_private unless current_rule?(rule)
      unless down.match.maskable?
        return leave_private_without_masking!(attachment, document, down, rule)
      end

      Blobs::Staging.open(document) do |staging|
        match = down.match
        prepared = prepare_remask(attachment, document, rule, match, staging)
        restore_public!(attachment, document, down, prepared, rule)
      end
    rescue ActiveRecord::RecordNotFound
      :left_private
    end

    def prepare_remask(attachment, document, rule, match, staging)
      prepared = Prepared.new(nil, false, nil, :masking_failed,
                              RuleCheck.revisions_for(document || attachment))
      bytes = attachment.file.download
      masked_bytes = mask_with_rule(attachment, bytes, rule)
      return prepared unless masked_bytes

      bytes_changed = masked_bytes != bytes.b
      file = staging.copy_file(attachment, masked_bytes) if bytes_changed
      prepared = prepared.with(file: file, masked: true)
      format = Formats.for(attachment.content_type, attachment.filename,
                           masked_bytes)
      if RuleCheck.found?(document || attachment, masked_bytes,
                          format: format, rules: [rule])
        return prepared.with(problem: :words_remain)
      end

      return prepared.with(problem: nil) unless document

      render = render_after_mask(document, attachment, masked_bytes, staging)
      checked_render(prepared, render, rule, match, !bytes_changed)
    rescue AlaveteliTextMasker::PDFMaskingError, Regexp::TimeoutError
      prepared
    end

    def checked_render(prepared, render, rule, match, unchanged)
      unchanged_pdf = unchanged && match.format == 'pdf'
      unless render && RuleCheck.clean_remask?(render, rule,
                                               unchanged_pdf: unchanged_pdf)
        return prepared.with(problem: :pages_not_clean)
      end

      prepared.with(render: render,
                    problem: (:details_match if match.details_hit))
    end

    # Returns masked bytes, or nil if non-zip parts could not be masked.
    def mask_with_rule(attachment, bytes, rule)
      unmasked = []
      masked = Masking.apply_rules(
        bytes,
        content_type: attachment.content_type,
        filename: attachment.filename,
        rules: [rule],
        unmasked: unmasked
      )
      unmasked -= [AlaveteliTextMasker::UNMASKED_ZIP]
      return if unmasked.any?

      masked.b
    end

    def store_masking!(attachment, prepared, rule)
      return unless prepared.masked

      if prepared.file
        attachment.masked_at = Time.current
        attachment.masking_failed_at = nil
        attachment.black_masked = true if rule.black?
        attachment.attach_prepared_file!(prepared.file)
      elsif rule.black? && !attachment.black_masked?
        attachment.update!(black_masked: true)
      end
    end

    def render_after_mask(document, attachment, bytes, staging)
      Renderer.new(document, attachment: attachment).prepare(bytes, staging)
    rescue StandardError => e
      Rails.logger.warn("Disclosures::Document #{document.id}: page rebuild " \
                        "failed (#{e.class})")
      nil
    end

    # Black rules hide the file from the requester too, unless only document
    # metadata (:details_match) matched.
    def leave_private!(attachment, rule, problem)
      case problem
      when :masking_failed
        reason = 'A masking rule failed on this file.'
        attachment.hide_for_black_rule!(reason: reason) if rule.black?
      when :words_remain, :pages_not_clean
        hide_unmaskable_black_match!(attachment) if rule.black?
      end
      :left_private
    end

    def hide_for_remask!(attachment, document, rule)
      return :skipped unless public_source?(attachment, document)

      source = source_revision(attachment, document)
      match = match_for(attachment, document, [rule])
      return unchanged_result(attachment, document, source) unless match.any?

      attachment.with_publication_lock(document) do
        next :skipped unless public_source?(attachment, document)
        next :skipped unless current_rule?(rule)

        check_source!(attachment, document, source)
        withdrawn_at = take_down!(attachment, document)
        Takedown.new(match, source_revision(attachment, document), withdrawn_at)
      end || :skipped
    end

    def unchanged_result(attachment, document, source)
      attachment.reload
      document&.reload
      return :skipped unless public_source?(attachment, document)

      check_source!(attachment, document, source)
      :unchanged
    end

    def check_source!(attachment, document, source)
      return if source == source_revision(attachment, document)

      raise Error::Stale, 'Public file changed while checking a censor rule'
    end

    def public_source?(attachment, document)
      !document&.erasure_started? && !attachment.erased? &&
        attachment.is_public? && attachment.file.attached?
    end

    def take_down!(attachment, document)
      attachment.make_requester_only!
      return unless document&.published?

      document.withdraw!(
        kind: 'source_changed',
        reason: 'Taken down for a site privacy check. An admin will ' \
                'review it before it can be shared again.'
      )
      document.purge_public_pages!(later: true)
      document.withdrawn_at
    end

    def still_down?(attachment, document, down)
      return false if attachment.erased?
      return false unless attachment.prominence == 'requester_only'
      return true unless document

      !document.erasure_started? && document.withdrawn? &&
        document.withdrawal_kind == 'source_changed' &&
        down.withdrawn_at && document.withdrawn_at == down.withdrawn_at
    end

    def current_rule?(rule)
      CensorRule.exists?(id: rule.id, updated_at: rule.updated_at)
    end

    def restore_public!(attachment, document, down, prepared, rule)
      attachment.with_publication_lock(document) do
        unless can_restore?(attachment, document, down, prepared, rule)
          next :left_private
        end

        store_masking!(attachment, prepared, rule)
        problem = prepared.problem
        next leave_private!(attachment, rule, problem) if problem
        next :left_private if document && prepared.render.pages.empty?

        now = Time.current
        attachment.make_public!(at: now)
        restore_document!(document, prepared.render, now) if document
        :republished
      end || :left_private
    end

    def restore_document!(document, render, now)
      render.apply!(document, state: 'published', withdrawn_at: nil,
                              withdrawn_by_id: nil, withdrawal_kind: nil,
                              withdrawal_reason: nil, updated_at: now)
      TopicMatch.record(document)
    end

    def can_restore?(attachment, document, down, prepared, rule)
      still_down?(attachment, document, down) &&
        !attachment.masking_failed? && current_rule?(rule) &&
        down.source == source_revision(attachment, document) &&
        prepared.rules == RuleCheck.revisions_for(document || attachment)
    end

    def details_match?(document, rules)
      fields = [document.title, document.description].compact
      fields.any? { |value| RuleCheck.matched?(rules, value.to_s) }
    rescue RuleCheck::Unreadable => e
      Rails.logger.warn('rule_remask_details_unreadable ' \
                        "document_id=#{document.id} #{e.class}")
      true
    end

    def file_match?(attachment, document, bytes, format, rules)
      return true if page_text_match?(document, rules)

      RuleCheck.match?(document || attachment, bytes,
                       rules: rules, format: format)
    rescue RuleCheck::Unreadable
      true
    end

    def raster_match?(attachment, document, rules)
      return true if page_text_match?(document, rules)
      return false unless attachment.raw_email&.kept?

      raw = attachment.original_attributes
      raw_bytes = raw[:body]
      return false if raw_bytes.blank?

      format = Formats.for(raw[:content_type], raw[:filename], raw_bytes)
      RuleCheck.match?(document || attachment, raw_bytes.b,
                       rules: rules, format: format)
    rescue RuleCheck::Unreadable
      true
    rescue RawEmail::Erasable::ErasedError,
           FoiAttachment::MissingError, ActiveStorage::FileNotFoundError
      false
    end

    def page_text_match?(document, rules)
      return false unless document

      document.pages.any? { |page| RuleCheck.matched?(rules, page.text.to_s) }
    rescue RuleCheck::Unreadable
      true
    end

    def hide_unmaskable_black_match!(attachment)
      attachment.hide_for_black_rule!(
        reason: 'A masking rule matched this file.'
      )
    end

    private_class_method :leave_private_without_masking!, :prepare_remask,
                         :checked_render, :take_down!, :can_restore?,
                         :restore_document!, :unchanged_result, :check_source!,
                         :mask_with_rule, :store_masking!,
                         :render_after_mask, :leave_private!
  end
end
