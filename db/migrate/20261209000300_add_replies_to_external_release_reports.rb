class AddRepliesToExternalReleaseReports < ActiveRecord::Migration[8.1]
  def change
    add_column :external_release_reports, :replies, :jsonb,
               null: false, default: []
  end
end
