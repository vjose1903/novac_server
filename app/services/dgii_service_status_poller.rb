class DgiiServiceStatusPoller
  STREAM = "dgii_service_status".freeze
  POLL_INTERVAL_SECONDS = ENV.fetch("DGII_SERVICE_STATUS_POLL_INTERVAL", "60").to_i.clamp(15, 3600)
  INITIAL_POLL_DELAY_SECONDS = 1

  @mutex = Mutex.new
  @subscriber_count = 0
  @thread = nil
  @last_snapshot = nil

  class << self
    def add_subscriber
      @mutex.synchronize do
        @subscriber_count += 1
        start_locked unless @thread&.alive?
      end
    end

    def remove_subscriber
      @mutex.synchronize { @subscriber_count = [@subscriber_count - 1, 0].max }
    end

    def last_snapshot
      @mutex.synchronize { @last_snapshot&.deep_dup }
    end

    private

    def start_locked
      @thread = Thread.new do
        begin
          # Let Action Cable finish registering the new stream before the first broadcast.
          sleep INITIAL_POLL_DELAY_SECONDS
          loop do
            break unless subscribers_connected?

            Rails.application.executor.wrap { broadcast_latest_status }
            POLL_INTERVAL_SECONDS.times do
              break unless subscribers_connected?
              sleep 1
            end
          end
        ensure
          @mutex.synchronize do
            @thread = nil if @thread == Thread.current
            start_locked if @subscriber_count.positive?
          end
        end
      end
      @thread.name = "dgii-service-status-poller" if @thread.respond_to?(:name=)
    end

    def subscribers_connected?
      @mutex.synchronize { @subscriber_count.positive? }
    end

    def broadcast_latest_status
      payload = fetch_status
      @mutex.synchronize { @last_snapshot = payload }
      ActionCable.server.broadcast(STREAM, payload)
    rescue StandardError => error
      Rails.logger.warn("DGII status socket broadcast failed: #{error.class}: #{error.message}")
    end

    def fetch_status
      response = DgiiServiceStatusService.new.obtener_estatus
      services = if response.is_a?(Array)
        response
      elsif response.is_a?(Hash)
        response["data"] || response["Data"] || []
      else
        []
      end

      state = if services.empty?
        "unknown"
      elsif services.all? { |service| service_status(service).to_s.casecmp?("disponible") }
        "available"
      else
        "degraded"
      end

      {
        status: state,
        services: services,
        checked_at: Time.current.iso8601
      }
    rescue StandardError => error
      Rails.logger.warn("DGII status poll failed: #{error.class}: #{error.message}")
      {
        status: "unknown",
        services: [],
        checked_at: Time.current.iso8601,
        error_message: "No fue posible consultar el estado de los servicios DGII."
      }
    end

    def service_status(service)
      return "" unless service.is_a?(Hash)

      service["estatus"] || service["status"] || service["Estatus"] || ""
    end
  end
end
