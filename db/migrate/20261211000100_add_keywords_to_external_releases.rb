class AddKeywordsToExternalReleases < ActiveRecord::Migration[8.1]
  def up
    change_table :external_releases, bulk: true do |t|
      t.text :keywords
      t.remove :search_vector
    end
    add_column :external_releases, :search_vector, :virtual,
               type: :tsvector, stored: true,
               as: "setweight(to_tsvector('english', coalesce(title, '')), 'A') || " \
                   "setweight(to_tsvector('english', coalesce(keywords, '')), 'B')"
    # fastupdate = off matches disclosure_search_entries so bulk CSV re-imports
    # do not build a large GIN pending list that slows subsequent searches.
    execute 'CREATE INDEX index_external_releases_on_search_vector ' \
            'ON external_releases USING gin (search_vector) ' \
            'WITH (fastupdate = off)'
  end

  def down
    change_table :external_releases, bulk: true do |t|
      t.remove :search_vector
      t.remove :keywords
    end
    add_column :external_releases, :search_vector, :virtual,
               type: :tsvector, stored: true,
               as: "to_tsvector('english', coalesce(title, ''))"
    add_index :external_releases, :search_vector, using: :gin
  end
end
