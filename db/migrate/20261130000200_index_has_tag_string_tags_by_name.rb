# Authority group and sector counts select an authority's tags by name, then
# its id (AuthorityGroups::Group.member_counts, Disclosures::Search's group
# filter and counts), which this index answers without reading the table.
class IndexHasTagStringTagsByName < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :has_tag_string_tags, %i[model_type name model_id],
              algorithm: :concurrently
  end
end
