# Recorded before mailer delivery so interrupted sends are not retried
# automatically.
class AddSendStartedAtToOutgoingMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :outgoing_messages, :send_started_at, :datetime
  end
end
