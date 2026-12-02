class DgiiSendJobsChannel < ApplicationCable::Channel
  STREAM = "dgii_send_jobs:changes".freeze

  def subscribed
    unless connection.socket_purpose == "dgii_send_jobs_socket" && authorized_to_read?
      reject
      return
    end

    stream_from STREAM
    transmit({ type: "ready", operations_changed: true })
  end

  private

  def authorized_to_read?
    %w[factura_venta nota_credito nota_debito secuencia_comprobante].any? do |permission|
      connection.current_user.verificateHasPermiso(permission).status_valid
    end
  end
end
