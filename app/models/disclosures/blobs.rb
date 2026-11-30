module Disclosures
  # Resolves local disk paths for Active Storage blobs when on the Disk service.
  module Blobs
    FileCopy = Data.define(:blob, :filename, :content_type, :hexdigest)

    # Owns uploads until they are referenced by the committed row swap.
    class Staging
      def self.open(document)
        staging = new(document)
        yield staging
      ensure
        staging&.discard_unused
      end

      def initialize(document)
        @document = document
        @blobs = []
      end

      def upload(bytes, filename:, content_type:, metadata: {})
        io = StringIO.new(bytes)
        blob = ActiveStorage::Blob.create_after_unfurling!(
          io: io, filename: filename, content_type: content_type,
          metadata: metadata, service_name: :attachments, identify: false
        )
        @blobs << blob
        blob.upload_without_unfurling(io)
        blob
      end

      def copy_file(attachment, bytes, filename: attachment.filename,
                    content_type: attachment.content_type, metadata: nil)
        metadata ||= (attachment.file_blob&.metadata || {}).
          except('identified', 'analyzed')
        blob = upload(bytes, filename: filename, content_type: content_type,
                             metadata: metadata)
        digest = Digest::MD5.hexdigest(bytes) if attachment.hexdigest.nil?
        FileCopy.new(blob, filename, content_type, digest)
      end

      def discard_unused
        return if @blobs.empty?

        transaction = ActiveStorage::Blob.current_transaction
        if transaction.open?
          transaction.after_commit { purge_unattached }
          transaction.after_rollback { purge_unattached }
        else
          purge_unattached
        end
      end

      private

      def purge_unattached
        ids = @blobs.map(&:id)
        retained = ActiveStorage::Attachment.where(blob_id: ids).
          pluck(:blob_id).to_set
        @blobs.reject { |blob| retained.include?(blob.id) }.each do |blob|
          current = ActiveStorage::Blob.find_by(id: blob.id)
          current ? current.purge : blob.service.delete(blob.key)
        rescue StandardError => e
          Rails.logger.warn('publication_upload_cleanup_failed ' \
                            "document_id=#{@document&.id} #{e.class}")
        end
      end
    end

    module_function

    def local_path(attachment_proxy)
      return unless attachment_proxy&.attached?

      blob = attachment_proxy.blob
      return unless blob.service.respond_to?(:path_for)

      path = blob.service.path_for(blob.key)
      path if File.file?(path)
    end
  end
end
