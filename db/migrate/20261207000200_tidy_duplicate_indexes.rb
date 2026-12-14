# Drops indexes that another index on the same table already answers, and
# makes the unique tag index tell tagged models apart.
#
# The unique index on tags left out model_type, so two kinds of record with
# the same id could not both hold the same name:value tag. Tags without a
# value were never held to it, as their value is NULL, and still are not.
class TidyDuplicateIndexes < ActiveRecord::Migration[8.1]
  def change
    # The same expression as the unique users_email_index.
    remove_index :users, 'lower((email)::text)',
                 name: 'users_lower_email_index'

    add_index :has_tag_string_tags, %i[model_type model_id name value],
              unique: true,
              name: 'index_has_tag_string_tags_on_model_and_name_and_value'
    remove_index :has_tag_string_tags, %i[model_id name value],
                 unique: true,
                 name: 'index_has_tag_string_tags_on_model_id_and_name_and_value'
    # The new index's columns, without the uniqueness.
    remove_index :has_tag_string_tags, %i[model_type model_id name value],
                 name: 'by_model_and_model_id_and_name_and_value'

    # Each of these is the leading columns of a wider index on its table.
    remove_index :has_tag_string_tags, %i[model_type model_id],
                 name: 'index_has_tag_string_tags_on_model_type_and_model_id'
    remove_index :category_relationships, :parent_id,
                 name: 'index_category_relationships_on_parent_id'
    remove_index :censor_rule_redactions, :censor_rule_id,
                 name: 'index_censor_rule_redactions_on_censor_rule_id'
    remove_index :disclosure_pages, :document_id,
                 name: 'index_disclosure_pages_on_document_id'
    remove_index :friendly_id_slugs, %i[slug sluggable_type],
                 name: 'index_friendly_id_slugs_on_slug_and_sluggable_type'
    remove_index :info_request_batches, :user_id,
                 name: 'index_info_request_batches_on_user_id'
    remove_index :roles, :name, name: 'index_roles_on_name'
  end
end
