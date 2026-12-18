require 'bigdecimal'

class AsignacionDespachoNotaCredito < ApplicationRecord
  self.table_name = 'asignaciones_despachos_notas_credito'
  MAX_ASIGNACIONES = 100

  class Error < StandardError; end

  belongs_to :detalle_factura_nota
  belongs_to :detalle_conduce
  belongs_to :asignacion_conduce_factura, optional: true
  belongs_to :cuenta_contable_contrapartida, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_costo_ventas, class_name: 'CuentaContable', optional: true

  MODOS_COGS = %w[al_conducir al_facturar_diferido al_facturar_directo sin_contabilidad].freeze
  MODOS_COGS_SNAPSHOT = %w[al_conducir al_facturar_diferido al_facturar_directo sin_contabilidad].freeze
  ESTADOS_SNAPSHOT_CONTABLE = %w[pendiente capturado].freeze

  validates :cantidad_base, presence: true, numericality: { greater_than: 0 }
  validates :detalle_conduce_id, uniqueness: { scope: :detalle_factura_nota_id }
  validate :despacho_coincide_con_detalle_facturado
  validate :snapshot_contable_coherente
  before_update :bloquear_mutacion, unless: :sellado_inicial_en_progreso?
  before_destroy :bloquear_mutacion

  def self.fuente_independiente_valida?(detalle:, movimiento:, articulo_id:, cantidad:)
    return false unless detalle.is_a?(DetalleFacturaNota) && movimiento&.persisted? &&
      movimiento.tipo == 'venta' && movimiento.direccion == 'salida' && movimiento.articulo_id == articulo_id &&
      movimiento.origen_type == 'CabeceraConduce' && movimiento.origen_detalle_type == 'DetalleConduce' &&
      movimiento.reversa_de_id.nil? && movimiento.reverso.blank?

    factura = detalle.factura_aplicada&.cabecera_factura
    asignacion = find_by(detalle_factura_nota_id: detalle.id, detalle_conduce_id: movimiento.origen_detalle_id, cantidad_base: cantidad)
    facturada = asignacion&.asignacion_conduce_factura
    despacho = asignacion&.detalle_conduce
    return false unless factura && !factura.is_adelantada? && facturada && despacho && facturada.detalle_factura_id == detalle.detalle_factura_id &&
      facturada.detalle_conduce_id == despacho&.id && despacho&.cabecera_conduce_id == movimiento.origen_id &&
      despacho.articulo_id == articulo_id

    validar_snapshot_factura!(dispatch: despacho, asignacion_factura: facturada)
    true
  rescue Error
    false
  end

  # Completes a newly allocated snapshot from the exact movement written by the
  # valuation service. The assignment remains immutable after this one transition.
  def sellar_snapshot_contable!(movimiento_wac:)
    raise Error, 'La asignación de la nota debe estar persistida antes de capturar su costo.' unless persisted?
    raise Error, 'Solo se puede capturar una vez el snapshot contable pendiente.' unless snapshot_contable_estado == 'pendiente'
    if asignacion_conduce_factura_id.present?
      self.class.validar_snapshot_factura!(dispatch: detalle_conduce, asignacion_factura: asignacion_conduce_factura)
    end
    raise Error, 'El movimiento WAC no corresponde a esta asignación de devolución.' unless
      movimiento_wac&.origen_type == 'Nota' && movimiento_wac.origen_id == detalle_factura_nota.factura_aplicada.nota_id &&
      movimiento_wac.origen_detalle_type == 'DetalleFacturaNota' && movimiento_wac.origen_detalle_id == detalle_factura_nota_id &&
      movimiento_wac.articulo_id == detalle_factura_nota.articulo_id && movimiento_wac.cantidad_base.to_d == cantidad_base.to_d &&
      movimiento_wac.tipo == 'devolucion_venta' && movimiento_wac.direccion == 'entrada' && movimiento_wac.reversa_de_id.nil? &&
      movimiento_wac.reverso.blank?

    valor_wac = decimal_snapshot!(movimiento_wac.valor_funcional, 8, 'costo WAC devuelto')
    raise Error, 'El costo WAC devuelto debe ser positivo.' unless valor_wac.positive?
    validar_valor_al_facturar!(valor_wac: valor_wac)
    if %w[al_conducir al_facturar_diferido al_facturar_directo].include?(modo_cogs)
      valor_gl = valor_gl_acumulado!(valor_wac)
      raise Error, 'El costo GL de la devolución redondea a cero a seis decimales.' unless valor_gl.positive?
    elsif modo_cogs == 'sin_contabilidad'
      valor_gl = BigDecimal('0')
    else
      raise Error, 'El modo COGS del snapshot de nota no está soportado.'
    end

    @sellado_inicial_en_progreso = true
    update!(snapshot_contable_estado: 'capturado', valor_wac_devuelto: valor_wac,
      valor_funcional_cogs_devuelto: valor_gl)
  rescue ActiveRecord::RecordInvalid => error
    raise Error, error.record.errors.full_messages.join(' ')
  ensure
    @sellado_inicial_en_progreso = false
  end

  # No hay una cuenta de diferencia configurada para separar el costo vigente
  # del costo histórico de la asignación facturada. Exigir igualdad evita que
  # el inventario GL diverja del ledger valorizado al registrar la devolución.
  def validar_valor_al_facturar!(valor_wac:)
    return true unless %w[al_facturar_diferido al_facturar_directo].include?(modo_cogs)

    valor_gl = valor_gl_acumulado!(valor_wac.to_d)
    unless valor_gl.positive? && valor_gl == valor_wac.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'La devolución al facturar tiene una diferencia entre WAC y COGS histórico; requiere una política y cuenta de diferencia antes de contabilizar.'
    end
    true
  end

  def snapshot_contable_capturado?
    snapshot_contable_estado == 'capturado'
  end

  def self.snapshot_cuentas_despacho!(dispatch:, asignacion_factura: nil)
    if asignacion_factura
      snapshot = validar_snapshot_factura!(dispatch: dispatch, asignacion_factura: asignacion_factura)
      return {
        modo_cogs: snapshot.fetch(:modo_cogs),
        # In a deferred dispatch, the NC returns inventory, never the transit account.
        cuenta_contable_contrapartida_id: snapshot[:cuenta_contable_inventario_id],
        cuenta_contable_costo_ventas_id: snapshot[:cuenta_contable_costo_ventas_id]
      }
    end

    unless dispatch.cogs_conduce_independiente_snapshot == 'al_conducir' || dispatch.evento_salida_factura_adelantada == 'al_conducir'
      raise Error, 'El despacho no conserva una política al_conducir verificable.'
    end
    raise Error, 'El despacho no conserva el snapshot de contabilidad necesario para la nota.' if dispatch.contabilidad_habilitada_snapshot.nil?
    return { modo_cogs: 'sin_contabilidad', cuenta_contable_contrapartida_id: nil,
      cuenta_contable_costo_ventas_id: nil } if dispatch.contabilidad_habilitada_snapshot == false

    event = ContabilizacionAutomatica.find_by(
      evento_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce', origen_id: dispatch.id,
      revision: 1, estado: 'procesada'
    )
    journal = event&.cabeza_asiento_contable
    unless event&.procesada_historicamente? && journal&.persisted? && journal.estado && journal.is_validated
      raise Error, "El despacho ##{dispatch.id} no conserva un asiento COGS histórico activo y validado."
    end

    account_ids = %w[inventario costo_ventas].to_h do |role|
      lines = journal.detalles_asientos_contables.where(
        rol_contable: role, origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id
      ).to_a
      side = role == 'inventario' ? :valor_credito : :valor_debito
      unless lines.one? && lines.first.public_send(side).to_d.positive? &&
          lines.first.cuenta_contable_auxiliar_id.present? && lines.first.cuenta_contable_auxiliar.estado? &&
          lines.first.cuenta_contable_auxiliar.is_control == false
        raise Error, "El asiento del despacho no conserva una cuenta histórica única para #{role}."
      end
      [role, lines.first.cuenta_contable_auxiliar_id]
    end
    { modo_cogs: 'al_conducir', cuenta_contable_contrapartida_id: account_ids.fetch('inventario'),
      cuenta_contable_costo_ventas_id: account_ids.fetch('costo_ventas') }
  end

  def self.validar_snapshot_factura!(dispatch:, asignacion_factura:)
    unless Inventario::ConducesIndependientesDisponibles.politica_cogs_habilitada?(dispatch)
      raise Error, 'El despacho no conserva una política/snapshot permitido; al_facturar permanece bloqueado hasta completar su gate.'
    end
    mode = asignacion_factura&.modo_cogs
    unless asignacion_factura&.persisted? && asignacion_factura.detalle_conduce_id == dispatch.id && MODOS_COGS.include?(mode)
      raise Error, 'La asignación de despacho a factura no conserva un modo COGS explícito y verificable.'
    end
    expected_policy = case mode
    when 'al_conducir' then dispatch.cogs_conduce_independiente_snapshot == 'al_conducir'
    when 'al_facturar_diferido', 'al_facturar_directo' then dispatch.cogs_conduce_independiente_snapshot == 'al_facturar'
    when 'sin_contabilidad' then %w[al_conducir al_facturar].include?(dispatch.cogs_conduce_independiente_snapshot)
    else false
    end
    expected_contabilidad = !%w[sin_contabilidad al_facturar_directo].include?(mode)
    unless expected_policy && dispatch.contabilidad_habilitada_snapshot == expected_contabilidad
      raise Error, 'La política o el snapshot contable del despacho difiere de la asignación facturada.'
    end

    amount = decimal!(asignacion_factura.valor_funcional_reclasificacion, 'importe GL histórico de la asignación')
    if mode == 'sin_contabilidad'
      unless amount.zero? && asignacion_factura.cuenta_contable_inventario_id.nil? &&
          asignacion_factura.cuenta_contable_contrapartida_id.nil? && asignacion_factura.cuenta_contable_transitoria_id.nil? &&
          asignacion_factura.cuenta_contable_costo_ventas_id.nil?
        raise Error, 'El snapshot sin_contabilidad contiene importe GL o cuentas incompatibles.'
      end
      return { modo_cogs: mode, valor_funcional: BigDecimal('0') }
    end
    unless amount.positive? && amount == amount.round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El importe GL de la asignación facturada debe ser positivo y conservar seis decimales.'
    end

    inventory_id = asignacion_factura.cuenta_contable_inventario_id || asignacion_factura.cuenta_contable_contrapartida_id
    cogs_id = asignacion_factura.cuenta_contable_costo_ventas_id
    # The invoice-allocation field historically points to transit in deferred
    # mode. The NC snapshot returned below always points to inventory.
    source_counterpart_id = mode == 'al_facturar_diferido' ? asignacion_factura.cuenta_contable_transitoria_id : inventory_id
    unless asignacion_factura.cuenta_contable_contrapartida_id.to_s == source_counterpart_id.to_s
      raise Error, 'La contrapartida del snapshot fuente no coincide con el modo contable de la factura.'
    end
    inventory = CuentaContable.find_by(id: inventory_id, estado: true, is_control: false)
    cogs = CuentaContable.find_by(id: cogs_id, estado: true, is_control: false)
    raise Error, 'La asignación no conserva cuentas auxiliares históricas activas de inventario y COGS.' unless inventory && cogs

    historical_lines = {}
    case mode
    when 'al_conducir'
      raise Error, 'El snapshot al_conducir no conserva cuenta de inventario idéntica a su contrapartida ni excluye cuenta transitoria.' unless
        asignacion_factura.cuenta_contable_contrapartida_id.to_s == inventory.id.to_s && asignacion_factura.cuenta_contable_transitoria_id.nil?
      wac = MovimientoInventarioValorizado.where(origen_type: 'CabeceraConduce', origen_id: dispatch.cabecera_conduce_id,
        origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id, articulo_id: dispatch.articulo_id,
        tipo: 'venta', direccion: 'salida', reversa_de_id: nil).to_a.reject { |movimiento| movimiento.reverso.present? }
      raise Error, 'El despacho al_conducir no conserva una salida WAC única.' unless wac.one? && wac.first.valor_funcional.to_d.positive?
      dispatch_gl = wac.first.valor_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      historical_lines[:inventario] = validar_linea_asiento!(event_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce', origen_id: dispatch.id,
        detail_type: 'DetalleConduce', detail_id: dispatch.id, role: 'inventario', side: :valor_credito, account_id: inventory.id, amount: dispatch_gl)
      historical_lines[:costo_ventas] = validar_linea_asiento!(event_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce', origen_id: dispatch.id,
        detail_type: 'DetalleConduce', detail_id: dispatch.id, role: 'costo_ventas', side: :valor_debito, account_id: cogs.id, amount: dispatch_gl)
    when 'al_facturar_directo'
      raise Error, 'El snapshot directo no conserva inventario como contrapartida histórica.' unless
        asignacion_factura.cuenta_contable_contrapartida_id.to_s == inventory.id.to_s && asignacion_factura.cuenta_contable_transitoria_id.nil?
      historical_lines[:inventario] = validar_linea_asiento!(event_key: 'factura_venta_costo_conduce_independiente_directo', origen_type: 'AsignacionConduceFactura', origen_id: asignacion_factura.id,
        detail_type: nil, detail_id: nil, role: 'inventario', side: :valor_credito, account_id: inventory.id, amount: amount)
      historical_lines[:costo_ventas] = validar_linea_asiento!(event_key: 'factura_venta_costo_conduce_independiente_directo', origen_type: 'AsignacionConduceFactura', origen_id: asignacion_factura.id,
        detail_type: nil, detail_id: nil, role: 'costo_ventas', side: :valor_debito, account_id: cogs.id, amount: amount)
    when 'al_facturar_diferido'
      transit_id = asignacion_factura.cuenta_contable_transitoria_id
      raise Error, 'La asignación diferida no conserva cuentas de inventario/transitoria coherentes.' unless
        transit_id.present? && asignacion_factura.cuenta_contable_contrapartida_id.to_s == transit_id.to_s
      deferred_amount = monto_diferido_historico!(dispatch: dispatch, transit_id: transit_id, inventory_id: inventory.id)
      validar_linea_asiento!(event_key: 'factura_venta_costo_conduce_independiente', origen_type: 'AsignacionConduceFactura', origen_id: asignacion_factura.id,
        detail_type: nil, detail_id: nil, role: 'mercancia_entregada_no_facturada', side: :valor_credito, account_id: transit_id, amount: amount)
      historical_lines[:costo_ventas] = validar_linea_asiento!(event_key: 'factura_venta_costo_conduce_independiente', origen_type: 'AsignacionConduceFactura', origen_id: asignacion_factura.id,
        detail_type: nil, detail_id: nil, role: 'costo_ventas', side: :valor_debito, account_id: cogs.id, amount: amount)
      historical_lines[:inventario] = validar_linea_asiento!(event_key: 'conduce_independiente_costo_diferido', origen_type: 'DetalleConduce', origen_id: dispatch.id,
        detail_type: 'DetalleConduce', detail_id: dispatch.id, role: 'inventario', side: :valor_credito, account_id: inventory.id,
        amount: deferred_amount)
      raise Error, 'El despacho diferido debe conservar importe positivo.' unless deferred_amount.positive?
    end
    { modo_cogs: mode, cuenta_contable_inventario_id: inventory.id,
      cuenta_contable_costo_ventas_id: cogs.id, valor_funcional: amount, lineas_historicas: historical_lines }
  end

  def self.validar_linea_asiento!(event_key:, origen_type:, origen_id:, detail_type:, detail_id:, role:, side:, account_id:, amount:)
    event = ContabilizacionAutomatica.find_by(evento_key: event_key, origen_type: origen_type, origen_id: origen_id,
      revision: 1, estado: 'procesada')
    journal = event&.cabeza_asiento_contable
    raise Error, "No existe un asiento histórico activo y validado para #{event_key}." unless
      event&.procesada_historicamente? && journal&.persisted? && journal.estado && journal.is_validated
    lines = journal.detalles_asientos_contables.where(rol_contable: role).to_a
    if detail_type.present?
      lines.select! { |line| line.origen_detalle_type == detail_type && line.origen_detalle_id == detail_id }
    else
      lines.select! { |line| line.origen_detalle_type.blank? && line.origen_detalle_id.nil? }
    end
    unless lines.one? && lines.first.public_send(side).to_d == amount.to_d && lines.first.cuenta_contable_auxiliar_id.to_s == account_id.to_s
      raise Error, "El asiento histórico #{event_key} no coincide con la cuenta/importe de #{role}."
    end
    lines.first
  end

  def self.monto_diferido_historico!(dispatch:, transit_id:, inventory_id:)
    event = ContabilizacionAutomatica.find_by(evento_key: 'conduce_independiente_costo_diferido',
      origen_type: 'DetalleConduce', origen_id: dispatch.id, revision: 1, estado: 'procesada')
    journal = event&.cabeza_asiento_contable
    raise Error, 'El despacho no conserva un asiento diferido histórico activo y validado.' unless
      event&.procesada_historicamente? && journal&.persisted? && journal.estado && journal.is_validated
    debits = journal.detalles_asientos_contables.where(rol_contable: 'mercancia_entregada_no_facturada',
      origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id).to_a
    credits = journal.detalles_asientos_contables.where(rol_contable: 'inventario',
      origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id).to_a
    amount = debits.one? ? debits.first.valor_debito.to_d : BigDecimal('0')
    wac = MovimientoInventarioValorizado.where(origen_type: 'CabeceraConduce', origen_id: dispatch.cabecera_conduce_id,
      origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id, articulo_id: dispatch.articulo_id,
      tipo: 'venta', direccion: 'salida', reversa_de_id: nil).to_a.reject { |movimiento| movimiento.reverso.present? }
    unless amount.positive? && amount == amount.round(6, BigDecimal::ROUND_HALF_UP) && debits.first.valor_credito.nil? &&
        credits.one? && credits.first.valor_credito.to_d == amount && credits.first.valor_debito.nil? &&
        debits.first.cuenta_contable_auxiliar_id.to_s == transit_id.to_s && credits.first.cuenta_contable_auxiliar_id.to_s == inventory_id.to_s &&
        wac.one? && wac.first.valor_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP) == amount
      raise Error, 'El asiento diferido no conserva débito transitorio/crédito inventario únicos y balanceados.'
    end
    amount
  end

  def self.despachos_disponibles_para_detalle_factura(detalle_factura_id)
    response = Response.new
    detalle_id = Integer(detalle_factura_id.to_s, 10)
    detalle_factura = DetalleFactura.includes(:cabecera_factura).find_by(id: detalle_id)
    unless detalle_factura
      response.add_msg('No se encontró el detalle de factura solicitado.')
      response.set_status(HTTP_STATUS_CODE[:not_found])
      return response
    end

    factura = detalle_factura.cabecera_factura
    unless factura&.estado? && factura.tipo.to_s.downcase == 'venta'
      response.add_msg('La factura solicitada no está activa o no es una venta.')
      response.set_status(HTTP_STATUS_CODE[:conflict])
      return response
    end

    if factura.is_adelantada?
      unless factura.evento_salida_factura_adelantada == 'al_conducir'
        response.add_msg('La factura adelantada no usa la política al conducir.')
        response.set_status(HTTP_STATUS_CODE[:conflict])
        return response
      end

      dispatches = DetalleConduce.joins(:cabecera_conduce)
        .where(
          detalle_factura_id: detalle_factura.id,
          evento_salida_factura_adelantada: 'al_conducir',
          cabecera_conduces: { estado: true }
        )
        .includes(:cabecera_conduce)
        .order('cabecera_conduces.fecha_equivalente ASC, cabecera_conduces.id ASC, detalle_conduces.id ASC')
        .to_a
      reserved = cantidades_activas_por_despacho(dispatches.map(&:id))
      rows = dispatches.map do |dispatch|
        dispatched = decimal!(dispatch.cantidad_en_unidades, 'cantidad despachada')
        returned = reserved[dispatch.id]
        available = dispatched - returned
        if available.negative?
          response.add_msg("Las devoluciones asignadas al despacho ##{dispatch.id} superan la cantidad despachada; requiere revisión.")
          response.set_status(HTTP_STATUS_CODE[:conflict])
          return response
        end

        fila_despacho(dispatch, dispatched, returned, available)
      end
    else
      # Normal invoices are eligible only when their complete M:N source set and
      # accounting snapshots are verifiable. No assignments means this invoice
      # simply has no dispatch choices; excluded invoices with assignments fail closed.
      unless factura_normal_tiene_despachos!(detalle_factura)
        response.set_data([])
        return response
      end

      assignments = AsignacionConduceFactura.where(detalle_factura_id: detalle_factura.id)
        .includes(detalle_conduce: :cabecera_conduce)
        .order(:detalle_conduce_id, :id)
        .to_a
      reserved = cantidades_activas_por_asignacion(assignments.map(&:id))
      reserved_dispatch = cantidades_activas_por_despacho(assignments.map(&:detalle_conduce_id).uniq)
      rows = assignments.map do |assignment|
        dispatch = assignment.detalle_conduce
        assigned = decimal!(assignment.cantidad_base, 'cantidad asignada a factura')
        returned = reserved[assignment.id]
        available_for_assignment = assigned - returned
        available_for_dispatch = decimal!(dispatch.cantidad_en_unidades, 'cantidad despachada') - reserved_dispatch[dispatch.id]
        available = [available_for_assignment, available_for_dispatch].min
        if available.negative?
          response.add_msg("Las devoluciones asignadas al tramo de factura ##{assignment.id} superan su cantidad asignada; requiere revisión.")
          response.set_status(HTTP_STATUS_CODE[:conflict])
          return response
        end

        fila_despacho(dispatch, assigned, returned, available).merge(asignacion_conduce_factura_id: assignment.id)
      end
    end
    response.set_data(rows)
    response
  rescue Error => error
    response = Response.new
    response.add_msg(error.message)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  rescue ArgumentError, TypeError
    response = Response.new
    response.add_msg('El ID del detalle de factura no es válido.')
    response.set_status(HTTP_STATUS_CODE[:bad_request])
    response
  end

  # Persist the complete allocation for one credit-note line while holding the
  # inventory lock. Callers must keep this inside the note's transaction.
  def self.factura_normal_tiene_despachos!(detalle_factura)
    invoice = detalle_factura&.cabecera_factura
    return false unless invoice&.persisted? && !invoice.is_adelantada?

    assignments = AsignacionConduceFactura.where(detalle_factura_id: detalle_factura.id)
      .includes(:detalle_conduce).order(:detalle_conduce_id).lock.to_a
    return false if assignments.empty?
    unless invoice.estado? && invoice.tipo.to_s.downcase == 'venta' && invoice.is_external != true && invoice.condicion.to_s.casecmp('Crédito').zero? &&
        !invoice.is_nota? && invoice.pre_factura.blank? && invoice.serie.to_s != SerieFactura.electronica.to_s && invoice.pagada != true && invoice.detalle_recibos.none?
      raise Error, 'Las notas por despacho independiente solo están disponibles para facturas normales no externas de venta a crédito sin cobros aplicados.'
    end

    total = BigDecimal('0')
    assignments.each do |assignment|
      dispatch = assignment.detalle_conduce
      unless dispatch && Inventario::ConducesIndependientesDisponibles.identidad_coincide?(
        detalle_factura: detalle_factura, detalle_conduce: dispatch
      )
        raise Error, 'La factura contiene una asignación a un despacho cuya identidad no es verificable.'
      end
      validar_snapshot_factura!(dispatch: dispatch, asignacion_factura: assignment)
      total += decimal!(assignment.cantidad_base, 'cantidad facturada desde despacho')
    end
    unless total == decimal!(detalle_factura.cantidad_en_unidades, 'cantidad de factura')
      raise Error, 'La línea de factura no está cubierta exactamente por sus asignaciones a despachos; requiere revisión.'
    end
    true
  end

  def self.persistir_lote!(detalle_factura_nota:, asignaciones:)
    raise Error, 'La línea de nota debe estar guardada antes de asignar despachos.' unless detalle_factura_nota&.persisted?
    raise Error, 'Debe indicar una lista de despachos para la devolución.' unless asignaciones.is_a?(Array) && asignaciones.any?
    raise Error, 'La devolución excede la cantidad máxima de despachos asignables.' if asignaciones.length > MAX_ASIGNACIONES

    transaction do
      Inventario::Ledger.lock!
      line = DetalleFacturaNota.lock.find(detalle_factura_nota.id)
      application = FacturaAplicada.lock.find(line.factura_aplicada_id)
      note = Nota.lock.find(application.nota_id)
      invoice_line = DetalleFactura.lock.find(line.detalle_factura_id)
      invoice = CabeceraFactura.lock.find(invoice_line.cabecera_factura_id)
      validar_factura_y_nota!(line: line, application: application, note: note, invoice_line: invoice_line, invoice: invoice)
      raise Error, 'La línea de nota ya tiene una asignación de despachos.' if exists?(detalle_factura_nota_id: line.id)

      normalized = normalizar_payload!(asignaciones)
      dispatch_ids = normalized.map { |row| row[:detalle_conduce_id] }
      dispatches = DetalleConduce.where(id: dispatch_ids).order(:id).lock.to_a
      raise Error, 'Uno o más despachos ya no existen.' unless dispatches.map(&:id) == dispatch_ids.sort

      dispatches_by_id = dispatches.index_by(&:id)
      asignaciones_factura = AsignacionConduceFactura.where(
        detalle_factura_id: invoice_line.id, detalle_conduce_id: dispatches_by_id.keys
      ).order(:detalle_conduce_id).lock.to_a.index_by(&:detalle_conduce_id)
      created = normalized.map do |row|
        dispatch = dispatches_by_id.fetch(row[:detalle_conduce_id])
        factura_normal = !invoice.is_adelantada?
        asignacion_factura = asignaciones_factura[dispatch.id]
        if factura_normal && asignacion_factura.nil?
          raise Error, 'No se encontró la asignación M:N exacta entre la línea de factura y el despacho.'
        end
        if factura_normal
          unless Inventario::ConducesIndependientesDisponibles.politica_cogs_habilitada?(dispatch)
            raise Error, 'El despacho no conserva una política/snapshot permitido; al_facturar permanece bloqueado hasta completar su gate.'
          end
        end
        snapshots = snapshot_cuentas_despacho!(dispatch: dispatch,
          asignacion_factura: factura_normal ? asignacion_factura : nil)
        allocation = new({
          detalle_factura_nota: line,
          detalle_conduce: dispatch,
          cantidad_base: row[:cantidad_base],
          asignacion_conduce_factura: factura_normal ? asignacion_factura : nil,
          snapshot_contable_estado: 'pendiente'
        }.merge(snapshots))
        raise Error, allocation.errors.full_messages.join(' ') unless allocation.valid?

        allocation
      end

      total_asignado = normalized.sum { |row| row[:cantidad_base] }
      unless total_asignado == decimal!(line.cantidad_en_unidades, 'cantidad de la nota')
        raise Error, 'La suma de los despachos debe coincidir exactamente con las unidades de la línea de la nota.'
      end

      cantidades_previas = cantidades_activas_por_despacho(dispatches_by_id.keys)
      cantidades_previas_por_asignacion = cantidades_activas_por_asignacion(asignaciones_factura.values.map(&:id))
      created.each do |allocation|
        cantidad_despachada = decimal!(allocation.detalle_conduce.cantidad_en_unidades, 'cantidad despachada')
        asignacion_factura = asignaciones_factura[allocation.detalle_conduce_id]
        if asignacion_factura
          disponible_despacho = cantidad_despachada - cantidades_previas[allocation.detalle_conduce_id]
          disponible_asignacion = asignacion_factura.cantidad_base.to_d - cantidades_previas_por_asignacion[asignacion_factura.id]
          disponible = [disponible_despacho, disponible_asignacion].min
        elsif allocation.detalle_conduce.detalle_factura_id.nil?
          raise Error, 'El despacho independiente no está asignado de forma verificable a esta línea de factura.'
        else
          disponible = cantidad_despachada - cantidades_previas[allocation.detalle_conduce_id]
        end
        if allocation.cantidad_base.to_d > disponible
          raise Error, "La cantidad asignada supera las unidades aún disponibles del despacho ##{allocation.detalle_conduce_id}."
        end
        cantidades_previas[allocation.detalle_conduce_id] += allocation.cantidad_base.to_d
        cantidades_previas_por_asignacion[asignacion_factura.id] += allocation.cantidad_base.to_d if asignacion_factura
      end

      created.each(&:save!)
      created
    end
  rescue ActiveRecord::RecordInvalid => error
    raise Error, error.record.errors.full_messages.join(' ')
  end

  private

  def self.normalizar_payload!(rows)
    normalized = rows.map do |row|
      raise Error, 'Cada asignación debe incluir únicamente el detalle del conduce y la cantidad.' unless row.respond_to?(:key?)
      keys = row.respond_to?(:to_unsafe_h) ? row.to_unsafe_h.keys.map(&:to_s) : row.keys.map(&:to_s)
      allowed = %w[detalle_conduce_id cantidad_base]
      raise Error, 'El payload de asignación contiene campos no permitidos.' unless (keys - allowed).empty? && (allowed - keys).empty?

      values = (row.respond_to?(:to_unsafe_h) ? row.to_unsafe_h : row).with_indifferent_access
      id = Integer(values[:detalle_conduce_id].to_s, 10)
      quantity = decimal!(values[:cantidad_base], 'cantidad asignada')
      persisted_quantity = quantity.round(12, BigDecimal::ROUND_HALF_UP)
      raise Error, 'La cantidad asignada no puede tener más de 12 decimales.' unless persisted_quantity == quantity

      quantity = persisted_quantity
      raise Error, 'La cantidad asignada debe ser positiva.' unless quantity.positive?

      { detalle_conduce_id: id, cantidad_base: quantity }
    rescue ArgumentError, TypeError
      raise Error, 'El ID del despacho o la cantidad asignada no es válido.'
    end
    ids = normalized.map { |row| row[:detalle_conduce_id] }
    raise Error, 'No se puede asignar el mismo despacho más de una vez a una línea de nota.' unless ids.uniq.length == ids.length

    normalized.sort_by { |row| row[:detalle_conduce_id] }
  end

  def self.validar_factura_y_nota!(line:, application:, note:, invoice_line:, invoice:)
    credit_note_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i)
    unless credit_note_types.include?(note.tipo_factura_id.to_i) &&
        credit_note_types.include?(application.tipo_factura_id.to_i) &&
        application.tipo_factura_id.to_i == note.tipo_factura_id.to_i
      raise Error, 'Las asignaciones por despacho solo corresponden a notas de crédito.'
    end
    factura_adelantada_al_conducir = invoice.is_adelantada? && invoice.evento_salida_factura_adelantada == 'al_conducir'
    factura_normal_con_asignaciones = !invoice.is_adelantada? && note.tipo_factura_id.to_i == TiposNotasId.credito.to_i &&
      note.serie.to_s != SerieFactura.electronica.to_s && factura_normal_tiene_despachos!(invoice_line)
    unless application.cabecera_factura_id == invoice.id && invoice_line.cabecera_factura_id == invoice.id &&
        (factura_adelantada_al_conducir || factura_normal_con_asignaciones) &&
        invoice.estado? && line.articulo_id == invoice_line.articulo_id
      raise Error, 'La línea debe aplicarse a una factura al conducir con relación de despachos verificable.'
    end
    unless Nota.credit_note_allocation_write_allowed?(note)
      raise Error, 'Solo se pueden crear asignaciones en una nota de crédito normal activa o una nota electrónica en estado preparado.'
    end
  end

  def self.cantidades_activas_por_despacho(dispatch_ids)
    credit_note_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
    allocations = joins(detalle_factura_nota: { factura_aplicada: :nota })
      .where(detalle_conduce_id: dispatch_ids, notas: { tipo_factura_id: credit_note_types })
      .where('(notas.estado = TRUE OR notas.id IN (?))', Nota.credit_note_pending_ids)
      .order(:id).lock.to_a
    allocations.each_with_object(Hash.new { |hash, key| hash[key] = BigDecimal('0') }) do |allocation, totals|
      totals[allocation.detalle_conduce_id] += decimal!(allocation.cantidad_base, 'cantidad asignada previamente')
    end
  end

  def self.cantidades_activas_por_asignacion(asignacion_ids)
    credit_note_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
    allocations = joins(detalle_factura_nota: { factura_aplicada: :nota })
      .where(asignacion_conduce_factura_id: asignacion_ids, notas: { tipo_factura_id: credit_note_types })
      .where('(notas.estado = TRUE OR notas.id IN (?))', Nota.credit_note_pending_ids)
      .order(:id).lock.to_a
    allocations.each_with_object(Hash.new { |hash, key| hash[key] = BigDecimal('0') }) do |allocation, totals|
      totals[allocation.asignacion_conduce_factura_id] += decimal!(allocation.cantidad_base, 'cantidad asignada previamente')
    end
  end

  def self.fila_despacho(dispatch, dispatched, reserved, available)
    {
      detalle_conduce_id: dispatch.id,
      conduce_id: dispatch.cabecera_conduce_id,
      numero_conduce: dispatch.cabecera_conduce.numero_conduce,
      fecha_conduce: dispatch.cabecera_conduce.fecha_equivalente,
      cantidad_despachada_base: dispatched,
      cantidad_reservada_base: reserved,
      cantidad_disponible_base: available
    }
  end

  def self.decimal!(value, label)
    amount = BigDecimal(value.to_s)
    raise Error, "La #{label} debe ser un número decimal finito." unless amount.finite?

    amount
  rescue ArgumentError, TypeError, FloatDomainError
    raise Error, "La #{label} debe ser un número decimal válido."
  end

  def despacho_coincide_con_detalle_facturado
    if detalle_factura_nota.nil?
      errors.add(:detalle_factura_nota, 'debe estar presente.')
      return
    end
    if detalle_conduce.nil?
      errors.add(:detalle_conduce, 'debe estar presente.')
      return
    end

    factura_linea = detalle_factura_nota.detalle_factura
    conduce_factura_linea = detalle_conduce.detalle_factura
    nota = detalle_factura_nota.factura_aplicada&.nota
    nota_tipo_id = nota&.tipo_factura_id&.to_i
    aplicacion = detalle_factura_nota.factura_aplicada
    aplicacion_tipo_id = aplicacion&.tipo_factura_id&.to_i
    tipos_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.map(&:to_i)
    factura = factura_linea&.cabecera_factura
    despacho_adelantado = factura&.is_adelantada? && factura.evento_salida_factura_adelantada == 'al_conducir' &&
      conduce_factura_linea&.id == factura_linea&.id && detalle_conduce.evento_salida_factura_adelantada == 'al_conducir'
    despacho_independiente_facturado = factura.present? && !factura.is_adelantada? &&
      nota_tipo_id == TiposNotasId.credito.to_i &&
      self.class.factura_normal_tiene_despachos!(factura_linea) &&
      AsignacionConduceFactura.exists?(detalle_factura_id: factura_linea.id, detalle_conduce_id: detalle_conduce.id) &&
      conduce_factura_linea.nil? && detalle_conduce.detalle_factura_id.nil? && detalle_conduce.evento_salida_factura_adelantada.blank?
    coincide = factura_linea.present? && (conduce_factura_linea.present? || despacho_independiente_facturado) &&
      (!conduce_factura_linea.present? || factura_linea.id == conduce_factura_linea.id) &&
      aplicacion.present? && aplicacion.cabecera_factura_id == factura_linea.cabecera_factura_id &&
      tipos_credito.include?(nota_tipo_id) && tipos_credito.include?(aplicacion_tipo_id) &&
      nota_tipo_id == aplicacion_tipo_id &&
      Nota.credit_note_allocation_write_allowed?(nota) &&
      factura_linea.articulo_id == detalle_factura_nota.articulo_id &&
      detalle_conduce.articulo_id == detalle_factura_nota.articulo_id &&
      (despacho_adelantado || nota&.serie.to_s != SerieFactura.electronica.to_s) &&
      factura&.estado? &&
      detalle_conduce.cabecera_conduce&.estado? &&
      (despacho_adelantado || despacho_independiente_facturado)
    return if coincide

    errors.add(:detalle_conduce, 'debe pertenecer a un despacho activo y asignado de forma verificable a la línea de factura.')
  end

  def snapshot_contable_coherente
    fields = %w[modo_cogs valor_wac_devuelto valor_funcional_cogs_devuelto cuenta_contable_contrapartida_id cuenta_contable_costo_ventas_id]
    if snapshot_contable_estado.nil?
      errors.add(:snapshot_contable_estado, 'no puede mezclarse con campos de snapshot nuevos.') if fields.any? { |field| public_send(field).present? }
      errors.add(:asignacion_conduce_factura, 'debe quedar vacía en asignaciones legacy.') if asignacion_conduce_factura_id.present?
      return
    end

    unless ESTADOS_SNAPSHOT_CONTABLE.include?(snapshot_contable_estado) && MODOS_COGS_SNAPSHOT.include?(modo_cogs)
      errors.add(:base, 'El estado o modo del snapshot contable no está soportado.')
      return
    end
    if asignacion_conduce_factura_id.present?
      invoice_line = detalle_factura_nota&.detalle_factura
      unless asignacion_conduce_factura&.detalle_conduce_id == detalle_conduce_id &&
          asignacion_conduce_factura&.detalle_factura_id == invoice_line&.id && asignacion_conduce_factura&.modo_cogs == modo_cogs
        errors.add(:asignacion_conduce_factura, 'debe corresponder a la línea de factura y al despacho asignado.')
      end
    elsif detalle_factura_nota&.detalle_factura&.cabecera_factura&.is_adelantada? != true
      errors.add(:asignacion_conduce_factura, 'es obligatoria para facturas normales con despachos independientes.')
    end

    if snapshot_contable_estado == 'pendiente'
      if valor_wac_devuelto.present? || valor_funcional_cogs_devuelto.present?
        errors.add(:base, 'Un snapshot pendiente no puede conservar importes capturados.')
      end
      if %w[al_conducir al_facturar_diferido al_facturar_directo].include?(modo_cogs) &&
          (cuenta_contable_contrapartida_id.blank? || cuenta_contable_costo_ventas_id.blank?)
        errors.add(:base, 'El modo contable pendiente requiere las cuentas históricas de inventario y COGS.')
      elsif modo_cogs == 'sin_contabilidad' && (cuenta_contable_contrapartida_id.present? || cuenta_contable_costo_ventas_id.present?)
        errors.add(:base, 'El modo sin_contabilidad no puede conservar cuentas de posting.')
      end
      return
    end

    unless valor_wac_devuelto.to_d.positive? && valor_wac_devuelto.to_d == valor_wac_devuelto.to_d.round(8, BigDecimal::ROUND_HALF_UP)
      errors.add(:valor_wac_devuelto, 'debe ser positivo y conservar ocho decimales.')
    end
    if %w[al_conducir al_facturar_diferido al_facturar_directo].include?(modo_cogs)
      unless valor_funcional_cogs_devuelto.to_d.positive? && valor_funcional_cogs_devuelto.to_d == valor_funcional_cogs_devuelto.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
          cuenta_contable_contrapartida_id.present? && cuenta_contable_costo_ventas_id.present?
        errors.add(:base, 'El snapshot contable requiere costo GL positivo a seis decimales y sus cuentas históricas.')
      end
    elsif valor_funcional_cogs_devuelto.to_d != 0 || cuenta_contable_contrapartida_id.present? || cuenta_contable_costo_ventas_id.present?
      errors.add(:base, 'El snapshot sin_contabilidad requiere costo GL cero y no admite cuentas contables.')
    end
  end

  def sellado_inicial_en_progreso?
    @sellado_inicial_en_progreso == true && attribute_in_database(:snapshot_contable_estado) == 'pendiente' &&
      snapshot_contable_estado == 'capturado' && (changes_to_save.keys - %w[snapshot_contable_estado valor_wac_devuelto valor_funcional_cogs_devuelto updated_at]).empty?
  end

  def decimal_snapshot!(value, scale, label)
    amount = BigDecimal(value.to_s)
    raise Error, "El #{label} debe ser finito." unless amount.finite?
    rounded = amount.round(scale, BigDecimal::ROUND_HALF_UP)
    raise Error, "El #{label} excede la precisión de #{scale} decimales." unless amount == rounded

    rounded
  rescue ArgumentError, TypeError, FloatDomainError
    raise Error, "El #{label} no es válido."
  end

  def valor_gl_acumulado!(valor_wac)
    if asignacion_conduce_factura_id.present?
      source = AsignacionConduceFactura.lock.find_by(id: asignacion_conduce_factura_id)
      snapshot = self.class.validar_snapshot_factura!(dispatch: detalle_conduce, asignacion_factura: source)
      raise Error, 'No se calcula GL para una asignación sin_contabilidad.' if snapshot.fetch(:modo_cogs) == 'sin_contabilidad'

      previos = self.class.joins(detalle_factura_nota: { factura_aplicada: :nota })
        .where(asignacion_conduce_factura_id: source.id)
        .where('(notas.estado = TRUE OR notas.id IN (?))', Nota.credit_note_pending_ids)
        .where.not(id: id).order(:id).lock.to_a
      if previos.any? { |row| row.snapshot_contable_estado != 'capturado' }
        raise Error, 'Existe una devolución anterior de esta asignación sin snapshot GL verificable.'
      end
      unless previos.all? { |row| row.modo_cogs == modo_cogs && row.cuenta_contable_costo_ventas_id == cuenta_contable_costo_ventas_id &&
          row.cuenta_contable_contrapartida_id == cuenta_contable_contrapartida_id }
        raise Error, 'Las devoluciones anteriores no conservan el mismo modo y cuentas históricas de factura.'
      end

      cantidad_previa = previos.sum { |row| row.cantidad_base.to_d }
      cantidad_total = cantidad_previa + cantidad_base.to_d
      cantidad_origen = self.class.decimal!(source.cantidad_base, 'cantidad de la asignación facturada')
      raise Error, 'Las devoluciones acumuladas superan la cantidad facturada desde el despacho.' if cantidad_total > cantidad_origen
      gl_previo = previos.sum { |row| row.valor_funcional_cogs_devuelto.to_d }
      gl_total = self.class.decimal!(snapshot.fetch(:valor_funcional), 'importe GL histórico asignado')
      objetivo = cantidad_total == cantidad_origen ? gl_total :
        (gl_total * cantidad_total / cantidad_origen).round(6, BigDecimal::ROUND_HALF_UP)
      tramo = objetivo - gl_previo
      raise Error, 'El tramo GL de la devolución debe ser positivo y exacto a seis decimales.' unless
        tramo.positive? && tramo == tramo.round(6, BigDecimal::ROUND_HALF_UP)
      return tramo
    end

    previos = self.class.joins(detalle_factura_nota: { factura_aplicada: :nota })
      .where(detalle_conduce_id: detalle_conduce_id)
      .where('(notas.estado = TRUE OR notas.id IN (?))', Nota.credit_note_pending_ids)
      .where.not(id: id).order(:id).lock.to_a
    if previos.any? { |row| row.snapshot_contable_estado != 'capturado' }
      raise Error, 'Existe una devolución anterior sin snapshot contable verificable; no se puede calcular el residuo acumulado con seguridad.'
    end
    unless previos.all? { |row| row.modo_cogs == modo_cogs }
      raise Error, 'Las devoluciones anteriores del despacho no conservan snapshots COGS compatibles.'
    end

    acumulado_wac = previos.sum { |row| row.valor_wac_devuelto.to_d } + valor_wac
    acumulado_gl = previos.sum { |row| row.valor_funcional_cogs_devuelto.to_d }
    acumulado_wac.round(6, BigDecimal::ROUND_HALF_UP) - acumulado_gl
  end

  def bloquear_mutacion
    errors.add(:base, 'La asignación de una nota de crédito a un despacho es inmutable; debe conservarse la trazabilidad del documento.')
    throw(:abort)
  end
end
