RSpec.shared_context 'with concurrent database connections' do
  # Worker connections need committed rows. Their writes and changes to
  # PostgreSQL's lock tables cannot invalidate the observing thread's cache.
  self.use_transactional_tests = false

  around do |example|
    ActiveRecord::Base.uncached { example.run }
  end

  def waiting_on_a_lock?
    ActiveRecord::Base.connection.select_value(<<~SQL).positive?
      SELECT count(*) FROM pg_stat_activity
      WHERE datname = current_database() AND wait_event_type = 'Lock'
    SQL
  end
end
