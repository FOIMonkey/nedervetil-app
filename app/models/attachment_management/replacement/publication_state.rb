module AttachmentManagement
  class Replacement
    # Settles attachment/document visibility after Replacement writes new bytes:
    # queues requester edits for review, publishes, or rechecks public files.
    class PublicationState
      PublicCopy = Data.define(:bytes, :format, :mask_set, :rules, :maskable)
      Prepared = Data.define(:file, :black_matched, :render, :clean)

      attr_reader :attachment, :revision, :editor

      def initialize(attachment, revision:, editor:)
        @attachment = attachment
        @revision = revision
        @editor = editor
        @demoted_from_public = false
      end

      def demoted_from_public?
        @demoted_from_public
      end

      # Demote in the same transaction as the byte swap to prevent exposure.
      def demote_on_apply?(was_public:, publish:)
        return false unless was_public
        return true unless requester_edit?

        publish || requester_review_required?(attachment.disclosure_document)
      end

      def settle!(document:, applied_revision:, publish:, was_public:, premask:)
        if was_public && !requester_edit?
          return recheck_public_replacement!(document, premask,
                                             applied_revision)
        end

        publish_now = with_applied_revision(document, applied_revision) do
          record_new_format!(document) if document
          next unless requester_edit?

          if requester_review_required?(document)
            demote_to_private!(document)
            document&.log!('review_requested', user: editor)
            next false
          end
          publish
        end
        publish_straight_away!(document, applied_revision) if publish_now
      end

      private

      def with_applied_revision(document, applied_revision)
        attachment.with_publication_lock(document) do
          next if attachment.erased? || document&.erased?

          yield if attachment.file_revision == applied_revision
        end
      end

      def requester_edit?
        revision.instructions['by_requester'] == true
      end

      def requester_review_required?(document)
        return true if Disclosures.review_requester_redactions?
        return true if revision.instructions['blue_rule_matched'] == true

        document.present? && Disclosures::ReviewSubmission.required?(document)
      end

      def record_new_format!(document)
        new_format = Disclosures::Formats.declared(attachment.content_type,
                                                   attachment.filename)
        return if document.format == new_format

        document.update_columns(format: new_format, updated_at: Time.current)
      end

      def recheck_public_replacement!(document, premask, applied_revision)
        attachment.reload
        document&.reload
        source = Disclosures::SourceRevision.of(attachment, document)
        return unless source.file == applied_revision

        target = public_target?(document)
        # A later publish has already checked and rebuilt its own pages.
        return if attachment.is_public? && target

        Disclosures::Blobs::Staging.open(document) do |staging|
          if target && attachment.prominence == 'requester_only'
            prepared = prepare_public_copy(document, premask, staging)
          end
          with_applied_revision(document, applied_revision) do
            current = Disclosures::SourceRevision.of(attachment, document)
            next unless source == current

            record_new_format!(document) if document
            settle_public_copy!(document, prepared)
          end
        end
      rescue ActiveRecord::RecordNotFound
        nil
      end

      def settle_public_copy!(document, prepared)
        return apply_public_copy!(document, prepared) if prepared

        @demoted_from_public = true
        attachment.make_requester_only! if attachment.is_public?
        document&.purge_public_pages!(later: true)
      end

      def public_target?(document)
        !document || document.published?
      end

      def apply_public_copy!(document, prepared)
        attachment.black_masked = true if prepared.black_matched
        if prepared.file
          attachment.attach_prepared_file!(prepared.file)
        elsif attachment.black_masked_changed?
          attachment.update!(black_masked: true)
        end

        if prepared.clean
          prepared.render&.apply!(document)
          attachment.make_public!
          Disclosures::TopicMatch.record(document) if document
        else
          demote_from_public!(document)
        end
      end

      def prepare_public_copy(document, premask, staging)
        prepared = Prepared.new(nil, false, nil, false)
        return prepared if attachment.masking_failed? || premask.failed

        copy = read_public_copy(document)
        if copy.maskable && !premask.masked
          bytes, black_matched = remask_replacement(copy.bytes, copy.mask_set)
          return prepared if bytes.nil?

          file = staging.copy_file(attachment, bytes) if bytes != copy.bytes.b
          prepared = prepared.with(file: file, black_matched: black_matched)
          copy = copy.with(bytes: bytes)
        end
        return prepared if rule_words_left?(copy, document)
        return prepared.with(clean: true) unless document

        render = Disclosures::Renderer.new(document, attachment: attachment).
          prepare(copy.bytes, staging)
        prepared.with(render: render, clean: public_pages_clean?(render, copy))
      rescue StandardError => e
        Rails.logger.warn("Attachment replacement could not be checked " \
                          "attachment_id=#{attachment.id} #{e.class}")
        prepared
      end

      def read_public_copy(document)
        bytes = attachment.file.attached? ? attachment.file.download : ''
        format = Disclosures::Formats.for(attachment.content_type,
                                          attachment.filename, bytes)
        raster = attachment.rasterized?
        mask_set = Masks.public_set(attachment, document)
        PublicCopy.new(
          bytes: bytes,
          format: format,
          mask_set: mask_set,
          rules: mask_set.censor_rules,
          maskable: Disclosures::RuleRemask::MASKABLE.include?(format) &&
                    !raster
        )
      end

      def remask_replacement(bytes, mask_set)
        return [bytes, false] if mask_set.none? || bytes.blank?

        masked, black_matched, unmasked = Masks.apply(
          bytes, mask_set,
          content_type: attachment.content_type,
          filename: attachment.filename
        )
        [masked, black_matched] if unmasked.empty?
      end

      # Fail closed for unreadable ('other') formats when rules exist.
      def rule_words_left?(copy, document)
        return false unless copy.rules.any?
        return true if copy.format == 'other'
        return false unless copy.maskable || copy.format != 'image'

        Disclosures::RuleCheck.found?(document || attachment, copy.bytes,
                                      format: copy.format, rules: copy.rules)
      end

      def public_pages_clean?(render, copy)
        notes = render.attributes.fetch(:render_notes)
        return false if notes['rule_matches']
        if copy.rules.any? && render.pages.any? { |page|
             text = page.attributes[:text].to_s
             Disclosures::RuleCheck.matched?(copy.rules, text)
           }
          return false
        end
        return true if copy.maskable

        Array(notes['always_removed_pages']).empty? &&
          Array(notes['masked_pages']).empty?
      end

      def demote_from_public!(document)
        @demoted_from_public = true
        demote_to_private!(document)
      end

      def demote_to_private!(document)
        now = Time.current
        attachment.make_requester_only!(at: now)
        return unless document

        document.purge_public_pages!(later: true)
        return unless document.published?

        document.update_columns(state: 'draft',
                                withdrawn_at: nil,
                                withdrawn_by_id: nil,
                                withdrawal_kind: nil,
                                withdrawal_reason: nil,
                                updated_at: now)
      end

      def publish_straight_away!(document, applied_revision)
        if document
          authorize = -> {
            unless document.foi_attachment.file_revision == applied_revision
              raise Disclosures::Error::Refused,
                    _('The attachment changed. Try again.')
            end
            Disclosures::RequesterPublication.check_permission!(document,
                                                               editor.reload)
          }
          Disclosures::Publication.new(document, user: editor).
            publish!(authorize: authorize)
        else
          with_applied_revision(nil, applied_revision) {
  attachment.make_public!
}
        end
      rescue Disclosures::Error::NeedsAdmin => e
        with_applied_revision(document, applied_revision) do
          demote_to_private!(document)
          details = { reason: e.message, findings: e.findings.presence }.compact
          document.log!('review_requested', user: editor, **details)
        end
      end
    end
  end
end
