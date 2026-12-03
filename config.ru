# This file is used by Rack-based servers to start the application.

require_relative "config/environment"

# Puma 5 has no `on_booted` callback in single mode. Start the listener after
# Rails has initialized; clustered workers start their own listener in Puma's
# supported `on_worker_boot` callback instead.
if Integer(ENV.fetch("WEB_CONCURRENCY", "0")).zero?
  DgiiSendJobsNotificationListener.start!
end

run Rails.application
