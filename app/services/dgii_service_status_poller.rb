class DgiiServiceStatusPoller
  STREAM = "dgii_service_status".freeze
  POLL_INTERVAL_SECONDS = ENV.fetch("DGII_SERVICE_STATUS_POLL_INTERVAL", "60").to_i.clamp(15, 3600)
  INITIAL_POLL_DELAY_SECONDS = 1

  @mutex = Mutex.new
  @refresh_mutex = Mutex.new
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

    # Invoice creation can refresh the persisted snapshot even without socket subscribers.
    def refresh_snapshot
      cached = DgiiWorkerControl.fresh_dgii_service_status_snapshot(max_age: POLL_INTERVAL_SECONDS.seconds)
      return cached if cached
      return DgiiWorkerControl.fresh_dgii_service_status_snapshot unless @refresh_mutex.try_lock

      begin
        payload = fetch_status
        DgiiWorkerControl.store_dgii_service_status_snapshot!(payload)
        payload
      ensure
        @refresh_mutex.unlock
      end
    rescue StandardError => error
      Rails.logger.warn("DGII status snapshot cache failed: #{error.class}")
      nil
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
      payload = refresh_snapshot
      return unless payload

      @mutex.synchronize { @last_snapshot = payload }
      ActionCable.server.broadcast(STREAM, payload)
    rescue StandardError => error
      Rails.logger.warn("DGII status socket broadcast failed: #{error.class}: #{error.message}")
    end

    def fetch_status
      response = DgiiServiceStatusService.new.obtener_estatus
      services = DgiiServiceStatus.normalize_services(response)
      state = if services.empty?
        "unknown"
      elsif services.all? { |service| service[:estatus].casecmp?("disponible") }
        "available"
      else
        "degraded"
      end

      {
        status: state,
        services: services,
        checked_at: Time.current.utc.iso8601(3)
      }
    rescue StandardError => error
      Rails.logger.warn("DGII status poll failed: #{error.class}: #{error.message}")
      {
        status: "unknown",
        services: [],
        checked_at: Time.current.utc.iso8601(3),
        error_message: "No fue posible consultar el estado de los servicios DGII."
      }
    end
  end
end
