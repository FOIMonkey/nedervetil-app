# Empty retired tables and legacy credential columns before dropping them in a
# later release, so non-cascading FKs don't block User/InfoRequest deletes once
# dependent: :destroy is removed.
class ClearRetiredTablesAndColumns < ActiveRecord::Migration[8.1]
  def up
    execute 'DELETE FROM post_redirects'
    execute 'DELETE FROM user_info_request_sent_alerts'

    execute <<~SQL.squish
      UPDATE users
      SET hashed_password = '', salt = NULL, login_token = NULL,
          otp_enabled = FALSE, otp_secret_key = NULL, otp_counter = NULL,
          otp_last_used_at = NULL, otp_backup_codes = NULL
      WHERE hashed_password <> '' OR salt IS NOT NULL
         OR login_token IS NOT NULL OR otp_enabled
         OR otp_secret_key IS NOT NULL OR otp_counter IS NOT NULL
         OR otp_last_used_at IS NOT NULL OR otp_backup_codes IS NOT NULL
    SQL

    execute <<~SQL.squish
      UPDATE incoming_attention_predictions
      SET input_fingerprint = NULL, state_sha256 = NULL,
          source_revision_sha256 = NULL, source_signature = NULL,
          config_fingerprint = NULL
      WHERE input_fingerprint IS NOT NULL OR state_sha256 IS NOT NULL
         OR source_revision_sha256 IS NOT NULL OR source_signature IS NOT NULL
         OR config_fingerprint IS NOT NULL
    SQL
  end

  def down
    # Intentionally a no-op: data cannot be restored, and the previous release
    # runs without it.
  end
end
