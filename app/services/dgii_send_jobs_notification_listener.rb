require "pg"
require "json"

class DgiiSendJobsNotificationListener
  CHANNEL = "dgii_send_jobs_changes".freeze
  STREAM = "dgii_send_jobs:changes".freeze

  class << self
    def start!
      mutex.synchronize do
        return if @thread&.alive?

        @running = true
        @thread = Thread.new { listen }
        @thread.name = "dgii-send-jobs-notifications" if @thread.respond_to?(:name=)
        @thread.report_on_exception = false
      end
    end

    private

    def mutex
      @mutex ||= Mutex.new
    end

    def listen
      retry_delay = 1
      connected_once = false
      while @running
        connection = nil
        begin
          connection = PG.connect(connection_parameters)
          connection.exec("LISTEN #{CHANNEL}")
          retry_delay = 1
          if connected_once
            broadcast(type: "ready", operations_changed: true)
          else
            connected_once = true
          end

          while @running
            connection.wait_for_notify(30) do |_channel, _pid, payload|
              broadcast(JSON.parse(payload))
            rescue JSON::ParserError => error
              Rails.logger.warn({ event: "dgii_send_jobs_notification_invalid", code: error.class.name }.to_json)
            end
          end
        rescue StandardError => error
          Rails.logger.warn({ event: "dgii_send_jobs_notification_listener_failed", code: error.class.name }.to_json)
          sleep(retry_delay) if @running
          retry_delay = [retry_delay * 2, 30].min
        ensure
          connection&.close rescue nil
        end
      end
    end

    def broadcast(message)
      Rails.application.executor.wrap do
        ActionCable.server.broadcast(STREAM, message)
      end
    end

    def connection_parameters
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      {
        host: config[:host],
        port: config[:port],
        dbname: config[:database] || config[:dbname],
        user: config[:username] || config[:user],
        password: config[:password],
        sslmode: config[:sslmode],
        sslrootcert: config[:sslrootcert],
        connect_timeout: config[:connect_timeout] || 5
      }.compact
    end
  end
end
