# /documents lists published documents newest first, by release date or by
# document date (Disclosures::Search#ordered). These match those orders, so a
# page reads its twenty rows instead of sorting every published document.
class IndexDisclosureDocumentListing < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :disclosure_documents,
              '(COALESCE(released_on, document_date)) DESC NULLS LAST, ' \
              'published_at DESC, id DESC',
              where: "state = 'published'",
              name: 'index_disclosure_documents_listed_by_released',
              algorithm: :concurrently
    add_index :disclosure_documents,
              '(COALESCE(document_date, released_on)) DESC NULLS LAST, ' \
              'published_at DESC, id DESC',
              where: "state = 'published'",
              name: 'index_disclosure_documents_listed_by_date',
              algorithm: :concurrently
  end
end
