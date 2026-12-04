class CuentaContable < ApplicationRecord
  belongs_to :grupo_cuenta
  belongs_to :cuenta_control,   class_name: 'CuentaContable', optional: true

  attribute :cuentas_contables
  attr_accessor :contexto_divisa_banco
  validates :descripcion,               presence: { message: "Descripción no puede estar vacío" }, uniqueness: { scope: [:estado, :nivel, :cuenta_control], case_sensitive: false, message: ->(object, data) { "La cuenta #{object.descripcion} ya está registrada" } }, if: :estado
  validates :is_control,               inclusion: { in: [ true, false ], :message => "Debe de especificar si es control o auxiliar." }
  validate :bloquear_cambio_estructura_o_tipo_con_asientos_validados,
    if: -> { persisted? && (will_save_change_to_cuenta_control_id? || will_save_change_to_tipo? || will_save_change_to_origen?) }
  validate :bloquear_desactivacion_con_liquidaciones_activas,
    if: -> { persisted? && will_save_change_to_estado? && estado == false }

  # ============================================================================================================================================

  def label
    return "( #{self.codigo} ) - #{self.descripcion}"
  end
  # ============================================================================================================================================

  def self.models_includes
    includes = [ :grupo_cuenta, :cuenta_control ]
    return includes
  end

  # Contexto operativo para captura nueva. Las protecciones de historia legacy
  # usan vinculo_bancario_existente? y no dependen del estado actual.
  def self.asignar_contexto_divisa_banco!(cuentas)
    registros = cuentas.respond_to?(:to_a) ? cuentas.to_a : Array(cuentas)
    ids = registros.map(&:id).compact.uniq
    ids_por_cuenta = Hash.new { |hash, key| hash[key] = [] }
    divisas_funcionales = Divisa.where(estado: true, is_principal: true).pluck(:id)
    divisa_funcional_id = divisas_funcionales.one? ? divisas_funcionales.first : nil
    divisa_funcional_codigo = divisa_funcional_id && Divisa.find_by(id: divisa_funcional_id)&.code
    vinculos_prima_sin_moneda_funcional = []

    if ids.any?
      CuentaBancaria.joins(:divisa)
        .where(estado: true, divisas: { estado: true })
        .where('cuentas_bancarias.cuenta_contable_id IN (:ids) OR cuentas_bancarias.cuenta_contable_prima_id IN (:ids)', ids: ids)
        .pluck(:cuenta_contable_id, :cuenta_contable_prima_id, 'divisas.id', 'divisas.code')
        .each do |cuenta_id, cuenta_prima_id, divisa_id, divisa_codigo|
          ids_por_cuenta[cuenta_id] << [divisa_id, divisa_codigo] if ids.include?(cuenta_id)
          if ids.include?(cuenta_prima_id)
            if divisa_funcional_id
              ids_por_cuenta[cuenta_prima_id] << [divisa_funcional_id, divisa_funcional_codigo]
            else
              vinculos_prima_sin_moneda_funcional << cuenta_prima_id
            end
          end
        end
    end

    registros.each do |cuenta|
      divisas = ids_por_cuenta[cuenta.id].compact.uniq { |divisa_id, _codigo| divisa_id }
      cuenta.contexto_divisa_banco = if divisas.empty? && !vinculos_prima_sin_moneda_funcional.include?(cuenta.id)
        { estado: 'sin_vinculo', divisa_id: nil, divisa_codigo: nil, es_moneda_funcional: nil }
      elsif divisas.one? && !vinculos_prima_sin_moneda_funcional.include?(cuenta.id)
        { estado: 'unica_divisa', divisa_id: divisas.first[0], divisa_codigo: divisas.first[1],
          es_moneda_funcional: divisa_funcional_id.nil? ? nil : divisas.first[0].to_s == divisa_funcional_id.to_s }
      else
        { estado: 'ambiguo', divisa_id: nil, divisa_codigo: nil, es_moneda_funcional: nil }
      end
    end

    registros
  end

  def self.vinculo_bancario_existente?(cuenta_ids)
    ids = Array(cuenta_ids).compact.uniq
    return false if ids.empty?

    CuentaBancaria.where(cuenta_contable_id: ids)
      .or(CuentaBancaria.where(cuenta_contable_prima_id: ids)).exists?
  end

  def self.detalles_legacy_sin_evidencia?(cuenta_ids)
    ids = Array(cuenta_ids).compact.uniq
    return false if ids.empty?

    DetalleAsientoContable.left_joins(:evidencia_moneda_detalle_asiento)
      .where(cuenta_contable_auxiliar_id: ids, evidencia_moneda_detalle_asientos: { id: nil }).exists?
  end

  def self.detalles_gl_existentes?(cuenta_ids)
    ids = Array(cuenta_ids).compact.uniq
    return false if ids.empty?

    DetalleAsientoContable.where(cuenta_contable_auxiliar_id: ids).exists?
  end

  def self.bloquear_vinculos_bancarios!(cuenta_ids)
    ids = Array(cuenta_ids).compact.uniq
    return if ids.empty?

    CuentaBancaria.where(cuenta_contable_id: ids)
      .or(CuentaBancaria.where(cuenta_contable_prima_id: ids))
      .order(:id).lock.load
  end

  # ============================================================================================================================================

  def otras_validaciones(params, grupo_cuenta, cuenta_contable_original)

    unless self.is_control
      cuenta_control          = CuentaContable.find_by({id: self.cuenta_control_id, estado: true})

      self.errors.add(:base, "El origen de la cuenta no puede ser distinto al de su cuenta control.") if cuenta_control.origen != self.origen
      self.errors.add(:base, "El tipo de la cuenta no puede ser distinto al de su cuenta control.")   if cuenta_control.tipo   != self.tipo
    end

    if !self.id.nil? && cuenta_contable_original[:is_control] != self.is_control
      cuentas_contables = CuentaContable.where({cuenta_control_id: self.id})

      if !cuentas_contables.empty?
        msg = params[:is_control] ? "No se puede cambiar a una cuenta control, por que la cuenta: #{cuenta_contable_original[:descripcion]}, ya tiene cuentas auxiliares." : "No se puede cambiar a una cuenta auxiliar, por que la cuenta: #{cuenta_contable_original[:descripcion]}, ya tiene cuentas auxiliares."
        self.errors.add(:base, msg)
      end
    end


  end

  # ============================================================================================================================================

  def self.filtrar( params, parametros_opcionales={} )

    res                   = Response.new
    only_aux              = parametros_opcionales[:"only_aux"]
    only_control          = parametros_opcionales[:"only_control"]
    all_cuentas           = CuentaContable.all.where({ estado: true }).where("#{only_aux ? 'is_control=false' : ''} #{only_control ? 'is_control=true' : ''}").order('codigo ASC').includes(CuentaContable.models_includes)
    filter_target         = params[:filter_target]

    include_fathers_tree  = parametros_opcionales[:include_fathers_tree]

    fathers_tree          = []
    cuentas_selected      = all_cuentas.select { | cuenta | (cuenta.descripcion.downcase.include? filter_target.downcase) || (cuenta.codigo.downcase.include? filter_target.downcase) }

    cuentas_selected.uniq.each {  | cuenta_filtered | CuentaContable.get_fathers_tree(fathers_tree, cuenta_filtered.cuenta_control) unless cuenta_filtered.cuenta_control_id.nil? } if include_fathers_tree

    cuentas_filtered      = [*fathers_tree, *cuentas_selected]

    cuentas_filtered      = cuentas_filtered.select { | cuenta | !cuenta.nil? }.sort_by! { | item | item.codigo }

    asignar_contexto_divisa_banco!(cuentas_filtered) if parametros_opcionales[:contexto_divisa_banco]

    if !cuentas_filtered.empty? && cuentas_filtered.length > 0

      cuentas_send        = parametros_opcionales[:"iterator"] ? CatalogoCuenta::CuentaContable.iterator(cuentas_filtered.uniq, parametros_opcionales) : serialize_parser(cuentas_filtered.uniq, parametros_opcionales)

      res.set_data(cuentas_send)
    else
      res.set_data([])
      res.add_msg('No existen cuentas contables con las especificaciones introducidas.')
      res.set_status(HTTP_STATUS_CODE[:ok])
    end

    return res
  end

  # ============================================================================================================================================
  def self.get_fathers_tree(fathers_tree, current_cuenta)

      cuenta_is_pushed = current_cuenta.nil? ? true : fathers_tree.any? { |item| item.id == current_cuenta.id}

      fathers_tree.push(current_cuenta) if !cuenta_is_pushed && !current_cuenta.nil?

      CuentaContable.get_fathers_tree(fathers_tree, current_cuenta.cuenta_control) unless current_cuenta.cuenta_control_id.nil?
  end
  # ============================================================================================================================================

  def self.create_update_cuenta_contable(params, grupo_cuenta, is_save=false)
    res                                  = Response.new

    grupo_cuenta                         = GrupoCuenta.find_by_id(params[:grupo_cuenta_id]) if grupo_cuenta.nil?

    unless grupo_cuenta.nil?
      CuentaContable.transaction do
        cuenta_contable                    = CuentaContable.where(:id => params[:id]).first_or_create
        cuenta_contable_original           = cuenta_contable.attributes.with_indifferent_access

        params[:descripcion]               = params[:descripcion].upcase   if params[:is_control]
        params[:descripcion]               = params[:descripcion].capitalize if !params[:is_control]

        cuenta_contable.grupo_cuenta_id    = params[:grupo_cuenta_id]
        cuenta_contable.descripcion        = params[:descripcion]
        cuenta_contable.cuenta_control_id  = params[:cuenta_control_id]
        cuenta_contable.origen             = params[:origen]
        cuenta_contable.tipo               = params[:tipo]
        cuenta_contable.is_control         = params[:is_control]
        cuenta_contable.is_auto_created    = params[:is_auto_created]    if params.obj_has?(:is_auto_created)

        result_procesos                    = cuenta_contable.procesos_cuentas(grupo_cuenta, params)

        cuenta_contable.valid?
        cuenta_contable.otras_validaciones(params, grupo_cuenta, cuenta_contable_original)

        cuenta_contable.errors.delete(:grupo_cuenta) if !is_save
        if result_procesos.status_valid && cuenta_contable.errors.empty? && (!is_save || (is_save && cuenta_contable.save!))
          res.set_data(cuenta_contable)
        else
          res.add_msgs(result_procesos.get_msgs.to_a)
          res.add_msgs(cuenta_contable.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

        transaction_rollback if !cuenta_contable.errors.empty? || !res.status_valid
      end

    else
      res.add_msg("Grupo de cuenta no existe.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ============================================================================================================================================

  def procesos_cuentas(grupo_cuenta, params)
    res = Response.new

    if params[:action] == 'create'
      cuenta_control                   = CuentaContable.find_by({id: self.cuenta_control_id, estado: true}) || nil
      result_next_codigo               = CuentaContable.get_next_cuenta_codigo(self, grupo_cuenta, cuenta_control)
      result_next_nivel                = CuentaContable.get_next_cuenta_nivel(self, cuenta_control)

      if result_next_codigo.status_valid && result_next_nivel.status_valid
        self.codigo         = result_next_codigo.get_data
        self.nivel          = result_next_nivel.get_data

      else
        res.add_msgs(result_next_codigo.get_msgs.to_a)
        res.add_msgs(result_next_nivel.get_msgs.to_a)

        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    return res
  end

  # ============================================================================================================================================

  def self.get_next_cuenta_nivel(cuenta_contable, cuenta_control)
    res              = Response.new
    next_nivel       = nil


    next_nivel       = cuenta_contable.cuenta_control.nil? ? NivelesGrupos.mayor : cuenta_control.nivel + 1

    unless next_nivel.nil?
      res.set_data(next_nivel)
    else
      res.add_msg("Error creando el nivel para la cuenta contable: #{cuenta_contable.descripcion}")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ============================================================================================================================================

  def self.get_next_cuenta_codigo(cuenta_contable, grupo_cuenta, cuenta_control)
    res              = Response.new
    next_codigo      = nil

    if cuenta_contable.cuenta_control.nil?
      next_codigo    = grupo_cuenta.grupo.to_s

    else
      cantidad_cuentas   = CuentaContable.where({cuenta_control: cuenta_contable.cuenta_control, estado: true}).count

      if cuenta_control.nivel == NivelesGrupos.mayor
        next_codigo      = "#{(grupo_cuenta.grupo * 100) + (cantidad_cuentas + 1)}"
      else
        next_codigo      = "#{cuenta_control.codigo}-#{("%02d" % (cantidad_cuentas + 1))}"
      end
    end

    unless next_codigo.nil?
      res.set_data(next_codigo)
    else
      res.add_msg("Error creando el codigo para la cuenta contable: #{cuenta_contable.descripcion}.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ============================================================================================================================================

  def deactivate_or_reactivate(params, skip_condition=false)
    res         = Response.new

    if  self.cuenta_control.estado || skip_condition

      self.estado = params[:status].to_boolean

      if self.save
        cuentas_contables = CuentaContable.where({cuenta_control_id: self.id})

        cuentas_contables.each do | cuenta_contable |
          cuenta_contable.deactivate_or_reactivate(params, true) if cuenta_contable.estado != params[:status].to_boolean
        end

        action = params[:status].to_boolean ? 'reactivada' : 'desactivada'

        res.add_msg("Cuenta contable: #{self.descripcion}, #{!cuentas_contables.empty? ? "y sus cuentas auxiliares #{action}s" : action}  correctamente.")
      else
        res.add_msgs(errors.full_messages.presence || ["Error desactivando la cuenta contable: #{self.descripcion}."])
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

    else

      action = params[:status].to_boolean ? 'reactivar' : 'desactivar'

      res.add_msg("No puede #{action} esta cuenta, por que su cuenta control esta desactivada.")
      res.set_status(HTTP_STATUS_CODE[:conflict])

    end


    return res
  end

  # ============================================================================================================================================

  def self.validar_e_inicializar(items, grupo_cuenta)
    res_valid   = Response.new
    array_valid = []

    items.each do |item|
      res_temp  = self.create_update_cuenta_contable(item, grupo_cuenta, !item[:id].nil?)

      if res_temp.status_valid
        array_valid.push(res_temp.get_data)
      else
        return res_temp
      end
    end

    res_valid.set_data array_valid
    return res_valid
  end

  private

  def bloquear_cambio_estructura_o_tipo_con_asientos_validados
    return unless persisted?

    sql = self.class.sanitize_sql_array([<<~SQL.squish, id])
      WITH RECURSIVE cuentas(id) AS (
        SELECT id FROM cuentas_contables WHERE id = ?
        UNION
        SELECT hija.id FROM cuentas_contables hija
        INNER JOIN cuentas padre ON hija.cuenta_control_id = padre.id
      )
      SELECT id FROM cuentas
    SQL
    ids_subarbol = self.class.connection.select_values(sql).map(&:to_i)
    self.class.where(id: ids_subarbol).order(:id).lock.load

    tiene_asientos_validados = DetalleAsientoContable.joins(:cabeza_asiento_contable)
      .where(cuenta_contable_auxiliar_id: ids_subarbol)
      .where(cabezas_asientos_contables: { is_validated: true })
      .exists?
    return unless tiene_asientos_validados

    if will_save_change_to_cuenta_control_id?
      errors.add(:cuenta_control_id, 'No se puede cambiar la cuenta control porque esta cuenta o sus descendientes tienen asientos validados.')
    end
    if will_save_change_to_tipo?
      errors.add(:tipo, 'No se puede cambiar el tipo financiero porque esta cuenta o sus descendientes tienen asientos validados.')
    end
    if will_save_change_to_origen?
      errors.add(:origen, 'No se puede cambiar el origen débito/crédito porque esta cuenta o sus descendientes tienen asientos validados.')
    end
  end

  def bloquear_desactivacion_con_liquidaciones_activas
    sql = self.class.sanitize_sql_array([<<~SQL.squish, id])
      WITH RECURSIVE cuentas(id) AS (
        SELECT id FROM cuentas_contables WHERE id = ?
        UNION
        SELECT hija.id FROM cuentas_contables hija
        INNER JOIN cuentas padre ON hija.cuenta_control_id = padre.id
      )
      SELECT id FROM cuentas
    SQL
    ids_subarbol = self.class.connection.select_values(sql).map(&:to_i)
    self.class.where(id: ids_subarbol).order(:id).lock.load

    liquidacion_pendiente = LiquidacionDeposito.left_joins(:reversion)
      .where(reversiones_liquidaciones_depositos: { id: nil })
      .where(
        'liquidaciones_depositos.cuenta_contable_banco_id IN (:ids) OR ' \
        'liquidaciones_depositos.cuenta_control_banco_id IN (:ids) OR ' \
        'liquidaciones_depositos.cuenta_contable_contrapartida_id IN (:ids) OR ' \
        'liquidaciones_depositos.cuenta_control_contrapartida_id IN (:ids)',
        ids: ids_subarbol
      ).exists?
    if liquidacion_pendiente
      errors.add(:estado, 'No se puede desactivar esta cuenta o su subárbol porque participa en una liquidación de depósito pendiente de reversa.')
    end

    return unless self.class.connection.data_source_exists?('liquidaciones_contables_cheques')
    liquidacion_cheque_pendiente = LiquidacionContableCheque.left_joins(:reversion)
      .where(reversiones_liquidaciones_contables_cheques: { id: nil })
      .where(
        'liquidaciones_contables_cheques.cuenta_contable_banco_id IN (:ids) OR ' \
        'liquidaciones_contables_cheques.cuenta_control_banco_id IN (:ids) OR ' \
        'liquidaciones_contables_cheques.cuenta_contable_transito_id IN (:ids) OR ' \
        'liquidaciones_contables_cheques.cuenta_control_transito_id IN (:ids)',
        ids: ids_subarbol
      ).exists?
    if liquidacion_cheque_pendiente
      errors.add(:estado, 'No se puede desactivar esta cuenta o su subárbol porque participa en una liquidación de cheque pendiente de reversa.')
    end

    cheques_sin_liquidar = Cheque.where(estado: true, estado_liquidacion: 'pendiente_liquidacion')
      .where.not(pago_factura_id: nil)
    if self.class.connection.data_source_exists?('liquidaciones_contables_cheques')
      cheques_sin_liquidar = cheques_sin_liquidar.where.not(id: LiquidacionContableCheque.select(:cheque_id))
    end
    pagos_cheque_pendientes = cheques_sin_liquidar.select(:pago_factura_id)
    cuenta_bancaria_cheque_pendiente = CuentaBancaria.where(
      id: cheques_sin_liquidar.select(:cuenta_bancaria_id),
      cuenta_contable_id: ids_subarbol
    ).exists?
    cuenta_transitoria_cheque_pendiente = DetalleAsientoContable.where(
      origen_type: 'PagoFactura', origen_id: pagos_cheque_pendientes,
      rol_contable: 'pago_suplidor_cheque', cuenta_contable_auxiliar_id: ids_subarbol
    ).exists?
    if cuenta_bancaria_cheque_pendiente || cuenta_transitoria_cheque_pendiente
      errors.add(:estado, 'No se puede desactivar esta cuenta o su subárbol porque pertenece a un pago con cheque pendiente de liquidación o reversa.')
    end
  end
end
