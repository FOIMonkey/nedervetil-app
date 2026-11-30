module Disclosures
  # Identifies the file and document state a worker actually prepared.
  module SourceRevision
    Snapshot = Data.define(:document, :attachment, :file, :metadata)
    ANALYSIS_KEYS = %w[identified analyzed width height duration angle
                       display_aspect_ratio video audio bit_rate sample_rate
                       tags excel].freeze

    module_function

    def of(attachment, document, refresh_blob: true)
      blob = refresh_blob ? attachment&.reload_file_blob : attachment&.file_blob
      Snapshot.new(document&.attributes&.except('updated_at'),
                   attachment&.attributes&.except('updated_at'),
                   ([blob.id, blob.checksum] if blob),
                   blob&.metadata&.except(*ANALYSIS_KEYS))
    end

    def key(document)
      state = of(document.foi_attachment, document, refresh_blob: false)
      Digest::SHA256.hexdigest(
        ActiveSupport::JSON.encode(state.to_h)
      )
    end
  end
end
