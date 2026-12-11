class Deposito < ApplicationRecord
  belongs_to :cuenta_bancaria
  belongs_to :divisa
  belongs_to :cuenta_contable_contrapartida, class_name: 'CuentaContable', optional: true

  belongs_to :user_creador,       class_name: 'User', optional: false
  belongs_to :user_anulador,      class_name: 'User', optional: true
  belongs_to :last_user_update,   class_name: 'User', optional: true
  has_many :liquidaciones_depositos, dependent: :restrict_with_error
  has_one :atestacion_monetaria, class_name: 'AtestacionMonetariaDeposito', dependent: :restrict_with_error

  validates :monto,             presence: { :message => "El monto del depósito no puede estar vacío." }, numericality: { greater_than: 0, :message => "La cantidad del monto del depósito debe de ser mayor a 0." }
  validates :fecha_equivalente, presence: { :message => "Debe de especificar una fecha para el depósito." }
  validate :origen_de_liquidacion_valido
  validate :proteger_cambios_despues_de_liquidar
  validate :proteger_valores_originales_atestados
  before_destroy :proteger_eliminacion_liquidada
  before_update :proteger_snapshot_monetario

  # =========================================================================================================================================================

  def self.models_includes
    includes = [
      :user_creador,
      :last_user_update,
      :user_anulador,
      { divisa: Divisa.models_includes },
      { cuenta_bancaria: CuentaBancaria.models_includes },
      :cuenta_contable_contrapartida,
    ]
    return includes
  end

  # =========================================================================================================================================================

  def self.create_update_deposito( params )
    res                 = Response.new
    Deposito.transaction do

      cuenta_bancaria   = CuentaBancaria.find_by_id(params[:cuenta_bancaria_id])

      unless cuenta_bancaria.nil? || !cuenta_bancaria.estado

        deposito        = params[:id].present? ? Deposito.lock.find_by(id: params[:id]) : Deposito.new
        unless deposito
          res.add_msg('El depósito solicitado no existe.')
          res.set_status(HTTP_STATUS_CODE[:not_found])
          transaction_rollback
          return res
        end

        deposito.user_creador_id          = get_current_user[:id] if (params[:id].nil?  || !params.has_key?(:id)) && deposito.id.nil?
        deposito.last_user_update_id      = get_current_user[:id] if (!params[:id].nil? || params.has_key?(:id)) && !deposito.id.nil?
        deposito.cuenta_bancaria_id       = params[:cuenta_bancaria_id]
        deposito.divisa_id                = params[:divisa_id]
        divisa_cambio_explicito = deposito.new_record? ||
          (deposito.divisa_id.to_s != deposito.divisa_id_in_database.to_s && [true, false].include?(deposito.es_moneda_funcional_snapshot_in_database))
        if divisa_cambio_explicito
          divisa_snapshot = Divisa.find_by(id: deposito.divisa_id)
          deposito.es_moneda_funcional_snapshot = divisa_snapshot.is_principal if [true, false].include?(divisa_snapshot&.is_principal)
          deposito.divisa_codigo_snapshot = divisa_snapshot&.code.presence || divisa_snapshot&.simbolo.presence || divisa_snapshot&.nombre
        end
        deposito.monto                    = params[:monto]
        deposito.comentario               = params[:comentario]
        deposito.numero_referencia        = params[:numero_referencia]
        deposito.fecha_equivalente        = params[:fecha_equivalente]
        deposito.tipo_origen               = params[:tipo_origen] if params.obj_has?(:tipo_origen)
        deposito.cuenta_contable_contrapartida_id = params[:cuenta_contable_contrapartida_id] if params.obj_has?(:cuenta_contable_contrapartida_id)

        deposito.valid?
        result_tasa                       = deposito.calculate_and_set_tasa

        # deposito.otras_validaciones(params)

        if result_tasa.status_valid && deposito.errors.empty? && deposito.save!
          res.set_data( deposito )

          action = params[:id] ? 'actualizado' : 'creado'
          res.add_msg("Depósito #{action} correctamente.")
        end

        if !deposito.errors.empty? || !result_tasa.status_valid
          res.add_msgs(result_tasa.get_msgs.to_a)
          res.add_msgs(deposito.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

        transaction_rollback if !deposito.errors.empty? || !res.status_valid

      else

        res.add_msg("La cuenta bancaria que seleccionó para crear este depósito, no existe")          if cuenta_bancaria.nil?
        res.add_msg("La cuenta bancaria que seleccionó para crear este depósito, está deshabilitada.") if !cuenta_bancaria.nil? && !cuenta_bancaria.estado

        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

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
      res.add_msg("Error agregando la tasa de cambio de la divisa para este deposito, Por favor comunicarse con el soporte de Novac System")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # =========================================================================================================================================================

  def anular_registro()
    res                        = Response.new
    Deposito.transaction do
      lock!
      liquidacion = liquidaciones_depositos.includes(:reversion).first
      if liquidacion && !liquidacion.revertida?
        res.add_msg('El depósito ya fue contabilizado; registre la reversa bancaria antes de anularlo.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        transaction_rollback
      else
        self.user_anulador_id = get_current_user[:id]
        self.fecha_anulacion = DateTime.now
        self.estado = false
        if save!
          res.add_msg('Depósito anulado correctamente.')
        else
          res.add_msgs(errors.full_messages)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          transaction_rollback
        end
      end
    end

    return res
  end

  private

  def origen_de_liquidacion_valido
    return if tipo_origen.blank?
    unless OrigenConfiguracionLiquidacionDeposito::TIPOS.include?(tipo_origen)
      errors.add(:tipo_origen, 'no es un origen válido para liquidar depósitos.')
      return
    end
    if tipo_origen == 'cobro_vinculado'
      errors.add(:tipo_origen, 'todavía no está habilitado porque el sistema no identifica de forma verificable la cuenta histórica de fondos del recibo.')
    elsif tipo_origen == 'otro'
      cuenta = cuenta_contable_contrapartida
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && control&.estado? && control.is_control &&
          control.id == cuenta.cuenta_control_id && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        errors.add(:cuenta_contable_contrapartida, 'debe ser una cuenta auxiliar real activa con control activo.')
      end
    elsif cuenta_contable_contrapartida_id.present?
      errors.add(:cuenta_contable_contrapartida, 'solo aplica al origen otro; traslado_caja toma la cuenta de la configuración vigente.')
    end
  end

  def proteger_cambios_despues_de_liquidar
    return unless persisted? && liquidaciones_depositos.exists?
    campos_auditables = %w[estado user_anulador_id fecha_anulacion last_user_update_id]
    if (changes_to_save.keys - campos_auditables).any? || (will_save_change_to_estado? && estado?)
      errors.add(:base, 'Un depósito con evidencia de liquidación es inmutable; debe registrarse una reversa y crear un nuevo depósito para corregirlo.')
    end
  end

  def proteger_eliminacion_liquidada
    return unless liquidaciones_depositos.exists?
    errors.add(:base, 'No se puede eliminar un depósito con evidencia contable.')
    throw(:abort)
  end

  def proteger_snapshot_monetario
    return unless will_save_change_to_es_moneda_funcional_snapshot? || will_save_change_to_divisa_codigo_snapshot?
    return if will_save_change_to_divisa_id? && liquidaciones_depositos.none?

    errors.add(:es_moneda_funcional_snapshot, 'el snapshot monetario solo cambia al actualizar explícitamente la divisa de un depósito sin liquidación.')
    throw(:abort)
  end

  def proteger_valores_originales_atestados
    return unless persisted? && atestacion_monetaria
    campos = %w[divisa_id monto tasa monto_local]
    return if (changes_to_save.keys & campos).empty?
    errors.add(:base, 'Los importes originales de un depósito atestado son inmutables; la corrección requiere revisión contable nueva.')
  end

  # =========================================================================================================================================================
  def self.filtrarDepositos(params, pagination_params)
    res    = Response.new(pagination_params)
    arg    = params[:arg]

    search_term = "%#{Deposito.sanitize_sql_like(arg.to_s.strip)}%"
    depositos = Deposito
               .joins('inner join cuentas_bancarias on depositos.cuenta_bancaria_id = cuentas_bancarias.id')
               .where("lower(depositos.monto || ' ' || depositos.comentario || ' ' || coalesce(depositos.numero_referencia, '') || ' ' || cuentas_bancarias.numero_cuenta || ' ' || cuentas_bancarias.descripcion) LIKE lower(?) AND depositos.estado = ?", search_term, true)
               .order('depositos.id ASC')

    if depositos.exists?
      res.set_data(depositos, {all: true})
    else
      res.set_data([])
      cantidad_registros = Deposito.where({ estado: true }).count
      res.add_msg(cantidad_registros == 0 ? 'No existen depositos registrados.' : 'No existe deposito con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end
end
