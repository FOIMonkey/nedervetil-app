class RecordExternalReleaseDateSource < ActiveRecord::Migration[8.1]
  def change
    # A missing source on older data means the provenance is unknown.
    add_column :external_releases, :date_source, :string
  end
end
