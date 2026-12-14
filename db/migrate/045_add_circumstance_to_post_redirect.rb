class AddCircumstanceToPostRedirect < ActiveRecord::Migration[4.2] # 2.0
  def self.up
    add_column :post_redirects, :circumstance, :text, default: "normal"
    execute "UPDATE post_redirects SET circumstance = 'normal'"
    change_column :post_redirects, :circumstance, :text, default: "normal", null: false
  end

  def self.down
    remove_column :post_redirects, :circumstance
  end
end
