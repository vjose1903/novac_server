class DgiiServiceStatusChannel < ApplicationCable::Channel
  def subscribed
    unless connection.socket_purpose == "dgii_service_status_socket"
      reject
      return
    end

    stream_from DgiiServiceStatusPoller::STREAM
    DgiiServiceStatusPoller.add_subscriber
    @monitor_subscribed = true
    transmit(DgiiServiceStatusPoller.last_snapshot || {
      status: "unknown",
      services: [],
      checked_at: Time.current.iso8601,
      error_message: "Conectado al monitor. Consultando el estado inicial de DGII."
    })
  end

  def unsubscribed
    DgiiServiceStatusPoller.remove_subscriber if @monitor_subscribed
  end
end
