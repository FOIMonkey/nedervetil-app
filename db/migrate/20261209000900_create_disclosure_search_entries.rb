# Creates disclosure_search_entries and triggers to sync it with Document.listed.
class CreateDisclosureSearchEntries < ActiveRecord::Migration[8.1]
  # Mirror of Disclosures::Document.listed (enforced by search_entry_spec.rb).
  LISTED_VIEW = <<~SQL.squish.freeze
    CREATE VIEW disclosure_listed_documents AS
    SELECT disclosure_documents.id
    FROM disclosure_documents
    INNER JOIN foi_attachments listed_attachments
      ON listed_attachments.id = disclosure_documents.foi_attachment_id
    LEFT OUTER JOIN incoming_messages listed_messages
      ON listed_messages.id = listed_attachments.incoming_message_id
    LEFT OUTER JOIN info_requests listed_requests
      ON listed_requests.id = listed_messages.info_request_id
    WHERE disclosure_documents.state = 'published'
      AND disclosure_documents.erased_at IS NULL
      AND listed_attachments.prominence = 'public'
      AND listed_attachments.erased_at IS NULL
      AND listed_attachments.masking_failed_at IS NULL
      AND EXISTS (SELECT 1 FROM active_storage_attachments listed_files
                  WHERE listed_files.record_type = 'FoiAttachment'
                    AND listed_files.record_id = listed_attachments.id
                    AND listed_files.name = 'file')
      AND ((disclosure_documents.request_deleted_at IS NOT NULL
            AND disclosure_documents.owner_id IS NOT NULL
            AND listed_attachments.incoming_message_id IS NULL)
           OR (disclosure_documents.request_deleted_at IS NULL
               AND listed_messages.id IS NOT NULL
               AND listed_requests.id IS NOT NULL
               AND (listed_requests.prominence IN ('requester_only')
                    AND listed_messages.prominence IN ('normal'))))
  SQL

  def up
    create_table :disclosure_search_entries, id: false do |t|
      t.bigint :document_id, null: false
      t.bigint :public_body_id
      t.string :kind, null: false
      t.string :format
      t.date :date_sort
      t.date :released_sort
      t.datetime :published_at
      t.tsvector :head_tsv
      t.tsvector :full_tsv
    end
    # The document's own id, so no sequence or default of its own.
    execute 'ALTER TABLE disclosure_search_entries ADD PRIMARY KEY (document_id)'
    add_foreign_key :disclosure_search_entries, :disclosure_documents,
                    column: :document_id, on_delete: :cascade
    execute 'ALTER TABLE disclosure_search_entries ' \
            'ALTER COLUMN full_tsv SET COMPRESSION lz4'
    execute 'CREATE INDEX index_disclosure_search_entries_on_full_tsv ' \
            'ON disclosure_search_entries USING gin (full_tsv) ' \
            'WITH (fastupdate = off)'
    add_index :disclosure_search_entries,
              %i[released_sort published_at document_id],
              order: { released_sort: 'DESC NULLS LAST', published_at: :desc,
                       document_id: :desc },
              name: 'index_disclosure_search_entries_by_released'
    add_index :disclosure_search_entries,
              %i[date_sort published_at document_id],
              order: { date_sort: 'DESC NULLS LAST', published_at: :desc,
                       document_id: :desc },
              name: 'index_disclosure_search_entries_by_date'
    add_index :disclosure_search_entries, :public_body_id
    add_index :disclosure_topic_matches, %i[document_id topic]

    execute LISTED_VIEW

    # Keep positions for the first 100k chars and lexemes up to 1M chars; fall
    # back to 100k if a document hits PostgreSQL's 1 MB tsvector limit.
    execute <<~SQL
      CREATE FUNCTION disclosure_search_text(target bigint) RETURNS tsvector
      LANGUAGE plpgsql STABLE AS $$
      DECLARE
        body text := '';
        page record;
      BEGIN
        FOR page IN
          SELECT text FROM disclosure_pages
          WHERE document_id = target ORDER BY number
        LOOP
          body := body || left(coalesce(page.text, ''), 1000000 - length(body)) || ' ';
          EXIT WHEN length(body) >= 1000000;
        END LOOP;
        BEGIN
          RETURN setweight(to_tsvector('english', left(body, 100000)), 'C') ||
                 setweight(strip(to_tsvector('english', substr(body, 100001))), 'D');
        EXCEPTION WHEN program_limit_exceeded THEN
          RETURN setweight(to_tsvector('english', left(body, 100000)), 'C');
        END;
      END
      $$;
    SQL

    execute <<~SQL
      CREATE FUNCTION disclosure_search_refresh(ids bigint[],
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
    SQL

    create_triggers
    execute 'SELECT disclosure_search_refresh(' \
            'ARRAY(SELECT id FROM disclosure_listed_documents), true)'
  end

  def down
    drop_table :disclosure_search_entries
    execute 'DROP TRIGGER disclosure_search_document ON disclosure_documents'
    execute 'DROP TRIGGER disclosure_search_attachment ON foi_attachments'
    execute 'DROP TRIGGER disclosure_search_message ON incoming_messages'
    execute 'DROP TRIGGER disclosure_search_request ON info_requests'
    %w[file_added file_removed file_moved].each do |name|
      execute "DROP TRIGGER disclosure_search_#{name} " \
              'ON active_storage_attachments'
    end
    %w[added changed removed].each do |name|
      execute "DROP TRIGGER disclosure_search_pages_#{name} ON disclosure_pages"
    end
    %w[document attachment message request file pages].each do |name|
      execute "DROP FUNCTION disclosure_search_#{name}_changed()"
    end
    execute 'DROP FUNCTION disclosure_search_refresh(bigint[], boolean)'
    execute 'DROP FUNCTION disclosure_search_text(bigint)'
    execute 'DROP VIEW disclosure_listed_documents'
    remove_index :disclosure_topic_matches, %i[document_id topic]
  end

  private

  # Only trigger on columns read by disclosure_listed_documents (and deletes)
  # to avoid unnecessary work on inserts.
  def create_triggers
    execute <<~SQL
      CREATE FUNCTION disclosure_search_document_changed() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        PERFORM disclosure_search_refresh(
          ARRAY[NEW.id],
          TG_OP = 'UPDATE' AND (OLD.title, OLD.description)
                               IS DISTINCT FROM (NEW.title, NEW.description));
        RETURN NULL;
      END
      $$;
      CREATE TRIGGER disclosure_search_document
      AFTER INSERT OR UPDATE OF state, erased_at, request_deleted_at, owner_id,
        foi_attachment_id, public_body_id, kind, format, document_date,
        released_on, published_at, title, description
      ON disclosure_documents
      FOR EACH ROW EXECUTE FUNCTION disclosure_search_document_changed();

      CREATE FUNCTION disclosure_search_attachment_changed() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        PERFORM disclosure_search_refresh(ARRAY(
          SELECT id FROM disclosure_documents WHERE foi_attachment_id = OLD.id));
        RETURN NULL;
      END
      $$;
      CREATE TRIGGER disclosure_search_attachment
      AFTER UPDATE OF prominence, erased_at, masking_failed_at,
        incoming_message_id OR DELETE
      ON foi_attachments
      FOR EACH ROW EXECUTE FUNCTION disclosure_search_attachment_changed();

      CREATE FUNCTION disclosure_search_message_changed() RETURNS trigger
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
      CREATE TRIGGER disclosure_search_message
      AFTER UPDATE OF prominence, info_request_id OR DELETE
      ON incoming_messages
      FOR EACH ROW EXECUTE FUNCTION disclosure_search_message_changed();

      CREATE FUNCTION disclosure_search_request_changed() RETURNS trigger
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
      CREATE TRIGGER disclosure_search_request
      AFTER UPDATE OF prominence OR DELETE
      ON info_requests
      FOR EACH ROW EXECUTE FUNCTION disclosure_search_request_changed();

      CREATE FUNCTION disclosure_search_file_changed() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        PERFORM disclosure_search_refresh(ARRAY(
          SELECT id FROM disclosure_documents
          WHERE foi_attachment_id IN (
            CASE WHEN TG_OP <> 'INSERT' AND OLD.record_type = 'FoiAttachment'
                      AND OLD.name = 'file' THEN OLD.record_id END,
            CASE WHEN TG_OP <> 'DELETE' AND NEW.record_type = 'FoiAttachment'
                      AND NEW.name = 'file' THEN NEW.record_id END)));
        RETURN NULL;
      END
      $$;
      CREATE TRIGGER disclosure_search_file_added
      AFTER INSERT ON active_storage_attachments FOR EACH ROW
      WHEN (NEW.record_type = 'FoiAttachment' AND NEW.name = 'file')
      EXECUTE FUNCTION disclosure_search_file_changed();
      CREATE TRIGGER disclosure_search_file_removed
      AFTER DELETE ON active_storage_attachments FOR EACH ROW
      WHEN (OLD.record_type = 'FoiAttachment' AND OLD.name = 'file')
      EXECUTE FUNCTION disclosure_search_file_changed();
      CREATE TRIGGER disclosure_search_file_moved
      AFTER UPDATE OF record_type, record_id, name
      ON active_storage_attachments
      FOR EACH ROW EXECUTE FUNCTION disclosure_search_file_changed();
    SQL

    # Statement-level triggers so bulk page writes rebuild each document once.
    execute <<~SQL
      CREATE FUNCTION disclosure_search_pages_changed() RETURNS trigger
      LANGUAGE plpgsql AS $$
      DECLARE
        ids bigint[];
      BEGIN
        IF TG_OP = 'INSERT' THEN
          ids := ARRAY(SELECT DISTINCT document_id FROM new_pages);
        ELSIF TG_OP = 'DELETE' THEN
          ids := ARRAY(SELECT DISTINCT document_id FROM old_pages);
        ELSE
          ids := ARRAY(
            SELECT new_pages.document_id FROM new_pages
            JOIN old_pages ON old_pages.id = new_pages.id
            WHERE new_pages.text IS DISTINCT FROM old_pages.text
               OR new_pages.number IS DISTINCT FROM old_pages.number
               OR new_pages.document_id IS DISTINCT FROM old_pages.document_id
            UNION
            SELECT old_pages.document_id FROM old_pages
            JOIN new_pages ON new_pages.id = old_pages.id
            WHERE new_pages.document_id IS DISTINCT FROM old_pages.document_id);
        END IF;
        PERFORM disclosure_search_refresh(ids, true);
        RETURN NULL;
      END
      $$;
      CREATE TRIGGER disclosure_search_pages_added
      AFTER INSERT ON disclosure_pages REFERENCING NEW TABLE AS new_pages
      FOR EACH STATEMENT EXECUTE FUNCTION disclosure_search_pages_changed();
      CREATE TRIGGER disclosure_search_pages_changed
      AFTER UPDATE ON disclosure_pages
      REFERENCING NEW TABLE AS new_pages OLD TABLE AS old_pages
      FOR EACH STATEMENT EXECUTE FUNCTION disclosure_search_pages_changed();
      CREATE TRIGGER disclosure_search_pages_removed
      AFTER DELETE ON disclosure_pages REFERENCING OLD TABLE AS old_pages
      FOR EACH STATEMENT EXECUTE FUNCTION disclosure_search_pages_changed();
    SQL
  end
end
