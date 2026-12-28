class AsignacionConduceFactura < ApplicationRecord
  self.table_name = 'asignaciones_conduces_facturas'
  PERSISTENCIA_HABILITADA = true
  MODOS_COGS_VALIDOS = %w[al_conducir al_facturar_diferido al_facturar_directo sin_contabilidad].freeze

  belongs_to :detalle_factura, inverse_of: :asignaciones_despachos_independientes
  belongs_to :detalle_conduce, inverse_of: :asignaciones_factura_independiente
  belongs_to :cuenta_contable_contrapartida, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_inventario, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_transitoria, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_costo_ventas, class_name: 'CuentaContable', optional: true

  validates :cantidad_base, presence: true, numericality: { greater_than: 0 }
  validates :detalle_conduce_id, uniqueness: { scope: :detalle_factura_id }
  validate :vinculos_coinciden
  validate :linea_no_excede_factura
  validate :snapshot_reclasificacion_valido
  validate :posting_integrado
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  class Error < StandardError; end

  def self.persistir_lote!(detalle_factura:, asignaciones:)
    raise Error, 'La línea de factura debe estar guardada antes de asignar despachos.' unless detalle_factura&.persisted?
    raise Error, 'Debe indicar una lista de despachos.' unless asignaciones.is_a?(Array) && asignaciones.any?
    raise Error, 'La factura aún no está habilitada para guardar asignaciones de conduces.' unless PERSISTENCIA_HABILITADA

    transaction do
      Inventario::Ledger.lock!
      invoice_id = DetalleFactura.where(id: detalle_factura.id).pick(:cabecera_factura_id)
      invoice = CabeceraFactura.lock.find(invoice_id)
      invoice_line = DetalleFactura.lock.find(detalle_factura.id)
      validar_factura!(invoice: invoice, invoice_line: invoice_line)
      raise Error, 'La línea ya conserva asignaciones de despachos.' if exists?(detalle_factura_id: invoice_line.id)

      normalized = normalizar_payload!(asignaciones)
      raise Error, 'Las cantidades asignadas deben cubrir exactamente la cantidad base de la línea facturada.' unless
        normalized.sum { |row| row[:cantidad_base] } == decimal!(invoice_line.cantidad_en_unidades, 'cantidad facturada')

      dispatch_ids = normalized.map { |row| row[:detalle_conduce_id] }
      dispatches = DetalleConduce.where(id: dispatch_ids).order(:id).lock.to_a
      raise Error, 'Uno o más detalles de conduce ya no existen.' unless dispatches.map(&:id) == dispatch_ids.sort
      dispatches_by_id = dispatches.index_by(&:id)
      reservados = Inventario::ConducesIndependientesDisponibles.cantidades_facturadas(dispatch_ids)
      retornados = Inventario::ConducesIndependientesDisponibles.cantidades_devuelta_o_reservada(dispatch_ids)

      rows = normalized.map do |row|
        dispatch = dispatches_by_id.fetch(row[:detalle_conduce_id])
        if invoice.serie.to_s == SerieFactura.electronica.to_s &&
            !Contabilidad::ReconocimientoVentaElectronica.conduces_electronicos_autorizados?(politica: dispatch.cogs_conduce_independiente_snapshot)
          raise Error, 'El modo histórico del conduce no está habilitado para esta venta electrónica.'
        end
        if dispatch.cogs_conduce_independiente_snapshot == 'al_facturar' &&
            !ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
          raise Error, 'La política al_facturar sigue bloqueada; no se pueden crear asignaciones M:N hasta abrir el gate del ciclo completo.'
        end
        unless Inventario::ConducesIndependientesDisponibles.identidad_coincide?(
          detalle_factura: invoice_line, detalle_conduce: dispatch
        )
          raise Error, "El despacho ##{dispatch.id} no coincide con el cliente, artículo, unidad o fuente de la línea facturada."
        end
        politica = dispatch.cogs_conduce_independiente_snapshot
        raise Error, "El despacho ##{dispatch.id} no conserva una política independiente verificable." unless
          %w[al_conducir al_facturar].include?(politica)
        raise Error, "El despacho ##{dispatch.id} no conserva snapshot contable." if dispatch.contabilidad_habilitada_snapshot.nil?
        fecha_conduce = dispatch.cabecera_conduce.fecha_equivalente&.to_date
        fecha_factura = invoice.fecha_equivalente&.to_date
        raise Error, "La fecha de factura es anterior al despacho ##{dispatch.id}." unless fecha_factura && fecha_conduce && fecha_factura >= fecha_conduce
        if politica == 'al_conducir' && dispatch.contabilidad_habilitada_snapshot == false && system_has_contabilidad != false
          raise Error, "El despacho ##{dispatch.id} no tiene COGS histórico y la contabilidad está activa o sin determinar al facturar; asignarlo dejaría el costo sin reconocer."
        end
        if politica == 'al_facturar' && dispatch.contabilidad_habilitada_snapshot == true && system_has_contabilidad != true
          raise Error, "El despacho ##{dispatch.id} conserva costo transitorio contable; no se puede facturar mientras la contabilidad esté apagada o sin determinar."
        end

        disponible = decimal!(dispatch.cantidad_en_unidades, 'cantidad despachada') - reservados[dispatch.id] - retornados[dispatch.id]
        raise Error, "La cantidad asignada supera la disponibilidad del despacho ##{dispatch.id}." if row[:cantidad_base] > disponible

        snapshot = if politica == 'al_conducir'
          snapshot_al_conducir!(dispatch, row[:cantidad_base])
        else
          Contabilidad::AsientosAutomaticos::ReclasificacionConduceFacturado.snapshot_para!(
            detalle_conduce: dispatch, cantidad_base: row[:cantidad_base], fecha_factura: fecha_factura
          )
        end
        raise Error, "El despacho ##{dispatch.id} no produjo un snapshot contable para la asignación." unless snapshot.is_a?(Hash)
        new({ detalle_factura: invoice_line, detalle_conduce: dispatch, cantidad_base: row[:cantidad_base] }.merge(snapshot))
      end
      rows.each do |assignment|
        raise Error, assignment.errors.full_messages.join(' ') unless assignment.valid?
      end
      rows.each(&:save!)
      rows
    end
  rescue ActiveRecord::RecordInvalid => error
    raise Error, error.record.errors.full_messages.join(' ')
  rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
    Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
    PeriodoFiscal::PeriodoCerradoError => error
    raise Error, error.message
  end

  def self.normalizar_payload!(rows)
    normalized = rows.map do |row|
      raise Error, 'Cada asignación debe contener solo detalle_conduce_id y cantidad_base.' unless row.respond_to?(:key?)
      values = row.respond_to?(:to_unsafe_h) ? row.to_unsafe_h : row
      keys = values.keys.map(&:to_s)
      allowed = %w[detalle_conduce_id cantidad_base]
      raise Error, 'El payload de asignación contiene campos no permitidos.' unless (keys - allowed).empty? && (allowed - keys).empty?
      values = values.with_indifferent_access
      id = Integer(values[:detalle_conduce_id].to_s, 10)
      quantity = decimal!(values[:cantidad_base], 'cantidad asignada')
      quantized = quantity.round(12, BigDecimal::ROUND_HALF_UP)
      raise Error, 'La cantidad asignada supera la precisión de 12 decimales.' unless quantity == quantized
      raise Error, 'La cantidad asignada debe ser positiva.' unless quantized.positive?
      { detalle_conduce_id: id, cantidad_base: quantized }
    rescue ArgumentError, TypeError
      raise Error, 'El ID de despacho o la cantidad asignada no es válido.'
    end
    ids = normalized.map { |row| row[:detalle_conduce_id] }
    raise Error, 'No se puede repetir un despacho dentro de la misma línea.' unless ids.uniq.length == ids.length
    normalized.sort_by { |row| row[:detalle_conduce_id] }
  end

  def self.validar_factura!(invoice:, invoice_line:)
    unless invoice&.persisted? && invoice.estado? && invoice.tipo.to_s.downcase == 'venta' &&
        invoice.is_external != true && !invoice.is_adelantada? && !invoice.is_nota? && invoice.pre_factura.blank? &&
        invoice.condicion.to_s.casecmp('Crédito').zero? &&
        (invoice.serie.to_s != SerieFactura.electronica.to_s ||
          Contabilidad::ReconocimientoVentaElectronica.conduces_electronicos_autorizados?) &&
        invoice.pagada != true && invoice.detalle_recibos.none? &&
        invoice_line.cabecera_factura_id == invoice.id && Inventario::MovimientoFisico.inventariable?(invoice_line.articulo)
      raise Error, 'Solo se pueden asignar despachos a líneas inventariables de facturas normales no externas de venta a crédito, activas, sin pagos ni eCF.'
    end
  end

  def self.validar_cogs_historico!(dispatch)
    event = ContabilizacionAutomatica.find_by(
      evento_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce', origen_id: dispatch.id,
      revision: 1, estado: 'procesada'
    )
    journal = event&.cabeza_asiento_contable
    unless event&.procesada_historicamente? && journal&.persisted? && journal.estado && journal.is_validated
      raise Error, "El despacho ##{dispatch.id} no conserva un COGS histórico activo y validado."
    end
    wac = MovimientoInventarioValorizado.find_by(
      origen_type: 'CabeceraConduce', origen_id: dispatch.cabecera_conduce_id,
      origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id,
      articulo_id: dispatch.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil
    )
    wac = nil if wac&.reverso.present?
    raise Error, "El despacho ##{dispatch.id} no conserva una salida WAC histórica activa." unless wac

    lines_by_role = {}
    %w[costo_ventas inventario].each do |role|
      lines = journal.detalles_asientos_contables.where(
        rol_contable: role, origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id
      ).to_a
      side = role == 'costo_ventas' ? :valor_debito : :valor_credito
      expected_amount = wac.valor_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      unless lines.one? && lines.first.public_send(side).to_d == expected_amount &&
          lines.first.cuenta_contable_auxiliar_id.present? && lines.first.cuenta_contable_auxiliar.estado? &&
          lines.first.cuenta_contable_auxiliar.is_control == false
        raise Error, "El asiento histórico del despacho no conserva una línea única para #{role}."
      end
      lines_by_role[role] = lines.first
    end
    { wac: wac, cogs_line: lines_by_role.fetch('costo_ventas'), inventory_line: lines_by_role.fetch('inventario') }
  end

  def self.snapshot_al_conducir!(dispatch, cantidad)
    cantidad_total = decimal!(dispatch.cantidad_en_unidades, 'cantidad despachada')
    source_wac = MovimientoInventarioValorizado.where(
      origen_type: 'CabeceraConduce', origen_id: dispatch.cabecera_conduce_id,
      origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id,
      articulo_id: dispatch.articulo_id, tipo: 'venta', direccion: 'salida',
      reversa_de_id: nil
    ).to_a.reject { |movimiento| movimiento.reverso.present? }
    raise Error, "El despacho ##{dispatch.id} no conserva una salida WAC única." unless
      source_wac.one? && source_wac.first.cantidad_base.to_d == cantidad_total && source_wac.first.valor_funcional.to_d.positive?

    previos = joins(detalle_factura: :cabecera_factura).where(detalle_conduce_id: dispatch.id)
      .where("cabecera_facturas.estado = TRUE OR cabecera_facturas.id IN (SELECT cabecera_factura_id FROM reconocimientos_ventas_electronicas WHERE estado = 'pendiente')")
      .order(:id).lock.to_a
    if dispatch.contabilidad_habilitada_snapshot == false
      raise Error, 'La asignación anterior al_conducir tiene un snapshot de modo ausente o incompatible.' if
        previos.any? { |row| row.modo_cogs != 'sin_contabilidad' || row.valor_wac_asignado.nil? ||
          row.valor_funcional_reclasificacion.to_d != 0 || row.cuenta_contable_contrapartida_id.present? ||
          row.cuenta_contable_inventario_id.present? || row.cuenta_contable_transitoria_id.present? || row.cuenta_contable_costo_ventas_id.present? }
      wac_previo = previos.sum { |row| row.valor_wac_asignado.to_d }
      cantidad_previa = previos.sum { |row| row.cantidad_base.to_d }
      total_wac = source_wac.first.valor_funcional.to_d
      objetivo = cantidad_previa + cantidad == cantidad_total ? total_wac :
        (total_wac * (cantidad_previa + cantidad) / cantidad_total).round(8, BigDecimal::ROUND_HALF_UP)
      importe_wac = objetivo - wac_previo
      raise Error, 'El tramo de WAC debe ser mayor que cero y conservar ocho decimales.' unless
        importe_wac.positive? && importe_wac == importe_wac.round(8, BigDecimal::ROUND_HALF_UP)

      return { modo_cogs: 'sin_contabilidad', valor_wac_asignado: importe_wac,
        valor_funcional_reclasificacion: BigDecimal('0'), cuenta_contable_contrapartida_id: nil,
        cuenta_contable_inventario_id: nil,
        cuenta_contable_transitoria_id: nil, cuenta_contable_costo_ventas_id: nil }
    end
    raise Error, "El despacho ##{dispatch.id} tiene snapshot contable desconocido." unless dispatch.contabilidad_habilitada_snapshot == true

    historico = validar_cogs_historico!(dispatch)
    unless previos.all? { |row| row.modo_cogs == 'al_conducir' && row.valor_wac_asignado.present? && row.valor_funcional_reclasificacion&.positive? &&
        row.cuenta_contable_contrapartida_id.present? &&
        (row.cuenta_contable_inventario_id.nil? || row.cuenta_contable_inventario_id == row.cuenta_contable_contrapartida_id) &&
        row.cuenta_contable_transitoria_id.nil? && row.cuenta_contable_costo_ventas_id.present? }
      raise Error, 'El despacho tiene asignaciones previas con snapshots contables ausentes o incompatibles.' if previos.any?
    end
    cantidad_previa = previos.sum { |row| row.cantidad_base.to_d }
    wac_previo = previos.sum { |row| row.valor_wac_asignado.to_d }
    cogs_previo = previos.sum { |row| row.valor_funcional_reclasificacion.to_d }
    total_wac = historico[:wac].valor_funcional.to_d
    total_cogs = historico[:cogs_line].valor_debito.to_d
    objetivo_wac = cantidad_previa + cantidad == cantidad_total ? total_wac :
      (total_wac * (cantidad_previa + cantidad) / cantidad_total).round(8, BigDecimal::ROUND_HALF_UP)
    objetivo_cogs = cantidad_previa + cantidad == cantidad_total ? total_cogs :
      (total_cogs * (cantidad_previa + cantidad) / cantidad_total).round(6, BigDecimal::ROUND_HALF_UP)
    wac_asignado = objetivo_wac - wac_previo
    cogs_asignado = objetivo_cogs - cogs_previo
    unless wac_asignado.positive? && wac_asignado == wac_asignado.round(8, BigDecimal::ROUND_HALF_UP) &&
        cogs_asignado.positive? && cogs_asignado == cogs_asignado.round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El tramo debe tener WAC positivo a ocho decimales y COGS positivo a seis decimales.'
    end

    { modo_cogs: 'al_conducir', valor_wac_asignado: wac_asignado,
      valor_funcional_reclasificacion: cogs_asignado,
      cuenta_contable_contrapartida_id: historico[:inventory_line].cuenta_contable_auxiliar_id,
      cuenta_contable_inventario_id: historico[:inventory_line].cuenta_contable_auxiliar_id,
      cuenta_contable_transitoria_id: nil,
      cuenta_contable_costo_ventas_id: historico[:cogs_line].cuenta_contable_auxiliar_id }
  end

  def self.decimal!(value, label)
    amount = BigDecimal(value.to_s)
    raise Error, "La #{label} debe ser finita." unless amount.finite?

    amount
  rescue ArgumentError, TypeError, FloatDomainError
    raise Error, "La #{label} no es válida."
  end

  private

  def vinculos_coinciden
    return if detalle_factura.blank? || detalle_conduce.blank?

    unless Inventario::ConducesIndependientesDisponibles.identidad_coincide?(
      detalle_factura: detalle_factura,
      detalle_conduce: detalle_conduce
    )
      errors.add(:base, 'La asignación requiere una factura normal activa y un despacho independiente del mismo cliente, artículo y unidad, con fuentes física y WAC exactas.')
    end
  end

  def linea_no_excede_factura
    return if detalle_factura.blank? || cantidad_base.blank?

    total_previo = self.class.where(detalle_factura_id: detalle_factura_id)
      .where.not(id: id)
      .sum(:cantidad_base).to_d
    total = total_previo + cantidad_base.to_d
    cantidad_facturada = detalle_factura.cantidad_en_unidades.to_d
    errors.add(:cantidad_base, 'La suma de asignaciones supera la cantidad base de la línea facturada.') if total > cantidad_facturada
  end

  def posting_integrado
    return if PERSISTENCIA_HABILITADA

    errors.add(:base, 'La asociación por despacho permanece bloqueada hasta integrar el posting WAC/COGS y sus reversas en la factura normal.')
  end

  def snapshot_reclasificacion_valido
    unless MODOS_COGS_VALIDOS.include?(modo_cogs)
      errors.add(:modo_cogs, 'debe conservar el modo explícito de costo de cada despacho facturado.')
      return
    end

    wac = valor_wac_asignado
    unless wac.is_a?(BigDecimal) && wac.finite? && wac.positive? && wac == wac.round(8, BigDecimal::ROUND_HALF_UP)
      errors.add(:valor_wac_asignado, 'debe ser positivo, finito y conservar hasta ocho decimales.')
    end

    importe_gl = valor_funcional_reclasificacion
    unless importe_gl.is_a?(BigDecimal) && importe_gl.finite? && importe_gl == importe_gl.round(6, BigDecimal::ROUND_HALF_UP)
      errors.add(:valor_funcional_reclasificacion, 'debe ser finito y conservar seis decimales.')
      return
    end

    case modo_cogs
    when 'sin_contabilidad'
      if detalle_conduce&.cogs_conduce_independiente_snapshot == 'al_facturar' &&
          !ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
        errors.add(:base, 'Las asignaciones al_facturar siguen bloqueadas hasta abrir el gate del ciclo completo.')
      end
      unless importe_gl.zero? && cuenta_contable_contrapartida_id.nil? && cuenta_contable_transitoria_id.nil? && cuenta_contable_costo_ventas_id.nil? &&
          cuenta_contable_inventario_id.nil? &&
          %w[al_conducir al_facturar].include?(detalle_conduce&.cogs_conduce_independiente_snapshot) && detalle_conduce.contabilidad_habilitada_snapshot == false
        errors.add(:base, 'sin_contabilidad requiere política independiente, snapshot contable false, GL en cero y ninguna cuenta contable.')
      end
    when 'al_conducir'
      unless detalle_conduce&.cogs_conduce_independiente_snapshot == 'al_conducir' && detalle_conduce.contabilidad_habilitada_snapshot == true &&
          importe_gl.positive? && cuenta_contable_transitoria_id.nil? &&
          (cuenta_contable_inventario_id.nil? || cuenta_contable_inventario_id == cuenta_contable_contrapartida_id)
        errors.add(:base, 'al_conducir requiere el asiento histórico COGS del despacho y su snapshot de cuentas.')
      end
      validar_cuenta_historica(cuenta_contable_contrapartida, :cuenta_contable_contrapartida, grupo_esperado: 1)
      validar_cuenta_historica(cuenta_contable_inventario, :cuenta_contable_inventario, grupo_esperado: 1) if cuenta_contable_inventario_id.present?
      validar_cuenta_historica(cuenta_contable_costo_ventas, :cuenta_contable_costo_ventas, grupo_esperado: 5)
    when 'al_facturar_directo'
      if !ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
        errors.add(:base, 'Las asignaciones al_facturar siguen bloqueadas hasta abrir el gate del ciclo completo.')
      end
      unless detalle_conduce&.cogs_conduce_independiente_snapshot == 'al_facturar' && detalle_conduce.contabilidad_habilitada_snapshot == false &&
          importe_gl.positive? && cuenta_contable_transitoria_id.nil? && cuenta_contable_inventario_id.present? &&
          cuenta_contable_inventario_id == cuenta_contable_contrapartida_id
        errors.add(:base, 'al_facturar_directo requiere despacho al_facturar sin contabilidad en su snapshot y un COGS directo explícito.')
      end
      validar_cuenta_historica(cuenta_contable_contrapartida, :cuenta_contable_contrapartida, grupo_esperado: 1)
      validar_cuenta_historica(cuenta_contable_inventario, :cuenta_contable_inventario, grupo_esperado: 1)
      validar_cuenta_historica(cuenta_contable_costo_ventas, :cuenta_contable_costo_ventas, grupo_esperado: 5)
    when 'al_facturar_diferido'
      if !ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
        errors.add(:base, 'Las asignaciones al_facturar siguen bloqueadas hasta abrir el gate del ciclo completo.')
      end
      unless detalle_conduce&.cogs_conduce_independiente_snapshot == 'al_facturar' && detalle_conduce.contabilidad_habilitada_snapshot == true &&
          importe_gl.positive? && cuenta_contable_transitoria_id.to_s == cuenta_contable_contrapartida_id.to_s &&
          cuenta_contable_inventario_id.present? && cuenta_contable_inventario_id != cuenta_contable_contrapartida_id
        errors.add(:base, 'al_facturar_diferido requiere cuenta transitoria histórica, COGS y contabilidad activa al despacho.')
      end
      validar_cuenta_historica(cuenta_contable_contrapartida, :cuenta_contable_contrapartida, grupo_esperado: 1)
      validar_cuenta_historica(cuenta_contable_inventario, :cuenta_contable_inventario, grupo_esperado: 1)
      validar_cuenta_historica(cuenta_contable_costo_ventas, :cuenta_contable_costo_ventas, grupo_esperado: 5)
    end
  end

  def validar_cuenta_historica(cuenta, atributo, grupo_esperado:)
    control = cuenta&.cuenta_control
    unless cuenta&.persisted? && cuenta.estado? && cuenta.is_control == false && cuenta.cuenta_control_id.present? &&
        control&.persisted? && control.estado? && control.is_control &&
        control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
        cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == grupo_esperado
      errors.add(atributo, "debe ser una cuenta auxiliar activa del grupo #{grupo_esperado} con cuenta control activa.")
    end
  end

  def bloquear_mutacion
    errors.add(:base, 'Las asignaciones de despachos a facturas son inmutables; deben conservarse junto al historial contable.')
    throw(:abort)
  end
end
