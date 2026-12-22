# In-place masking of FoiAttachment stored files.
module FoiAttachment::Maskable
  extend ActiveSupport::Concern

  FAULT_NOTES = %w[masking_fault served_after_fault].freeze
  CONVERSION_NOTES = %w[converted_from_content_type
                        converted_from_extension].freeze
  MaskResult = Data.define(:bytes, :matched, :unmasked, :error)

  included do
    scope :masked, -> { where.not(masked_at: nil) }
    scope :unmasked, -> { where(masked_at: nil) }
  end

  def masked?
    file.attached? && masked_at.present? && masked_at < Time.zone.now
  end

  def masking_failed?
    masking_failed_at.present?
  end

  attr_reader :masking_error

  def unmasked_parts
    Array(mask_notes['unmasked_parts'])
  end

  def masking_fault
    fault = mask_notes['masking_fault'] or return

    [mask_notes['served_after_fault']&.to_sym, fault]
  end

  # Masks the stored file in place with black rules; never reads RawEmail.
  def mask
    ensure_not_erased!
    @masking_error = nil
    expected = file_revision
    current = stored_bytes(file_blob)

    result = prepare_mask(current, content_type, filename)
    changed = result.bytes.b != current.b
    stored = store_masked!(result.bytes, expected: expected,
                                         changed: changed) do
      if result.error
        record_fault
        remember_fault(result.error)
      else
        attrs = { masked_at: Time.zone.now, masking_failed_at: nil }
        attrs[:black_masked] = true if result.matched
        update(attrs)
        remember_mask(result.unmasked)
      end
    end
    @masking_error = result.error if stored
    return unless stored && !result.error && changed && main_body_part?

    incoming_message&.clear_in_database_caches!
  end

  def remask_from_email!
    @masking_error = nil
    return false unless raw_email&.kept? && !erased?

    expected = file_revision
    source = email_mask_source
    result = Current.without_memo do
      CensorRule.uncached do
        prepare_mask(source.fetch(:body), source.fetch(:content_type),
                     source[:filename].presence || filename)
      end
    end
    stored = Disclosures::Blobs::Staging.open(nil) do |staging|
      file_copy = prepare_restored_file(source, result, staging)
      with_masking_lock(expected) do
        return false if manual_black_mask? || !raw_email&.kept?

        restore_masked_file!(file_copy, result)
      end
    end
    return false unless stored

    @masking_error = result.error
    applied_revisions.reset
    ActiveRecord.after_all_transactions_commit do
      AttachmentManagement::Previews.clear(id)
    end
    true
  end

  def manual_black_mask?
    file_blob&.metadata&.dig('manual_black_mask') == true
  end

  def rasterized?
    file_blob&.metadata&.dig('rasterized') == true
  end

  def clear_rasterized_metadata!
    return unless file.attached? && file_blob&.metadata&.key?('rasterized')

    file_blob.update!(metadata: file_blob.metadata.except('rasterized'))
  end

  def html_attachment?(type = content_type, name = filename)
    return true if type == 'text/html'
    return false if name.blank?

    [name, FoiAttachment.display_form(name)].any? do |candidate|
      AlaveteliFileTypes.filename_to_mimetype(candidate) == 'text/html'
    end
  end

  def start_again!
    if manual_black_mask?
      raise Disclosures::Error::Refused,
            _('An admin has redacted this file, so it can’t be restored ' \
              'from the email.')
    end
    return :email_gone unless raw_email&.kept?

    return :restored if remask_from_email!

    raise Disclosures::Error::Refused, _('The attachment changed. Try again.')
  end

  def mask_later
    FoiAttachment::MaskJob.perform_later(self)
  end

  def mask_siblings
    return unless incoming_message

    incoming_message.foi_attachments.each do |sibling|
      next if sibling == self
      next if sibling.masked? || sibling.erased?

      FoiAttachment::MaskJob.unlock!(sibling)
      FoiAttachment::MaskJob.perform_now(sibling)
    end
  end

  def masked_default_body
    apply_censor_rules(default_body, content_type,
                       redacted_attribute: :default_body, masked: true)
  rescue AlaveteliTextMasker::PDFMaskingError, Regexp::TimeoutError
    default_body
  end

  private

  def email_mask_source
    raw = original_attributes
    unless main_body_part?
      type = raw[:content_type].presence || content_type
      return raw.merge(content_type: type)
    end

    body = incoming_message.normalize_main_body(
      self, raw[:body], content_type: raw[:content_type]
    )
    { body: body, content_type: 'text/plain' }
  end

  # Swap the blob pointer so readers of the previous version keep its bytes
  # until the restored file and its masking state commit together.
  def prepare_restored_file(source, result, staging)
    target = dup
    target.content_type = source.fetch(:content_type)
    target.filename = source[:filename] if source[:filename].present?
    target.ensure_filename!
    notes = (file_blob&.metadata || {}).except(
      'identified', 'analyzed', 'rasterized', 'unmasked_parts',
      *CONVERSION_NOTES, *FAULT_NOTES
    )
    notes['unmasked_parts'] = result.unmasked if result.unmasked.any?
    notes.merge!(fault_notes(result.error)) if result.error
    staging.copy_file(self, result.bytes, filename: target.filename,
                                          content_type: target.content_type,
                                          metadata: notes)
  end

  def restore_masked_file!(file, result)
    self.black_masked = result.matched
    self.masked_at = Time.current
    self.masking_failed_at = (masked_at if result.error)
    attach_prepared_file!(file)
    applied_revisions.update_all(status: 'superseded', updated_at: Time.current)
  end

  def stored_bytes(blob)
    unless blob
      raise FoiAttachment::MissingError, "attachment missing (ID=#{id})"
    end

    blob.download
  rescue ActiveStorage::FileNotFoundError
    raise FoiAttachment::MissingError,
          "attachment missing from storage (ID=#{id})"
  end

  def prepare_mask(current, type, name)
    unmasked = []
    body, matched = mask_bytes(current, unmasked, type)
    body = sanitise_html(body) if html_attachment?(type, name)
    MaskResult.new(body, matched, unmasked, nil)
  rescue Regexp::TimeoutError, AlaveteliTextMasker::PDFMaskingError => e
    fallback = html_attachment?(type, name) ? sanitise_html(current) : current
    MaskResult.new(fallback, false, [], e)
  end

  def mask_bytes(current, unmasked, type)
    source = if AlaveteliTextMasker::TEXT_MASK.include?(type)
               convert_string_to_utf8(current, 'UTF-8').string
             else
               current
             end
    matched = []
    masked = apply_censor_rules(source, type,
                                redacted_attribute: :body,
                                masked: true,
                                unmasked: unmasked,
                                matched: matched)
    [masked, matched.any?]
  end

  def record_fault
    update(masked_at: Time.zone.now,
           masking_failed_at: masking_failed_at || Time.zone.now)
  end

  def remember_mask(unmasked)
    return unless file.attached?

    notes = file_blob.metadata.except(*FAULT_NOTES, 'unmasked_parts')
    notes['unmasked_parts'] = unmasked if unmasked.any?
    file_blob.update!(metadata: notes) unless notes == file_blob.metadata
  end

  def remember_fault(fault)
    ConversionFailure.record(id, fault)
    return unless file.attached?

    file_blob.update!(metadata: file_blob.metadata.merge(fault_notes(fault)))
  end

  def fault_notes(fault)
    what = "#{fault.class}: #{fault.message.lines.first.to_s.strip}".
           truncate(300)
    { 'masking_fault' => what, 'served_after_fault' => 'as_it_came' }
  end

  def mask_notes
    return {} if erased? || masked_at.blank?
    return {} unless file.attached?

    file_blob.metadata
  end
end
