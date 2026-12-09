class ExtendReleaseReportsAndIndexes < ActiveRecord::Migration[8.1]
  def change
    add_reference :external_release_reports, :disclosure_document,
                  foreign_key: { on_delete: :nullify }

    add_index :external_releases, %i[released_on id],
              order: { released_on: :desc, id: :desc },
              where: 'hidden_at IS NULL',
              name: 'index_external_releases_on_visible_newest'
    add_index :external_releases, :url_key
  end
end
