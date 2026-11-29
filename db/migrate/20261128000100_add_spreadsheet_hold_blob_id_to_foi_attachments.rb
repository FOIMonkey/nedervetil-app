class AddSpreadsheetHoldBlobIdToFoiAttachments < ActiveRecord::Migration[8.1]
  def change
    add_column :foi_attachments, :spreadsheet_hold_blob_id, :bigint
  end
end
