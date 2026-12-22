module Disclosures
  class Renderer
    # Rendered content, ready for a database-only swap into public storage.
    class Prepared < Data.define(:attributes, :pages, :thumbnail)
      Page = Data.define(:attributes, :image, :preview_strip)

      def apply!(document, **changes)
        document.clear_rendered_pages!
        insert_pages(document)
        document.thumbnail.attach(thumbnail) if thumbnail
        document.update!(attributes.merge(changes))
      end

      private

      def insert_pages(document)
        return if pages.empty?

        # Pages within a single document come from one renderer and have
        # the same attribute keys. Use numbering to join returned IDs.
        rows = pages.map do |page|
          page.attributes.merge(document_id: document.id)
        end
        ids = Disclosures::Page.insert_all!(rows, returning: %w[number id]).
          rows.to_h
        now = Time.current
        images = pages.flat_map do |page|
          files = { 'image' => page.image,
                    'preview_strip' => page.preview_strip }
          files.compact.map do |name, blob|
            { record_type: 'Disclosures::Page',
              record_id: ids.fetch(page.attributes.fetch(:number)),
              name: name, blob_id: blob.id, created_at: now }
          end
        end
        ActiveStorage::Attachment.insert_all!(images) if images.any?
      end
    end
  end
end
