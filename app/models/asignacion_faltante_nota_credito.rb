require 'bigdecimal'

class AsignacionFaltanteNotaCredito < ApplicationRecord
  self.table_name = 'asignaciones_faltantes_notas_credito'

  TIPOS = %w[asignacion reversa].freeze
  SEGMENTOS = %w[cubierto_wac pendiente_no_entregado regularizado].freeze
  ASIGNACION_REGULARIZADA_HABILITADA = Inventario::PoliticaFaltantes::HABILITADA
  CONTEXTO_OPERATIVO_KEY = :asignacion_faltante_nota_credito_regularizada_interno
  LOCK_GLOBAL_KEY = :asignacion_faltante_nota_credito_regularizada_lock
  EVENTO_FISICO_REGULARIZADO = 'asignacion_faltante_regularizada'.freeze
  TIPO_WAC_REGULARIZADO = 'asignacion_faltante_regularizada'.freeze

  belongs_to :nota
  belongs_to :detalle_factura_nota
  belongs_to :faltante_inventario_valorizado
  belongs_to :asignacion_regularizacion_faltante, optional: true
  belongs_to :reversa_de, class_name: 'AsignacionFaltanteNotaCredito', optional: true
  belongs_to :movimiento_fisico, class_name: 'MovimientosInventario', optional: true
  belongs_to :movimiento_wac, class_name: 'MovimientoInventarioValorizado', optional: true
  belongs_to :cuenta_contable_inventario, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_costo_ventas, class_name: 'CuentaContable', optional: true
  belongs_to :user

  has_one :reversa, class_name: 'AsignacionFaltanteNotaCredito', foreign_key: :reversa_de_id,
    dependent: :restrict_with_error
  has_one :reversion_regularizacion_parcial, class_name: 'ReversionAsignacionRegularizacionFaltante',
    dependent: :restrict_with_error

  validates :fecha_efectiva, :tipo, :segmento, :cantidad_base, :valor_wac_snapshot,
    :valor_funcional_cogs_snapshot, :request_key, :request_fingerprint, :estado, presence: true
  validates :tipo, inclusion: { in: TIPOS }
  validates :segmento, inclusion: { in: SEGMENTOS }
  validates :estado, inclusion: { in: %w[pendiente sellada] }
  validates :request_key, uniqueness: true
  validates :cantidad_base, numericality: { greater_than: 0 }
  validates :valor_wac_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional_cogs_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :contabilidad_habilitada_snapshot, inclusion: { in: [true, false] }
  validate :identidad_de_nota_y_faltante
  validate :tramo_y_capacidad_coherentes
  validate :movimientos_y_cuentas_coherentes
  validate :reversa_exacta, if: -> { tipo == 'reversa' }
  validate :asignacion_regularizada_permitida
  validate :dimensiones_contables_historicas_coherentes
  validate :gate_operativo_regularizado, if: -> { segmento == 'regularizado' && estado == 'pendiente' }
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion
  before_validation :default_estado

  private

  def identidad_de_nota_y_faltante
    return unless nota && detalle_factura_nota && faltante_inventario_valorizado

    invoice_detail = detalle_factura_nota.detalle_factura
    invoice = invoice_detail&.cabecera_factura
    faltante = faltante_inventario_valorizado
    estado_nota_valido = nota.estado? || (tipo == 'reversa' && nota.anulada_at.present?)
    consistente = [TiposNotasId.credito].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i) &&
      estado_nota_valido && detalle_factura_nota.factura_aplicada&.nota_id == nota.id &&
      invoice_detail&.persisted? && invoice&.tipo.to_s.casecmp('venta').zero? &&
      invoice_detail.id == faltante.origen_detalle_id && faltante.origen_type == 'CabeceraFactura' &&
      faltante.origen_id == invoice.id && detalle_factura_nota.detalle_factura_id == invoice_detail.id &&
      detalle_factura_nota.articulo_id == faltante.articulo_id && invoice_detail.articulo_id == faltante.articulo_id &&
      nota.serie.to_s != SerieFactura.electronica.to_s
    consistente &&= contabilidad_habilitada_snapshot == faltante.contabilidad_habilitada_snapshot
    errors.add(:base, 'La asignación solo puede pertenecer a una nota normal activa y a su factura/línea de venta con faltante exacto.') unless consistente
    fecha_valida = if tipo == 'reversa'
      reversa_de.present? && fecha_efectiva&.to_date >= reversa_de.fecha_efectiva&.to_date
    else
      fecha_efectiva&.to_date == nota.fecha_equivalente&.to_date
    end
    errors.add(:fecha_efectiva, 'debe coincidir con la fecha efectiva de la nota o ser posterior para una reversa.') unless fecha_valida
  end

  def tramo_y_capacidad_coherentes
    return unless faltante_inventario_valorizado&.persisted? && cantidad_base.present?

    if tipo == 'reversa'
      original = reversa_de
      consistente = original&.persisted? && original.tipo == 'asignacion' &&
        original.nota_id == nota_id && original.detalle_factura_nota_id == detalle_factura_nota_id &&
        original.faltante_inventario_valorizado_id == faltante_inventario_valorizado_id &&
        original.segmento == segmento && original.asignacion_regularizacion_faltante_id == asignacion_regularizacion_faltante_id &&
        original.cantidad_base.to_d == cantidad_base.to_d && original.valor_wac_snapshot.to_d == valor_wac_snapshot.to_d &&
        original.valor_funcional_cogs_snapshot.to_d == valor_funcional_cogs_snapshot.to_d &&
        original.cuenta_contable_inventario_id == cuenta_contable_inventario_id &&
        original.cuenta_contable_costo_ventas_id == cuenta_contable_costo_ventas_id &&
        original.contabilidad_habilitada_snapshot == contabilidad_habilitada_snapshot &&
        original.movimiento_fisico&.id == movimiento_fisico&.reversa_de_id &&
        (original.movimiento_wac.nil? ? movimiento_wac.nil? : original.movimiento_wac.id == movimiento_wac&.reversa_de_id)
      errors.add(:reversa_de, 'debe compensar exactamente la asignación, sus movimientos y snapshots originales.') unless consistente
      return
    end

    errors.add(:reversa_de, 'solo se permite en filas de tipo reversa.') if reversa_de_id.present?
    faltante = faltante_inventario_valorizado
    if segmento == 'cubierto_wac'
      errors.add(:asignacion_regularizacion_faltante, 'no aplica al tramo cubierto por WAC original.') if asignacion_regularizacion_faltante_id.present?
      limite = faltante.cantidad_cubierta_fisica_base.to_d
    elsif segmento == 'pendiente_no_entregado'
      errors.add(:asignacion_regularizacion_faltante, 'no aplica al tramo que nunca se entregó.') if asignacion_regularizacion_faltante_id.present?
      regularizaciones = AsignacionRegularizacionFaltante.where(
        faltante_inventario_valorizado_id: faltante.id, tipo: 'regularizacion'
      ).includes(:reversa).to_a.reject(&:reversa).sum { |fila| fila.cantidad_base.to_d }
      limite = faltante.cantidad_faltante_base.to_d - faltante.reversas.sum(:cantidad_faltante_base).to_d - regularizaciones
    else
      asignacion = asignacion_regularizacion_faltante
      limite = asignacion&.cantidad_base.to_d
    end
    previas_scope = self.class.where(tipo: 'asignacion', faltante_inventario_valorizado_id: faltante.id,
      segmento: segmento, asignacion_regularizacion_faltante_id: asignacion_regularizacion_faltante_id)
    previas_scope = previas_scope.where.not(id: id) if id.present?
    previas = 0.to_d
    previas_scope.to_a.each do |fila|
      cantidad_activa = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
      unless cantidad_activa
        errors.add(:base, 'El saldo previo de esta asignación no puede calcularse: tiene una reversa parcial pendiente o inconsistente.')
        return
      end
      previas += cantidad_activa
    end
    errors.add(:cantidad_base, 'supera el saldo disponible de este tramo; las cantidades deben asignarse bajo el lock global de inventario.') if
      previas + cantidad_base.to_d > limite

    validar_cantidad_total_linea
  end

  def validar_cantidad_total_linea
    detalle = detalle_factura_nota
    cantidad_linea = detalle&.cantidad_en_unidades&.to_d
    detalle_origen = detalle&.detalle_factura
    cantidad_origen = detalle_origen&.cantidad_en_unidades&.to_d
    unless cantidad_linea&.positive? && cantidad_origen&.positive?
      errors.add(:detalle_factura_nota, 'debe conservar una cantidad positiva en unidades base.')
      return
    end

    scope = self.class.where(tipo: 'asignacion', detalle_factura_nota_id: detalle.id)
    scope = scope.where.not(id: id) if id.present?
    asignaciones = scope.to_a
    asignado = 0.to_d
    asignaciones.each do |fila|
      next if fila.id == id

      cantidad_activa = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
      unless cantidad_activa
        errors.add(:base, 'La capacidad de la línea no puede calcularse por una reversa parcial pendiente o una reversa total/parcial inconsistente.')
        return
      end
      asignado += cantidad_activa
    end
    if asignado + cantidad_base.to_d > cantidad_linea
      errors.add(:cantidad_base, 'la suma activa de todos los tramos supera las unidades devueltas en esta línea de nota.')
    end
  end

  def movimientos_y_cuentas_coherentes
    return unless segmento && tipo == 'asignacion'

    if segmento == 'regularizado' && estado == 'pendiente'
      consistente = movimiento_fisico_id.nil? && movimiento_wac_id.nil? &&
        costo_unitario_wac_snapshot.to_d.positive? && valor_wac_snapshot.to_d.positive? &&
        movimiento_fisico.nil? && movimiento_wac.nil?
      errors.add(:base, 'La asignación pendiente debe conservar snapshots y esperar sus movimientos físicos/WAC.') unless consistente
      return
    end

    if segmento == 'pendiente_no_entregado'
      consistente = movimiento_fisico_id.nil? && movimiento_wac_id.nil? && valor_wac_snapshot.to_d.zero? &&
        valor_funcional_cogs_snapshot.to_d.zero? && cuenta_contable_inventario_id.nil? && cuenta_contable_costo_ventas_id.nil?
      errors.add(:base, 'El tramo no entregado no puede crear inventario, WAC ni COGS.') unless consistente
      return
    end

    fisico = movimiento_fisico
    wac = movimiento_wac
    nota_detail = detalle_factura_nota
    consistente = fisico&.persisted? && fisico.origen_type == 'Nota' && fisico.origen_id == nota_id &&
      fisico.origen_detalle_type == 'DetalleFacturaNota' && fisico.origen_detalle_id == detalle_factura_nota_id &&
      fisico.articulo_id == faltante_inventario_valorizado.articulo_id &&
      OperadoresMovimiento.return_operador(fisico.accion) == '+' && fisico.cantidad_en_unidades.to_d == cantidad_base.to_d &&
      wac&.persisted? && wac.articulo_id == faltante_inventario_valorizado.articulo_id && wac.direccion == 'entrada' &&
      wac.cantidad_base.to_d == cantidad_base.to_d &&
      wac.valor_funcional.to_d == valor_wac_snapshot.to_d && wac.fecha_efectiva&.to_date == fecha_efectiva.to_date
    if segmento == 'cubierto_wac'
      consistente &&= wac.tipo == 'devolucion_venta' && wac.reversa_de_id.nil? &&
        wac.origen_type == 'Nota' && wac.origen_id == nota_id &&
        wac.origen_detalle_type == 'DetalleFacturaNota' && wac.origen_detalle_id == detalle_factura_nota_id
      original = MovimientoInventarioValorizado.where(origen_type: 'CabeceraFactura', origen_id: nota_detail.detalle_factura&.cabecera_factura_id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: nota_detail.detalle_factura_id,
        articulo_id: nota_detail.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil).order(:id).lock.to_a
      consistente &&= original.one? && wac.movimiento_venta_origen_id == original.first.id
    else
      assignment = asignacion_regularizacion_faltante
      if estado == 'sellada' && wac&.tipo == TIPO_WAC_REGULARIZADO &&
          wac.asignacion_faltante_nota_credito_id == id
        consistente &&= assignment&.tipo == 'regularizacion' &&
          assignment.faltante_inventario_valorizado_id == faltante_inventario_valorizado_id &&
          fisico.asignacion_faltante_nota_credito_id == id && fisico.evento == EVENTO_FISICO_REGULARIZADO &&
          fisico.reversa_de_id.nil? && wac.reversa_de_id.nil? &&
          wac.origen_type == 'Nota' && wac.origen_id == nota_id &&
          wac.origen_detalle_type == 'DetalleFacturaNota' && wac.origen_detalle_id == detalle_factura_nota_id
      else
        consistente &&= assignment&.tipo == 'regularizacion' &&
          assignment.faltante_inventario_valorizado_id == faltante_inventario_valorizado_id &&
          wac.tipo == 'reversa' && wac.reversa_de_id == assignment.movimiento_wac_id &&
          wac.origen_type == assignment.movimiento_wac&.origen_type && wac.origen_id == assignment.movimiento_wac&.origen_id &&
          wac.origen_detalle_type == assignment.movimiento_wac&.origen_detalle_type && wac.origen_detalle_id == assignment.movimiento_wac&.origen_detalle_id &&
          fisico.reversa_de_id == assignment.movimiento_fisico_id
      end
    end
    errors.add(:base, 'El tramo físico/WAC debe coincidir exactamente con su fuente histórica y cantidad asignada.') unless consistente

    if contabilidad_habilitada_snapshot == false
      errors.add(:base, 'Un snapshot sin contabilidad no puede guardar cuentas ni importe COGS.') unless
        valor_funcional_cogs_snapshot.to_d.zero? && cuenta_contable_inventario_id.nil? && cuenta_contable_costo_ventas_id.nil? &&
        (segmento != 'regularizado' || asignacion_regularizacion_faltante&.contabilidad_habilitada_snapshot == false)
    else
      inventory = cuenta_contable_inventario
      cogs = cuenta_contable_costo_ventas
      errors.add(:base, 'El snapshot contable requiere cuentas auxiliares históricas de inventario grupo 1 y COGS grupo 5.') unless
        inventory&.estado? && inventory.is_control == false && inventory.grupo_cuenta&.grupo == 1 &&
        cogs&.estado? && cogs.is_control == false && cogs.grupo_cuenta&.grupo == 5 &&
        valor_funcional_cogs_snapshot.to_d.positive? && valor_funcional_cogs_snapshot.to_d == valor_funcional_cogs_snapshot.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      validar_cogs_cubierto_historico if segmento == 'cubierto_wac' && inventory && cogs
    end
  end

  def validar_cogs_cubierto_historico
    invoice_detail = detalle_factura_nota.detalle_factura
    invoice = invoice_detail&.cabecera_factura
    event = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_costo_ventas',
      origen_type: 'CabeceraFactura', origen_id: invoice&.id, revision: 1, estado: 'procesada')
    journal = event&.cabeza_asiento_contable
    unless event&.procesada_historicamente? && journal&.persisted? && journal.estado && journal.is_validated
      errors.add(:base, 'El tramo cubierto requiere el asiento COGS histórico de la factura activo y validado.')
      return
    end

    cogs_lines = journal.detalles_asientos_contables.where(rol_contable: 'costo_ventas',
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: invoice_detail.id).to_a
    inventory_lines = journal.detalles_asientos_contables.where(rol_contable: 'inventario',
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: invoice_detail.id).to_a
    unless cogs_lines.one? && inventory_lines.one? &&
        cogs_lines.first.valor_debito.to_d.positive? && cogs_lines.first.valor_credito.nil? &&
        inventory_lines.first.valor_credito.to_d == cogs_lines.first.valor_debito.to_d && inventory_lines.first.valor_debito.nil? &&
        cogs_lines.first.cuenta_contable_auxiliar_id == cuenta_contable_costo_ventas_id &&
        inventory_lines.first.cuenta_contable_auxiliar_id == cuenta_contable_inventario_id
      errors.add(:base, 'Las cuentas e importes COGS/inventario deben coincidir con las líneas históricas de la factura.')
      return
    end

    originales = MovimientoInventarioValorizado.where(origen_type: 'CabeceraFactura', origen_id: invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: invoice_detail.id,
      articulo_id: faltante_inventario_valorizado.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil).to_a
    unless originales.one? && originales.first.cantidad_base.to_d.positive?
      errors.add(:base, 'El tramo cubierto requiere una salida WAC original única para prorratear COGS.')
      return
    end

    previas_scope = self.class.joins(:detalle_factura_nota).where(tipo: 'asignacion', segmento: 'cubierto_wac',
      detalles_facturas_notas: { detalle_factura_id: invoice_detail.id })
    previas_scope = previas_scope.where.not(id: id) if id.present?
    previas = previas_scope.includes(:reversa).to_a.reject(&:reversa)
    cantidad_previa = previas.sum { |fila| fila.cantidad_base.to_d }
    gl_previo = previas.sum { |fila| fila.valor_funcional_cogs_snapshot.to_d }
    cantidad_acumulada = cantidad_previa + cantidad_base.to_d
    gl_objetivo = (cogs_lines.first.valor_debito.to_d * cantidad_acumulada /
      originales.first.cantidad_base.to_d).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:valor_funcional_cogs_snapshot, 'debe corresponder al prorrateo acumulado del asiento original con residuo en el último tramo.') unless
      cantidad_acumulada <= originales.first.cantidad_base.to_d && valor_funcional_cogs_snapshot.to_d == gl_objetivo - gl_previo
  end

  def asignacion_regularizada_permitida
    return unless tipo == 'asignacion' && segmento == 'regularizado' && asignacion_regularizacion_faltante

    regularizacion = asignacion_regularizacion_faltante
    consistente = regularizacion&.persisted? && regularizacion.tipo == 'regularizacion' &&
      regularizacion.faltante_inventario_valorizado_id == faltante_inventario_valorizado_id &&
      regularizacion.contabilidad_habilitada_snapshot == contabilidad_habilitada_snapshot &&
      regularizacion.reversa.blank? && regularizacion.fecha_efectiva.to_date <= fecha_efectiva.to_date &&
      cantidad_base.to_d <= regularizacion.cantidad_base.to_d
    unless consistente
      errors.add(:asignacion_regularizacion_faltante, 'debe estar activa y corresponder al faltante seleccionado.')
      return
    end

    previas_scope = self.class.where(tipo: 'asignacion', segmento: 'regularizado',
      asignacion_regularizacion_faltante_id: regularizacion.id)
    previas_scope = previas_scope.where.not(id: id) if id.present?
    previas_activas = previas_scope.includes(:reversa, :reversion_regularizacion_parcial).to_a
    cantidades = previas_activas.to_h do |fila|
      saldo = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
      errors.add(:base, 'Existe una asignación previa pendiente o con reversa inconsistente.') if saldo.nil?
      if saldo && !saldo.zero? && saldo != fila.cantidad_base.to_d
        errors.add(:base, 'Una asignación previa parcialmente revertida requiere prorrateo explícito antes de admitir capacidad nueva.')
      end
      [fila.id, saldo]
    end
    return if errors.any?
    cantidad_previa = cantidades.values.sum(0.to_d)
    cantidad_acumulada = cantidad_previa + cantidad_base.to_d
    errors.add(:cantidad_base, 'supera la capacidad neta de la regularización.') if cantidad_acumulada > regularizacion.cantidad_base.to_d

    if contabilidad_habilitada_snapshot
      if estado == 'pendiente' && !valor_funcional_cogs_snapshot.to_d.positive?
        errors.add(:valor_funcional_cogs_snapshot, 'debe ser positivo para una asignación regularizada con contabilidad activa.')
      end
      gl_previo = previas_activas.sum { |fila| cantidades.fetch(fila.id).positive? ? fila.valor_funcional_cogs_snapshot.to_d : 0.to_d }
      gl_objetivo = (regularizacion.valor_funcional_contable_snapshot.to_d * cantidad_acumulada /
        regularizacion.cantidad_base.to_d).round(6, BigDecimal::ROUND_HALF_UP)
      errors.add(:base, 'El COGS y la cuenta de inventario deben proceder de la asignación de regularización histórica.') unless
        valor_funcional_cogs_snapshot.to_d == gl_objetivo - gl_previo &&
        cuenta_contable_costo_ventas_id == regularizacion.cuenta_contable_costo_ventas_id &&
        cuenta_contable_inventario_id == regularizacion.cuenta_contable_inventario_id
    else
      errors.add(:base, 'El snapshot sin contabilidad debe omitir cuentas e importes COGS.') unless
        valor_funcional_cogs_snapshot.to_d.zero? && cuenta_contable_inventario_id.nil? && cuenta_contable_costo_ventas_id.nil?
    end
  end

  def reversa_exacta
    errors.add(:reversa_de, 'es obligatorio en una fila reversa.') unless reversa_de&.persisted?
  end

  def bloquear_mutacion
    return if sellado_interno_regularizado_permitido?

    errors.add(:base, 'Las asignaciones de nota a faltante son append-only; use una fila de reversa para compensar una asignación.')
    throw(:abort)
  end

  def sellado_interno_regularizado_permitido?
    return false unless persisted? && estado_in_database == 'pendiente' && estado == 'sellada' &&
      segmento == 'regularizado' && tipo == 'asignacion' &&
      self.class::ASIGNACION_REGULARIZADA_HABILITADA &&
      Thread.current[self.class::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[self.class::LOCK_GLOBAL_KEY] == true && ActiveRecord::Base.connection.transaction_open?

    cambios = changes_to_save.keys - %w[estado movimiento_fisico_id movimiento_wac_id updated_at]
    cambios.empty? && movimiento_fisico_id.present? && movimiento_wac_id.present? &&
      movimiento_fisico&.asignacion_faltante_nota_credito_id == id &&
      movimiento_wac&.asignacion_faltante_nota_credito_id == id
  end

  def default_estado
    self.estado ||= 'sellada'
  end

  def gate_operativo_regularizado
    autorizado = self.class::ASIGNACION_REGULARIZADA_HABILITADA &&
      Thread.current[self.class::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[self.class::LOCK_GLOBAL_KEY] == true && ActiveRecord::Base.connection.transaction_open?
    errors.add(:base, 'La asignación NC de una regularización sigue cerrada hasta completar el flujo de NC y su posting.') unless autorizado
  end

  def dimensiones_contables_historicas_coherentes
    return if segmento != 'regularizado'
    if contabilidad_habilitada_snapshot == false
      snapshots_vacios = cuenta_contable_inventario_id.nil? && cuenta_contable_costo_ventas_id.nil? &&
        cuenta_comun_inventario_snapshot.nil? && entidad_type_inventario_snapshot.nil? && entidad_id_inventario_snapshot.nil? &&
        cuenta_comun_cogs_snapshot.nil? && entidad_type_cogs_snapshot.nil? && entidad_id_cogs_snapshot.nil? &&
        valor_funcional_cogs_snapshot.to_d.zero?
      errors.add(:base, 'Un snapshot sin contabilidad no puede incluir cuentas, dimensiones o importes COGS.') unless snapshots_vacios
      return
    end
    return unless contabilidad_habilitada_snapshot == true
    return unless estado == 'pendiente' || movimiento_wac&.tipo == TIPO_WAC_REGULARIZADO

    assignment = asignacion_regularizacion_faltante
    original = assignment&.cabeza_asiento_contable
    lines = original&.detalles_asientos_contables&.where(
      origen_type: 'MovimientoInventarioValorizado', origen_id: assignment&.movimiento_wac_id
    )&.to_a || []
    inventory = lines.select { |line| line.rol_contable == 'inventario' }
    cogs = lines.select { |line| line.rol_contable == 'costo_ventas' }
    unless inventory.one? && cogs.one? && assignment&.contabilizacion_automatica&.procesada_historicamente?
      errors.add(:base, 'No se pueden congelar cuenta común y entidad sin las dos líneas contables históricas únicas de inventario/COGS.')
      return
    end

    inv = inventory.first
    cost = cogs.first
    expected_inventory = [inv.cuenta_comun == true, inv.entidad_type, inv.entidad_id]
    expected_cogs = [cost.cuenta_comun == true, cost.entidad_type, cost.entidad_id]
    actual_inventory = [cuenta_comun_inventario_snapshot, entidad_type_inventario_snapshot, entidad_id_inventario_snapshot]
    actual_cogs = [cuenta_comun_cogs_snapshot, entidad_type_cogs_snapshot, entidad_id_cogs_snapshot]
    errors.add(:base, 'El snapshot de cuenta común/entidad de inventario difiere del asiento de regularización.') unless
      actual_inventory == expected_inventory
    errors.add(:base, 'El snapshot de cuenta común/entidad de COGS difiere del asiento de regularización.') unless
      actual_cogs == expected_cogs
  end
end
