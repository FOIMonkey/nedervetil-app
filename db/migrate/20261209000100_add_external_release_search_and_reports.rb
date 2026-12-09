class AddExternalReleaseSearchAndReports < ActiveRecord::Migration[8.1]
  def change
    add_column :external_releases, :search_vector, :virtual,
               type: :tsvector, stored: true,
               as: "to_tsvector('english', coalesce(title, ''))"
    add_index :external_releases, :search_vector, using: :gin
    add_column :external_releases, :hidden_reason, :text

    create_table :external_release_reports do |t|
      t.references :external_release, foreign_key: { on_delete: :nullify }
      t.string :reason, null: false
      t.text :details, null: false
      t.string :reporter_email
      t.text :reported_url
      t.string :reported_title
      t.string :status, null: false, default: 'open'
      t.references :resolved_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :resolved_at
      t.text :resolution_note
      t.timestamps
      t.index %i[status created_at]
    end
  end
end
