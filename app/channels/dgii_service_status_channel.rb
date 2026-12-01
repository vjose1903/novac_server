class DgiiServiceStatusChannel < ApplicationCable::Channel
  def subscribed
    stream_from DgiiServiceStatusPoller::STREAM
    DgiiServiceStatusPoller.add_subscriber
    transmit(DgiiServiceStatusPoller.last_snapshot || {
      status: "unknown",
      services: [],
      checked_at: Time.current.iso8601,
      error_message: "Conectado al monitor. Consultando el estado inicial de DGII."
    })
  end

  def unsubscribed
    DgiiServiceStatusPoller.remove_subscriber
  end
end
