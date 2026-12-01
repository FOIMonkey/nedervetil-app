class DropDisclosurePageWords < ActiveRecord::Migration[8.1]
  def change
    drop_table :disclosure_page_words do |t|
      t.references :page,
                   null: false,
                   foreign_key: { to_table: :disclosure_pages,
                                  on_delete: :cascade },
                   index: { unique: true }
      t.jsonb :words, null: false
      t.boolean :pictures, null: false, default: false
      t.datetime :created_at, null: false
    end
  end
end
