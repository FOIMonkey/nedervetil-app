# Spreads daily summary emails over the day so that server load is more even.
module User::SpreadableAlerts
  extend ActiveSupport::Concern

  included do
    after_initialize :set_alert_times
  end

  class_methods do
    def random_time_in_last_day
      Time.zone.now - rand(24.hours).seconds
    end
  end

  private

  def set_alert_times
    return unless new_record?

    # Make daily summary emails go out at a random time for each new user,
    # if it's not already set
    self.daily_summary_hour ||= self.class.random_time_in_last_day.hour
    self.daily_summary_minute ||= self.class.random_time_in_last_day.min
  end
end
