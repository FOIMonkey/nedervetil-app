# Globalize keeps one translation per authority and locale; the unique index
# states that, and serves the lookups by public_body_id that the
# single-column index served. A concurrent build that fails (a duplicate
# pair) leaves an invalid index behind, so a retry drops it first.
class UniquePublicBodyTranslationLocales < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    remove_index :public_body_translations, %i[public_body_id locale],
                 if_exists: true, algorithm: :concurrently
    add_index :public_body_translations, %i[public_body_id locale],
              unique: true, algorithm: :concurrently
    remove_index :public_body_translations, :public_body_id,
                 algorithm: :concurrently
  end

  def down
    add_index :public_body_translations, :public_body_id,
              algorithm: :concurrently
    remove_index :public_body_translations, %i[public_body_id locale],
                 algorithm: :concurrently
  end
end
