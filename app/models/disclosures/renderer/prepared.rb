module Disclosures
  class Renderer
    # Rendered content, ready for a database-only swap into public storage.
    class Prepared < Data.define(:attributes, :pages, :thumbnail)
      Page = Data.define(:attributes, :image, :word_map)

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
        rows = pages.map { |page|
  page.attributes.merge(document_id: document.id)
}
        ids = Disclosures::Page.insert_all!(rows, returning: %w[number id]).
          rows.to_h
        now = Time.current
        images = []
        words = []
        pages.each do |page|
          id = ids.fetch(page.attributes.fetch(:number))
          if page.image
            images << { record_type: 'Disclosures::Page', record_id: id,
                        name: 'image', blob_id: page.image.id, created_at: now }
          end
          words << page.word_map.merge(page_id: id,
                                       created_at: now) if page.word_map
        end
        ActiveStorage::Attachment.insert_all!(images) if images.any?
        PageWords.insert_all!(words) if words.any?
      end
    end
  end
end
