# Active Storage file persistence for FoiAttachment.
module FoiAttachment::StoredFile
  extend ActiveSupport::Concern

  def stored_state
    return :erased if erased?
    return :failed if masking_failed?

    masked_at ? :masked : :unmasked
  end

  # store_file! can change bytes without changing blob id.
  def file_revision
    blob = reload_file_blob
    [blob.id, blob.checksum] if blob
  end

  def store_file!(data, content_type: nil)
    bytes = data.to_s
    self.hexdigest ||= Digest::MD5.hexdigest(bytes)
    self.content_type = content_type if content_type
    ensure_filename!

    if file.attached?
      file_blob.content_type = self.content_type if content_type
      file_blob.filename = filename if filename.present?
      upload_stored(bytes)
    else
      file.attach(io: StringIO.new(bytes), filename: filename,
                  content_type: self.content_type)
    end

    @cached_body = bytes.dup.force_encoding('ASCII-8BIT')
    update_display_size!
  end

  def replace_file!(data, content_type: nil, metadata: nil)
    bytes = data.to_s
    self.hexdigest ||= Digest::MD5.hexdigest(bytes)
    self.content_type = content_type if content_type
    ensure_filename!

    preserved = if metadata.nil?
                  (file_blob&.metadata || {}).except('identified', 'analyzed')
                else
                  metadata
                end

    @cached_body = bytes.dup.force_encoding('ASCII-8BIT')
    update_display_size!

    new_blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new(bytes),
      filename: filename,
      content_type: self.content_type,
      service_name: :attachments,
      metadata: preserved,
      identify: false
    )
    file.attach(new_blob)
    save! if persisted?
    incoming_message&.clear_in_database_caches! if main_body_part?
  end

  # The caller has already uploaded the immutable blob and checked the
  # source revision under the document and attachment locks.
  def attach_prepared_file!(copy)
    self.hexdigest ||= copy.hexdigest
    self.content_type = copy.content_type
    self[:filename] = copy.filename
    @cached_body = nil
    update_display_size!(copy.blob.byte_size)
    file.attach(copy.blob)
    save!
    return unless main_body_part?

    incoming_message&.update_columns(cached_main_body_text_unfolded: nil,
                                     cached_main_body_text_folded: nil)
  end

  private

  def store_masked!(data, expected:, changed: true)
    Disclosures::Blobs::Staging.open(nil) do |staging|
      if changed
        file_copy = staging.copy_file(self, data, metadata: file_blob.metadata)
      end
      checksum = ActiveStorage.checksum_implementation
      actual = checksum.base64digest(data) unless changed
      cached = data.b
      with_masking_lock(expected) do
        if file_copy
          attach_prepared_file!(file_copy)
        elsif file_blob.checksum != actual
          # Repair metadata left by a legacy upload which completed before
          # its blob row was saved. Storage already contains these bytes.
          file_blob.update!(checksum: actual, byte_size: data.bytesize)
        end
        @cached_body = cached
        yield if block_given?
      end
    end
  end

  def with_masking_lock(expected)
    with_publication_lock(reload_disclosure_document) do
      next false if erased? || is_public? || file_revision != expected

      yield
      true
    end
  end

  def upload_stored(data, blob = file_blob)
    blob.upload(StringIO.new(data.to_s), identify: false)
    blob.save
  end
end
