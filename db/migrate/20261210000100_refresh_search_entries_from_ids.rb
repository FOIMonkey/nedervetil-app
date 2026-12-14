# Makes the search entry refresh, and the message and request triggers that
# call it, look rows up one table at a time from the changed keys, so their
# plans stay key-driven when table statistics are stale (as inside a bulk
# load's transaction, where each row's refresh could otherwise scan every
# document).
class RefreshSearchEntriesFromIds < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE OR REPLACE FUNCTION disclosure_search_refresh(ids bigint[],
                                                           rebuild_text boolean DEFAULT false)
      RETURNS void LANGUAGE plpgsql
      -- Join in the view's written order, from disclosure_documents' key.
      SET join_collapse_limit = 1 AS $$
      DECLARE
        listed bigint[] := ARRAY(SELECT id FROM disclosure_listed_documents
                                 WHERE id = ANY (ids));
      BEGIN
        DELETE FROM disclosure_search_entries
        WHERE document_id = ANY (ids) AND document_id <> ALL (listed);

        INSERT INTO disclosure_search_entries
          (document_id, public_body_id, kind, format, date_sort, released_sort,
           published_at, head_tsv, full_tsv)
        SELECT documents.id, documents.public_body_id, documents.kind,
               documents.format,
               COALESCE(documents.document_date, documents.released_on),
               COALESCE(documents.released_on, documents.document_date),
               documents.published_at, documents.search_vector,
               documents.search_vector || disclosure_search_text(documents.id)
        FROM disclosure_documents documents
        WHERE documents.id = ANY (listed)
          AND (rebuild_text OR NOT EXISTS (
                SELECT 1 FROM disclosure_search_entries existing
                WHERE existing.document_id = documents.id))
        ON CONFLICT (document_id) DO UPDATE SET
          public_body_id = EXCLUDED.public_body_id, kind = EXCLUDED.kind,
          format = EXCLUDED.format, date_sort = EXCLUDED.date_sort,
          released_sort = EXCLUDED.released_sort,
          published_at = EXCLUDED.published_at, head_tsv = EXCLUDED.head_tsv,
          full_tsv = EXCLUDED.full_tsv;

        UPDATE disclosure_search_entries entries
        SET public_body_id = documents.public_body_id, kind = documents.kind,
            format = documents.format,
            date_sort = COALESCE(documents.document_date, documents.released_on),
            released_sort = COALESCE(documents.released_on, documents.document_date),
            published_at = documents.published_at
        FROM disclosure_documents documents
        WHERE entries.document_id = documents.id
          AND documents.id = ANY (ids)
          AND (entries.public_body_id, entries.kind, entries.format,
               entries.date_sort, entries.released_sort, entries.published_at)
              IS DISTINCT FROM
              (documents.public_body_id, documents.kind, documents.format,
               COALESCE(documents.document_date, documents.released_on),
               COALESCE(documents.released_on, documents.document_date),
               documents.published_at);
      END
      $$;

      CREATE OR REPLACE FUNCTION disclosure_search_message_changed()
      RETURNS trigger LANGUAGE plpgsql AS $$
      DECLARE
        attachments bigint[] := ARRAY(SELECT id FROM foi_attachments
                                      WHERE incoming_message_id = OLD.id);
      BEGIN
        PERFORM disclosure_search_refresh(ARRAY(
          SELECT id FROM disclosure_documents
          WHERE foi_attachment_id = ANY (attachments)));
        RETURN NULL;
      END
      $$;

      CREATE OR REPLACE FUNCTION disclosure_search_request_changed()
      RETURNS trigger LANGUAGE plpgsql AS $$
      DECLARE
        messages bigint[] := ARRAY(SELECT id FROM incoming_messages
                                   WHERE info_request_id = OLD.id);
        attachments bigint[] := ARRAY(SELECT id FROM foi_attachments
                                      WHERE incoming_message_id = ANY (messages));
      BEGIN
        PERFORM disclosure_search_refresh(ARRAY(
          SELECT id FROM disclosure_documents
          WHERE foi_attachment_id = ANY (attachments)
             OR info_request_id = OLD.id));
        RETURN NULL;
      END
      $$;
    SQL
  end

  # The previous versions, which joined across tables in one query.
  def down
    execute <<~SQL
      CREATE OR REPLACE FUNCTION disclosure_search_refresh(ids bigint[],
                                                           rebuild_text boolean DEFAULT false)
      RETURNS void LANGUAGE sql AS $$
        DELETE FROM disclosure_search_entries entries
        WHERE entries.document_id = ANY (ids)
          AND NOT EXISTS (SELECT 1 FROM disclosure_listed_documents listed
                          WHERE listed.id = entries.document_id);

        INSERT INTO disclosure_search_entries
          (document_id, public_body_id, kind, format, date_sort, released_sort,
           published_at, head_tsv, full_tsv)
        SELECT documents.id, documents.public_body_id, documents.kind,
               documents.format,
               COALESCE(documents.document_date, documents.released_on),
               COALESCE(documents.released_on, documents.document_date),
               documents.published_at, documents.search_vector,
               documents.search_vector || disclosure_search_text(documents.id)
        FROM disclosure_documents documents
        JOIN disclosure_listed_documents listed ON listed.id = documents.id
        WHERE documents.id = ANY (ids)
          AND (rebuild_text OR NOT EXISTS (
                SELECT 1 FROM disclosure_search_entries existing
                WHERE existing.document_id = documents.id))
        ON CONFLICT (document_id) DO UPDATE SET
          public_body_id = EXCLUDED.public_body_id, kind = EXCLUDED.kind,
          format = EXCLUDED.format, date_sort = EXCLUDED.date_sort,
          released_sort = EXCLUDED.released_sort,
          published_at = EXCLUDED.published_at, head_tsv = EXCLUDED.head_tsv,
          full_tsv = EXCLUDED.full_tsv;

        UPDATE disclosure_search_entries entries
        SET public_body_id = documents.public_body_id, kind = documents.kind,
            format = documents.format,
            date_sort = COALESCE(documents.document_date, documents.released_on),
            released_sort = COALESCE(documents.released_on, documents.document_date),
            published_at = documents.published_at
        FROM disclosure_documents documents
        WHERE entries.document_id = documents.id
          AND documents.id = ANY (ids)
          AND (entries.public_body_id, entries.kind, entries.format,
               entries.date_sort, entries.released_sort, entries.published_at)
              IS DISTINCT FROM
              (documents.public_body_id, documents.kind, documents.format,
               COALESCE(documents.document_date, documents.released_on),
               COALESCE(documents.released_on, documents.document_date),
               documents.published_at);
      $$;

      CREATE OR REPLACE FUNCTION disclosure_search_message_changed() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        PERFORM disclosure_search_refresh(ARRAY(
          SELECT documents.id FROM disclosure_documents documents
          JOIN foi_attachments attachments
            ON attachments.id = documents.foi_attachment_id
          WHERE attachments.incoming_message_id = OLD.id));
        RETURN NULL;
      END
      $$;

      CREATE OR REPLACE FUNCTION disclosure_search_request_changed() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        PERFORM disclosure_search_refresh(ARRAY(
          SELECT documents.id FROM disclosure_documents documents
          JOIN foi_attachments attachments
            ON attachments.id = documents.foi_attachment_id
          JOIN incoming_messages messages
            ON messages.id = attachments.incoming_message_id
          WHERE messages.info_request_id = OLD.id
          UNION
          SELECT id FROM disclosure_documents WHERE info_request_id = OLD.id));
        RETURN NULL;
      END
      $$;
    SQL
  end
end
