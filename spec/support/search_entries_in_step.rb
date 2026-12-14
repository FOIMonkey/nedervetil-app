# Verify disclosure_search_entries stays synced with Document.listed after
# every example that creates documents.
RSpec.configure do |config|
  config.after do
    # Some specs replace the pool's connection with a test double.
    connection = ActiveRecord::Base.connection_pool.with_connection(&:itself)
    adapter = ActiveRecord::ConnectionAdapters::AbstractAdapter
    next unless connection.is_a?(adapter)
    next unless Disclosures::Document.exists?

    expect(Disclosures::SearchEntry.drifted_ids).to be_empty,
      'search entries are out of step with Document.listed'
  end
end
