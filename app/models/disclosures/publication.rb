module Disclosures
  # Publishes, withdraws, and erases one-file disclosure documents.
  class Publication
    DELETED = 'Its request was deleted before it was ever published, so ' \
              'it can’t be published.'.freeze

    attr_reader :document, :user

    Prepared = Data.define(:source, :rule_revisions, :render, :file, :converted,
                           :rasterized, :black_matched)
    Copy = Data.define(:bytes, :identity, :metadata, :converted, :black_matched)

    def initialize(document, user:)
      @document = document
      @user = user
    end

    def publish!(authorize: nil, expected: nil, **)
      document.reload
      if expected && expected != SourceRevision.key(document)
        raise Error::Refused, _('The attachment changed. Check it again.')
      end

      Blobs::Staging.open(document) do |staging|
        prepared = prepare(staging)
        attachment = document.foi_attachment
        result = Document.transaction(requires_new: true) do
          attachment.with_publication_lock(document) do
            authorize&.call
            commit!(prepared, attachment: attachment)
            yield if block_given?
            true
          end
        end
        result || raise(Error::Refused, _('The attachment changed. Try again.'))
      end
    end

    def prepare(staging)
      Current.set(page_memo: {}) do
        CensorRule.uncached { prepare_current(staging) }
      end
    end

    # The caller holds the document and attachment locks.
    def commit!(prepared, attachment: document.foi_attachment)
      check_ready!(attachment)
      unless prepared.source == SourceRevision.of(attachment, document)
        raise Error::Refused, _('The attachment changed. Check it again.')
      end

      RuleCheck.lock_for_publication!
      unless prepared.rule_revisions == RuleCheck.revisions_for(document)
        raise Error::Refused, _('Censoring rules changed. Check it again.')
      end

      enforce_requester_safety!(prepared)
      store_public_file!(attachment, prepared)
      record_published!(attachment, prepared.render)
      if prepared.converted && (request_id = attachment.info_request&.id)
        ActiveRecord.after_all_transactions_commit do
          RegulatorPack.purge_for_request!(request_id)
        end
      end
      true
    end

    def withdraw!(reason:)
      if reason.to_s.strip.empty?
        raise Error::Refused, _('Say why it is being withdrawn.')
      end

      document.with_lock do
        unless document.stage_in?(:listed, :unlisted)
          raise Error::Refused, _('This document is not published.')
        end

        if document.foi_attachment&.is_public?
          document.foi_attachment.make_requester_only!
        end
        document.withdraw!(kind: 'manual',
                           reason: reason.to_s.strip.truncate(500),
                           by: user)
        document.purge_public_pages!(later: true)
        document.log!('withdrawn', user: user)
      end
    end

    def erase!(reason: nil)
      document.with_lock do
        return false if document.stage_in?(:erasing, :erased)

        now = Time.current
        document.withdraw!(kind: 'erased', reason: reason, by: user)
        document.update_columns(erased_at: now, updated_at: now)
        document.purge_public_pages!(later: true)
        document.purge_document_work!

        attachment = document.foi_attachment
        if attachment
          if attachment.incoming_message_id.nil?
            if attachment.file.attached?
              blob = attachment.file_blob
              attachment.file.detach
              ActiveRecord.after_all_transactions_commit { blob.purge_later }
            end
            attachment.hide_as_erased!(at: now)
          elsif attachment.is_public?
            attachment.make_requester_only!(at: now)
          end
        end
        document.log!('erased', user: user)
        true
      end
    end

    private

    def prepare_current(staging)
      attachment = document.foi_attachment
      check_ready!(attachment)
      source = SourceRevision.of(attachment, document)
      rule_revisions = RuleCheck.revisions_for(document)
      copy = prepare_copy(attachment)
      identity = copy.identity
      render = Renderer.new(document, attachment: identity).
        prepare(copy.bytes, staging)
      if copy.metadata
        file = staging.copy_file(attachment, copy.bytes,
                                 filename: identity.filename,
                                 content_type: identity.content_type,
                                 metadata: copy.metadata)
      end
      Prepared.new(source, rule_revisions, render, file, copy.converted,
                   identity.rasterized?, copy.black_matched)
    end

    def store_public_file!(attachment, prepared)
      attachment.black_masked = true if prepared.black_matched
      if prepared.file
        attachment.masked_at = Time.current
        attachment.masking_failed_at = nil
        attachment.attach_prepared_file!(prepared.file)
      elsif attachment.black_masked_changed?
        attachment.update!(black_masked: true)
      end
    end

    def enforce_requester_safety!(prepared)
      return if admin_publisher?

      reason = requester_safety_block(prepared)
      return unless reason

      raise Error::NeedsAdmin.new(
        reason, findings: prepared.render.attributes[:hidden_content]
      )
    end

    def check_ready!(attachment)
      refuse_if_deleted_before_published!
      if document.erasure_started?
        raise Error::Refused, _('It has been erased.')
      end

      refuse_unless_file_ready!(attachment)
      if Ability::RequesterVisible.own(attachment) != :requester &&
         !(document.restoring_hidden_file? && admin_publisher?)
        raise Error::Refused, _('This file is hidden. It can’t be published.')
      end

      ensure_source_visible!(attachment) unless document.request_deleted?
    end

    def refuse_if_deleted_before_published!
      return unless document.request_deleted? && !document.ever_published?

      raise Error::Refused, DELETED
    end

    def refuse_unless_file_ready!(attachment)
      unless attachment && !attachment.erased? &&
             !attachment.masking_failed? && attachment.file.attached?
        raise Error::Refused, _('There is no file ready to publish.')
      end
    end

    def ensure_source_visible!(attachment)
      message = attachment.incoming_message
      request = message&.info_request
      if message.nil? || request.nil? ||
         Ability::RequesterVisible.own(message) != :requester ||
         !Ability::RequesterVisible.requester?(request)
        raise Error::Refused,
              _('The reply or request is hidden, so it can’t be published.')
      end
    end

    def admin_publisher?
      user.present? && Ability.new(user).can?(:publish_document, document)
    end

    def requester_safety_block(prepared)
      notes = prepared.render.attributes.fetch(:render_notes)
      if Array(notes['always_removed_pages']).any?
        return _('This file contains a sign-in link or request reply address ' \
                 'that can’t be published automatically. An admin needs to ' \
                 'check it first.')
      end
      if notes['rule_matches']
        return _('This file needs a site privacy check before it can be ' \
                 'shared. An admin needs to check it first.')
      end
      if Array(notes['risky_hidden']).any? &&
         !FoiAttachment::SpreadsheetHold.reviewed?(document.foi_attachment)
        return _('This file has hidden content that needs an admin’s check ' \
                 'before it can go public.')
      end
      return unless check_masked_pages?(prepared, notes)
      return unless Array(notes['masked_pages']).any?

      _('This file contains personal details that couldn’t be masked ' \
        'automatically. An admin needs to check it first.')
    end

    def check_masked_pages?(prepared, notes)
      !RuleRemask::MASKABLE.include?(prepared.render.attributes[:format]) ||
        prepared.rasterized ||
        prepared.render.pages.any? { |page|
  page.attributes[:text_source] == 'ocr'
} ||
        notes['ocr_flagged'].present?
    end

    def prepare_copy(attachment)
      bytes = attachment.file.download
      if Formats.legacy_doc?(attachment.content_type, attachment.filename)
        return prepare_legacy_copy(attachment, bytes)
      end

      identity = Renderer::Source.new(attachment.content_type,
                                      attachment.filename,
                                      attachment.rasterized?)
      matched = []
      masked = Masking.public_masked_bytes(bytes, attachment, document,
                                                   matched: matched)
      metadata = if masked.b != bytes.b
                   Masking.kept_analysis(attachment) ||
                     file_metadata(attachment)
                 end
      Copy.new(masked, identity, metadata, false, matched.any?(&:black?))
    end

    def prepare_legacy_copy(attachment, bytes)
      raise Error::Refused, _(Formats::REFUSED) unless Formats.ole2?(bytes)

      extension = Formats.safe_extension(attachment.filename,
                                         attachment.content_type)
      identity = Renderer::Source.new(
        'application/pdf', pdf_filename_for(attachment), false
      )
      pdf = LegacyOffice.to_pdf(bytes, extension: extension)
      matched = []
      masked = Masking.public_masked_bytes(
        pdf, attachment, document, content_type: identity.content_type,
                                   filename: identity.filename, matched: matched
      )
      metadata = Formats.record_conversion(
        file_metadata(attachment), from_content_type: attachment.content_type,
                                   from_filename: attachment.filename,
                                   to_content_type: identity.content_type,
                                   to_filename: identity.filename
      )
      Copy.new(masked, identity, metadata, true, matched.any?(&:black?))
    end

    def file_metadata(attachment)
      attachment.file_blob.metadata.except('identified', 'analyzed')
    end

    def record_published!(attachment, render)
      now = Time.current
      attachment.update_columns(masked_at: now) if attachment.masked_at.nil?
      attachment.make_public!(at: now)
      render.apply!(
        document,
        state: 'published',
        public_body_id: document.authority&.id || document.public_body_id,
        published_at: now,
        published_by: user,
        first_published_at: document.first_published_at || now,
        updated_by: user,
        withdrawn_at: nil,
        withdrawn_by: nil,
        withdrawal_kind: nil,
        withdrawal_reason: nil
      )
      TopicMatch.record(document)
      document.log!('published', user: user)
    end

    def pdf_filename_for(attachment)
      base = attachment.redacted_filename.sub(/\.[A-Za-z0-9]{1,5}\z/, '')
      "#{base}.pdf"
    end
  end
end
