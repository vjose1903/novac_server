class Transferencia < ApplicationRecord
  belongs_to :divisa
  belongs_to :cuenta_bancaria_origen,        class_name: 'CuentaBancaria', optional: false
  belongs_to :cuenta_bancaria_destino,       class_name: 'CuentaBancaria', optional: true

  belongs_to :user_creador,                  class_name: 'User',           optional: false
  belongs_to :user_anulador,                 class_name: 'User',           optional: true
  belongs_to :last_user_update,              class_name: 'User',           optional: true
  has_many :liquidaciones_transferencias, dependent: :restrict_with_error

  validate :proteger_estructura_contable_liquidada
  before_destroy :proteger_eliminacion_liquidada


  # =========================================================================================================================================================

  def otras_validaciones(params)

    if ( !params.has_key?(:cuenta_bancaria_destino_id) || params[:cuenta_bancaria_destino_id].nil? ) && ( params[:nombre_banco_tercero].nil? || !params.has_key?(:nombre_banco_tercero) )
      self.errors.add(:base, 'Debe de seleccionar el banco de tercero, para esta transferencia.')
    end

    if ( !params.has_key?(:cuenta_bancaria_destino_id) || params[:cuenta_bancaria_destino_id].nil? ) && ( params[:cuenta_bancaria_tercero].nil? || !params.has_key?(:cuenta_bancaria_tercero) )
      self.errors.add(:base, 'Debe de especificar la cuenta del banco de tercero a la cual ira dirigida la transferencia.')
    end


    if !params[:cuenta_bancaria_destino_id].nil?
      cuenta_bancaria_destino   = CuentaBancaria.find_by_id(params[:cuenta_bancaria_destino_id])

      self.errors.add(:base, 'La cuenta bancaria de destino que seleccionó, no existe.')          if cuenta_bancaria_destino.nil?
      self.errors.add(:base, 'La cuenta bancaria de destino que seleccionó, está deshabilitada.') if !cuenta_bancaria_destino.nil? && !cuenta_bancaria_destino.estado
    end

  end

  # =========================================================================================================================================================

  def self.models_includes
    includes = [
      :user_creador,
      :last_user_update,
      :user_anulador,
      { divisa: Divisa.models_includes },
      { cuenta_bancaria_origen: CuentaBancaria.models_includes },
      { cuenta_bancaria_destino: CuentaBancaria.models_includes },
    ]
    return includes
  end

  # =========================================================================================================================================================

  def self.create_update_transferencia( params )
    res                        = Response.new
    Transferencia.transaction do

      cuenta_bancaria_origen   = CuentaBancaria.find_by_id(params[:cuenta_bancaria_origen_id])

      unless cuenta_bancaria_origen.nil? || !cuenta_bancaria_origen.estado

        transferencia               = Transferencia.where(:id => params[:id]).lock.first_or_create

        transferencia.cuenta_bancaria_origen_id   = params[:cuenta_bancaria_origen_id]
        transferencia.cuenta_bancaria_destino_id  = params[:cuenta_bancaria_destino_id]
        transferencia.divisa_id                   = params[:divisa_id]
        transferencia.user_creador_id             = get_current_user[:id] if (params[:id].nil?  || !params.has_key?(:id)) && transferencia.id.nil?
        transferencia.last_user_update_id         = get_current_user[:id] if (!params[:id].nil? || params.has_key?(:id)) && !transferencia.id.nil?
        transferencia.fecha_update                = DateTime.now if (!params[:id].nil? || params.has_key?(:id)) && !transferencia.id.nil? && !transferencia.last_user_update_id.nil?
        transferencia.monto                       = params[:monto]
        transferencia.comentario                  = params[:comentario]
        transferencia.nombre_banco_tercero        = params[:nombre_banco_tercero]
        transferencia.cuenta_bancaria_tercero     = params[:cuenta_bancaria_tercero]
        transferencia.numero_referencia           = params[:numero_referencia]
        transferencia.fecha_equivalente           = params[:fecha_equivalente]

        transferencia.valid?
        result_tasa                       = transferencia.calculate_and_set_tasa

        transferencia.otras_validaciones(params)

        if result_tasa.status_valid && transferencia.errors.empty? && transferencia.save!
          res.set_data( transferencia )

          action = params[:id] ? 'actualizado' : 'creado'
          res.add_msg("Depósito #{action} correctamente.")
        end

        if !transferencia.errors.empty? || !result_tasa.status_valid
          res.add_msgs(result_tasa.get_msgs.to_a)
          res.add_msgs(transferencia.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

        transaction_rollback if !transferencia.errors.empty? || !res.status_valid

      else

        res.add_msg('La cuenta bancaria de origen que seleccionó, no existe.')         if cuenta_bancaria_origen.nil?
        res.add_msg('La cuenta bancaria de origen que seleccionó, está deshabilitada.') if !cuenta_bancaria_origen.nil? && !cuenta_bancaria_origen.estado
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

    end

    return res
  end

  # =========================================================================================================================================================

  def self.filtrarTransferencias(params, pagination_params)
    res    = Response.new(pagination_params)
    arg    = params[:arg]

    search_term = "%#{Transferencia.sanitize_sql_like(arg.to_s.strip)}%"
    transferencias = Transferencia
                  .joins('inner join cuentas_bancarias on transferencias.cuenta_bancaria_origen_id = cuentas_bancarias.id')
                  .where("lower(transferencias.monto || ' ' || transferencias.comentario || ' ' || coalesce(transferencias.numero_referencia, '') || ' ' || cuentas_bancarias.numero_cuenta || ' ' || cuentas_bancarias.descripcion || ' ' || coalesce(transferencias.nombre_banco_tercero, '')) LIKE lower(?) AND transferencias.estado = ?", search_term, true)
                  .order('transferencias.id ASC')

    if transferencias.exists?
      res.set_data(transferencias, {all: true})
    else
      res.set_data([])
      cantidad_registros = Transferencia.where({ estado: true }).count
      res.add_msg(cantidad_registros == 0 ? 'No existen transferencias registradas.' : 'No existe transferencia con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  # =========================================================================================================================================================

  def calculate_and_set_tasa
    res                 = Response.new

    current_tasa        = self.divisa.getMontoTasa(self.fecha_equivalente)

    self.tasa           = current_tasa.valor
    self.monto_local    = self.monto.to_f * current_tasa.valor

    if ( self.tasa.nil? || !self.tasa.present? ) || ( self.monto_local.nil? || !self.monto_local.present? )
      res.add_msg("Error agregando la tasa de cambio de la divisa para esta transferencia, Por favor comunicarse con el soporte de Novac System.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # =========================================================================================================================================================

  def anular_registro()
    res                        = Response.new
    Transferencia.transaction do
      lock!
      if liquidaciones_transferencias.any? { |liquidacion| !liquidacion.revertida? }
        res.add_msg('La transferencia tiene una pierna liquidada sin reversa; debe revertirla antes de anular el registro.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      else
        self.user_anulador_id      = get_current_user[:id]
        self.fecha_anulacion       = DateTime.now
        self.estado                = false

        if self.save!
          res.add_msg("Transferencia anulada correctamente.")
        else
          res.add_msg("error anulando transferencia.")
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end
    end

    return res
  end

  private

  def proteger_estructura_contable_liquidada
    return unless liquidaciones_transferencias.exists?

    campos_protegidos = %w[
      cuenta_bancaria_origen_id cuenta_bancaria_destino_id divisa_id monto monto_local tasa
      fecha_equivalente nombre_banco_tercero cuenta_bancaria_tercero
    ]
    cambios = changes_to_save.keys & campos_protegidos
    if will_save_change_to_estado? && estado?
      errors.add(:estado, 'una transferencia liquidada no se puede reactivar.')
      return
    end
    cambios << 'estado' if will_save_change_to_estado? && liquidaciones_transferencias.any? { |liquidacion| !liquidacion.revertida? }
    return if cambios.empty?

    errors.add(:base, 'Los datos bancarios y financieros de una transferencia con liquidaciones son inmutables; debe revertir las piernas antes de anularla.')
  end

  def proteger_eliminacion_liquidada
    return unless liquidaciones_transferencias.exists?

    errors.add(:base, 'No se puede eliminar una transferencia con liquidaciones contables.')
    throw(:abort)
  end

end
