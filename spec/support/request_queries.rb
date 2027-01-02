module RequestQueries
  def measure_request_sql(listener, &block)
    # The test executor spans the whole example. Discard results from setup
    # and warm-up requests, but keep cache hits within the measured request.
    ActiveRecord::Base.clear_query_caches_for_current_thread
    ActiveSupport::Notifications.
      subscribed(listener, 'sql.active_record', &block)
  end
end

RSpec.configure do |config|
  config.include RequestQueries, type: :request
end
