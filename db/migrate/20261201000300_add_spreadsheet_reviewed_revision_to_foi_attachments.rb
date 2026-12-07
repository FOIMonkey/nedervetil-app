class AddSpreadsheetReviewedRevisionToFoiAttachments < ActiveRecord::Migration[8.1]
  def change
    add_column :foi_attachments, :spreadsheet_reviewed_revision, :string
  end
end
