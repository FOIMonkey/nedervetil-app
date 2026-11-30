class CreateDisclosureDocumentWork < ActiveRecord::Migration[8.1]
  def change
    create_table :disclosure_document_work do |t|
      t.references :document, null: false,
                              foreign_key: { to_table: :disclosure_documents,
                                             on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :status, null: false, default: 'queued'
      t.string :dedupe_key, index: { unique: true }
      t.string :attempt_token
      t.jsonb :sources, null: false
      t.text :payload
      t.text :outcome
      t.timestamps
    end
  end
end
