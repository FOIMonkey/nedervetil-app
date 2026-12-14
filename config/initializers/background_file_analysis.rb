# Incoming mail and its parts must be stored before their analyzers run.
# A refused scan can then be retried against the original bytes.
module BackgroundFileAnalysis
  def has_background_analyzed_file(service:)
    options = { service: service }
    # Rails 8.1 already queues analysis. On newer Active Storage, a fresh
    # upload can run the analyzer inline even with analyze: :later.
    if ActiveStorage::Attachment.respond_to?(:after_upload)
      options[:analyze] = :lazily
    end
    has_one_attached :file, **options
  end
end

ActiveSupport.on_load(:active_storage_attachment) do
  if respond_to?(:after_upload)
    after_upload do
      next unless name == 'file' && record.class.is_a?(BackgroundFileAnalysis)

      blob.analyze_later unless blob.analyzed?
    end
  end
end
