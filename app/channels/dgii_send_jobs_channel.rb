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
    user = connection.current_user
    return false unless user

    user.roles_permisos_acciones
      .joins(permiso_accion: [:permiso, :accion])
      .exists?(permisos: { descripcion: 'dgii_send_jobs' }, acciones: { descripcion: 'read_all' })
  end
end
