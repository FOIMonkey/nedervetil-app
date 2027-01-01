require 'health_checks/health_checkable'

Dir[File.dirname(__FILE__) + '/health_checks/checks/*.rb'].each do |file|
  require file
end

# Registry of runtime health checks populated at boot and queried by the
# health checks controller (Health::ChecksController).
module HealthChecks
  extend self

  def all
    activity_checks + operational_checks
  end

  def activity_checks
    @activity_checks ||= []
  end

  def operational_checks
    @operational_checks ||= []
  end

  # Only explicitly identified activity indicators are advisory. A check
  # for a scheduled task can still use a time limit and affect health.
  def add(check, activity: false)
    if valid_check?(check)
      checks = activity ? activity_checks : operational_checks
      checks << check
      check
    else
      false
    end
  end

  def each(&block)
    all.each(&block)
  end

  def ok?
    operational_checks.any? && operational_checks.all?(&:ok?)
  end

  private

  def valid_check?(check)
    check.respond_to?(:ok?)
  end
end
