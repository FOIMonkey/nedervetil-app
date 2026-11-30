# /body/:url_name, the ?body= filter on /documents and every PublicBody.visible
# look an authority up by its translated URL name; an old link falls back to
# the versions.
class IndexPublicBodyUrlNames < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :public_body_translations, :url_name, algorithm: :concurrently
    add_index :public_body_versions, :url_name, algorithm: :concurrently
  end
end
