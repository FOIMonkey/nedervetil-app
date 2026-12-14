module Disclosures
  # Read-only projection of listed documents for search, maintained by triggers.
  class SearchEntry < ApplicationRecord
    self.table_name = 'disclosure_search_entries'
    self.primary_key = 'document_id'

    belongs_to :document

    # Compares listed IDs and metadata against Document.listed (skips full_tsv).
    def self.drifted_ids
      listed = Document.listed.select('disclosure_documents.id').to_sql
      connection.select_values(<<~SQL.squish).map(&:to_i).sort
        (#{listed} EXCEPT SELECT document_id FROM disclosure_search_entries)
        UNION
        (SELECT document_id FROM disclosure_search_entries EXCEPT #{listed})
        UNION
        SELECT entries.document_id
        FROM disclosure_search_entries entries
        JOIN disclosure_documents documents ON documents.id = entries.document_id
        WHERE (entries.public_body_id, entries.kind, entries.format,
               entries.date_sort, entries.released_sort, entries.published_at,
               entries.head_tsv)
              IS DISTINCT FROM
              (documents.public_body_id, documents.kind, documents.format,
               #{Search::DATE_SQL.gsub('disclosure_documents', 'documents')},
               #{Search::RELEASED_SQL.gsub('disclosure_documents', 'documents')},
               documents.published_at, documents.search_vector)
      SQL
    end

    def self.refresh(ids, text: false)
      ids = Array(ids).map(&:to_i)
      return if ids.empty?

      sql = 'SELECT disclosure_search_refresh(ARRAY[?]::bigint[], ?)'
      connection.execute(sanitize_sql_array([sql, ids, text]))
    end

    def self.repair!
      drifted_ids.tap { |ids| refresh(ids, text: true) }
    end
  end
end
