class AsignacionRegularizacionFaltante < ApplicationRecord
  self.table_name = 'asignaciones_regularizacion_faltantes'
  TIPOS = %w[regularizacion reversa].freeze
  REGULARIZACION_FALTANTES_HABILITADA = Inventario::PoliticaFaltantes::HABILITADA
  CONTEXTO_OPERATIVO_KEY = :regularizacion_faltante_compra_interno
  EVENTO_KEY = 'regularizacion_faltante_compra'.freeze
  EVENTO_REVERSA_KEY = 'regularizacion_faltante_compra_reversion'.freeze

  belongs_to :faltante_inventario_valorizado
  belongs_to :movimiento_compra_valorizado, class_name: 'MovimientoInventarioValorizado'
  belongs_to :fuente_asiento_inventario_compra, optional: true
  belongs_to :movimiento_fisico, class_name: 'MovimientosInventario', optional: true
  belongs_to :movimiento_wac, class_name: 'MovimientoInventarioValorizado', optional: true
  belongs_to :reversa_de, class_name: 'AsignacionRegularizacionFaltante', optional: true
  has_one :reversa, class_name: 'AsignacionRegularizacionFaltante', foreign_key: :reversa_de_id,
    dependent: :restrict_with_error
  has_many :reversiones_parciales, class_name: 'ReversionAsignacionRegularizacionFaltante',
    dependent: :restrict_with_error
  belongs_to :user
  belongs_to :cuenta_contable_inventario, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_costo_ventas, class_name: 'CuentaContable', optional: true
  belongs_to :contabilizacion_automatica, optional: true
  belongs_to :cabeza_asiento_contable, class_name: 'CabezaAsientoContable', optional: true

  validates :fecha_efectiva, :cantidad_base, :costo_unitario_funcional_snapshot,
    :valor_wac_snapshot, :valor_funcional_contable_snapshot, :tipo,
    :request_key, :request_fingerprint, presence: true
  validates :tipo, inclusion: { in: TIPOS }
  validates :contabilidad_habilitada_snapshot, inclusion: { in: [true, false] }
  validates :request_key, uniqueness: true
  validates :cantidad_base, numericality: { greater_than: 0 }
  validates :costo_unitario_funcional_snapshot, numericality: { greater_than: 0 }
  validates :valor_wac_snapshot, numericality: { greater_than: 0 }
  validates :valor_funcional_contable_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validate :fuentes_y_cantidades_coherentes
  validate :movimientos_compensatorios_coherentes
  validate :snapshot_contable_coherente
  validate :politica_regularizacion_cerrada
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  def self.activas_para_facturas?(factura_ids)
    ids = Array(factura_ids).compact.map(&:to_i).uniq
    return false if ids.empty?

    originales = joins(:movimiento_compra_valorizado)
      .where(tipo: 'regularizacion', movimientos_inventario_valorizados: {
        origen_type: 'CabeceraFactura', origen_id: ids
      }).pluck(:id)
    return false if originales.empty?

    revertidas = where(tipo: 'reversa', reversa_de_id: originales).includes(
      :reversa_de, :movimiento_fisico, :movimiento_wac, :contabilizacion_automatica, :cabeza_asiento_contable
    ).select { |fila| fila.send(:reversa_completa_verificada?) }.map(&:reversa_de_id)
    (originales - revertidas).any?
  end

  private

  def politica_regularizacion_cerrada
    return if self.class::REGULARIZACION_FALTANTES_HABILITADA

    errors.add(:base, 'La regularización de faltantes por compras sigue cerrada hasta completar y aprobar el flujo contable y sus reversas.')
  end

  def fuentes_y_cantidades_coherentes
    return unless faltante_inventario_valorizado && movimiento_compra_valorizado

    faltante = faltante_inventario_valorizado
    compra = movimiento_compra_valorizado
    fuente = fuente_asiento_inventario_compra
    if tipo == 'reversa'
      errors.add(:fuente_asiento_inventario_compra, 'debe conservar la evidencia de compra exacta de la asignación original.') unless
        fuente&.persisted? && fuente.movimiento_inventario_valorizado_id == compra.id
      return validar_reversa!(faltante, compra)
    end

    errors.add(:reversa_de, 'solo se permite en una asignación de tipo reversa.') if reversa_de_id.present?
    unless compra.tipo == 'compra' && compra.direccion == 'entrada' && compra.articulo_id == faltante.articulo_id
      errors.add(:movimiento_compra_valorizado, 'debe ser una entrada WAC de compra del mismo artículo del faltante.')
      return
    end

    cantidad = cantidad_base&.to_d
    costo = costo_unitario_funcional_snapshot&.to_d
    valor_wac = valor_wac_snapshot&.to_d
    errors.add(:fecha_efectiva, 'debe coincidir con la fecha de la entrada que regulariza el faltante.') unless
      fecha_efectiva&.to_date == compra.fecha_efectiva&.to_date
    errors.add(:fuente_asiento_inventario_compra, 'debe ser la evidencia contable exacta de la entrada WAC asignada.') unless
      fuente&.persisted? && fuente.movimiento_inventario_valorizado_id == compra.id &&
      fuente.articulo_id == compra.articulo_id && fuente.cabecera_factura_id.to_s == compra.origen_id.to_s &&
      fuente.detalle_factura_id.to_s == compra.origen_detalle_id.to_s && fuente.fecha_efectiva&.to_date == fecha_efectiva.to_date

    cantidad_faltante_asignada = cantidad_neta_asignada(
      faltante_inventario_valorizado_id: faltante.id
    ) + cantidad.to_d
    capacidad_neta_faltante = faltante.cantidad_faltante_base.to_d -
      faltante.reversas.sum(:cantidad_faltante_base).to_d
    if cantidad_faltante_asignada > capacidad_neta_faltante
      errors.add(:cantidad_base, 'supera la cantidad pendiente del faltante.')
    end

    cantidad_compra_asignada = cantidad_neta_asignada(
      movimiento_compra_valorizado_id: compra.id
    ) + cantidad.to_d
    if cantidad_compra_asignada > compra.cantidad_base.to_d
      errors.add(:cantidad_base, 'supera la cantidad de la entrada de compra disponible para asignar.')
    end
  end

  def validar_reversa!(faltante, compra)
    original = reversa_de
    consistente = original&.persisted? && original.tipo == 'regularizacion' && original.reversa.blank? &&
      original.faltante_inventario_valorizado_id == faltante.id &&
      original.movimiento_compra_valorizado_id == compra.id &&
      original.cantidad_base.to_d == cantidad_base.to_d &&
      original.costo_unitario_funcional_snapshot.to_d == costo_unitario_funcional_snapshot.to_d &&
      original.valor_wac_snapshot.to_d == valor_wac_snapshot.to_d &&
      original.valor_funcional_contable_snapshot.to_d == valor_funcional_contable_snapshot.to_d &&
      original.contabilidad_habilitada_snapshot == contabilidad_habilitada_snapshot &&
      original.fuente_asiento_inventario_compra_id == fuente_asiento_inventario_compra_id &&
      original.cuenta_contable_inventario_id == cuenta_contable_inventario_id &&
      original.cuenta_contable_costo_ventas_id == cuenta_contable_costo_ventas_id &&
      original.fuente_asiento_inventario_compra_id == fuente_asiento_inventario_compra_id &&
      original.movimiento_fisico_id.present? && original.movimiento_wac_id.present?
    errors.add(:reversa_de, 'debe ser una asignación de regularización activa y revertir exactamente sus cantidades, importes y cuentas históricas.') unless consistente
    errors.add(:contabilizacion_automatica, 'debe ser el posting inverso exacto del asiento original.') unless
      original && posting_contable_inverso_verificado?(original)
  end

  def movimientos_compensatorios_coherentes
    errors.add(:movimiento_fisico, 'debe enlazar el movimiento físico exacto de la asignación.') unless movimiento_fisico_id
    errors.add(:movimiento_wac, 'debe enlazar el movimiento WAC exacto de la asignación.') unless movimiento_wac_id
    return unless movimiento_fisico && movimiento_wac && movimiento_compra_valorizado && faltante_inventario_valorizado

    compra = movimiento_compra_valorizado
    unless movimiento_fisico.articulo_id == compra.articulo_id &&
        movimiento_wac.articulo_id == compra.articulo_id &&
        movimiento_fisico.origen_type == compra.origen_type && movimiento_fisico.origen_id == compra.origen_id &&
        movimiento_fisico.origen_detalle_type == compra.origen_detalle_type &&
        movimiento_fisico.origen_detalle_id == compra.origen_detalle_id &&
        movimiento_wac.origen_type == compra.origen_type && movimiento_wac.origen_id == compra.origen_id &&
        movimiento_wac.origen_detalle_type == compra.origen_detalle_type &&
        movimiento_wac.origen_detalle_id == compra.origen_detalle_id
      errors.add(:base, 'Los movimientos de regularización deben corresponder exactamente a la línea y artículo de la recepción asignada.')
      return
    end

    if tipo == 'regularizacion'
      physical_out = OperadoresMovimiento.return_operador(movimiento_fisico.accion) == '-' &&
        movimiento_fisico.evento == 'regularizacion_faltante' && movimiento_fisico.reversa_de_id.nil? &&
        movimiento_fisico.cantidad_en_unidades.to_d == cantidad_base.to_d &&
        movimiento_fisico.fecha_efectiva&.to_date == fecha_efectiva.to_date
      wac_out = movimiento_wac.tipo == 'regularizacion_faltante' && movimiento_wac.direccion == 'salida' &&
        movimiento_wac.reversa_de_id.nil? && movimiento_wac.cantidad_base.to_d == cantidad_base.to_d &&
        movimiento_wac.costo_unitario_funcional.to_d == costo_unitario_funcional_snapshot.to_d &&
        movimiento_wac.valor_funcional.to_d == valor_wac_snapshot.to_d &&
        movimiento_wac.fecha_efectiva&.to_date == fecha_efectiva.to_date
      errors.add(:movimiento_fisico, 'debe ser la salida física exacta de la cantidad regularizada.') unless physical_out
      errors.add(:movimiento_wac, 'debe ser la salida WAC exacta; su costo debe ser el promedio móvil aplicado, no el costo unitario de la recepción.') unless wac_out
      errors.add(:valor_wac_snapshot, 'debe coincidir exactamente con el valor del movimiento WAC de salida.') unless
        movimiento_wac.valor_funcional.to_d == valor_wac_snapshot.to_d
    else
      original = reversa_de
      physical_reverse = original&.movimiento_fisico_id.present? &&
        movimiento_fisico.reversa_de_id == original.movimiento_fisico_id &&
        OperadoresMovimiento.return_operador(movimiento_fisico.accion) == '+' &&
        movimiento_fisico.evento == 'regularizacion_faltante_reversa' &&
        movimiento_fisico.cantidad_en_unidades.to_d == original.cantidad_base.to_d &&
        movimiento_fisico.fecha_efectiva&.to_date == fecha_efectiva.to_date
      wac_reverse = original&.movimiento_wac_id.present? && movimiento_wac.tipo == 'reversa' &&
        movimiento_wac.reversa_de_id == original.movimiento_wac_id && movimiento_wac.direccion == 'entrada' &&
        movimiento_wac.cantidad_base.to_d == original.movimiento_wac.cantidad_base.to_d &&
        movimiento_wac.valor_funcional.to_d == original.movimiento_wac.valor_funcional.to_d &&
        movimiento_wac.fecha_efectiva&.to_date == fecha_efectiva.to_date
      errors.add(:movimiento_fisico, 'debe ser la reversa física exacta del movimiento de regularización.') unless physical_reverse
      errors.add(:movimiento_wac, 'debe ser la reversa WAC exacta del movimiento de regularización.') unless wac_reverse
    end
  end

  def cantidad_neta_asignada(filtros)
    self.class.where(filtros).where.not(id: id).to_a.sum do |asignacion|
      cantidad = asignacion.cantidad_base.to_d
      asignacion.tipo == 'reversa' ? -cantidad : cantidad
    end
  end

  def snapshot_contable_coherente
    if contabilidad_habilitada_snapshot
      errors.add(:cuenta_contable_inventario, 'debe conservar la cuenta histórica de inventario.') unless cuenta_contable_inventario_id
      errors.add(:cuenta_contable_costo_ventas, 'debe conservar la cuenta histórica de costo de ventas.') unless cuenta_contable_costo_ventas_id
      errors.add(:fuente_asiento_inventario_compra, 'debe conservar la evidencia de compra que financia la regularización.') unless
        fuente_asiento_inventario_compra_id
      errors.add(:contabilizacion_automatica, 'debe identificar el posting de regularización.') unless contabilizacion_automatica_id
      errors.add(:cabeza_asiento_contable, 'debe identificar el asiento contabilizado.') unless cabeza_asiento_contable_id
      errors.add(:contabilizacion_automatica, 'debe estar procesada.') if contabilizacion_automatica && !contabilizacion_automatica.procesada?
      if contabilizacion_automatica && cabeza_asiento_contable_id != contabilizacion_automatica.cabeza_asiento_contable_id
        errors.add(:cabeza_asiento_contable, 'debe coincidir con el asiento del posting automático histórico.')
      end
      errors.add(:valor_funcional_contable_snapshot, 'debe ser positivo para un posting contable.') unless valor_funcional_contable_snapshot.to_d.positive?
      esperado = valor_wac_snapshot.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      errors.add(:valor_funcional_contable_snapshot, 'debe ser el valor WAC redondeado exactamente a seis decimales.') unless
        valor_funcional_contable_snapshot.to_d == esperado
      errors.add(:contabilizacion_automatica, 'no coincide con el asiento fuente exacto de la asignación.') unless
        posting_contable_propio_verificado?
      fuente = fuente_asiento_inventario_compra
      cogs = cuenta_contable_costo_ventas
      inventario = cuenta_contable_inventario
      faltante = faltante_inventario_valorizado
      errors.add(:fuente_asiento_inventario_compra, 'debe conservar el débito de inventario activo de la recepción exacta.') unless
        fuente&.persisted? && fuente.valid? && fuente.movimiento_inventario_valorizado_id == movimiento_compra_valorizado_id &&
        fuente.cuenta_contable_auxiliar_id == cuenta_contable_inventario_id &&
        fuente.fecha_efectiva.to_date == fecha_efectiva.to_date
      errors.add(:cuenta_contable_inventario, 'debe coincidir con la cuenta activa del snapshot de compra en grupo 1.') unless
        inventario&.estado && !inventario.is_control && fuente&.cuenta_contable_control_id == inventario.cuenta_control_id &&
        inventario.cuenta_control&.estado && inventario.grupo_cuenta&.grupo.to_i == 1
      errors.add(:cuenta_contable_costo_ventas, 'debe ser la cuenta activa congelada en el faltante dentro del grupo 5.') unless
        cogs&.estado && !cogs.is_control && cogs.id == faltante&.cuenta_contable_costo_ventas_id &&
        cogs.cuenta_control&.estado && cogs.grupo_cuenta&.grupo.to_i == 5
    else
      errors.add(:contabilidad_habilitada_snapshot, 'debe ser true; la regularización exige un posting verificable de COGS e inventario.')
    end
  end

  def posting_contable_propio_verificado?
    evento = tipo == 'reversa' ? EVENTO_REVERSA_KEY : EVENTO_KEY
    origen_id = movimiento_wac_id
    posting = contabilizacion_automatica
    asiento = cabeza_asiento_contable
    return false unless origen_id && posting&.procesada? && posting.procesada_historicamente? &&
      posting.evento_key == evento && posting.origen_type == 'MovimientoInventarioValorizado' &&
      posting.origen_id.to_i == origen_id.to_i && posting.revision.to_i == 1 &&
      posting.cabeza_asiento_contable_id == asiento&.id && asiento&.estado && asiento.is_validated
    return false unless cuenta_contable_inventario && cuenta_contable_costo_ventas

    lineas = asiento.detalles_asientos_contables.order(:id).to_a
    return false unless lineas.length == 2
    return false unless lineas.all? { |linea|
      linea.origen_type == 'MovimientoInventarioValorizado' && linea.origen_id.to_i == origen_id.to_i
    }

    esperado = valor_funcional_contable_snapshot.to_d
    inventario = lineas.select { |linea| linea.rol_contable == 'inventario' }
    costo = lineas.select { |linea| linea.rol_contable == 'costo_ventas' }
    return false unless inventario.one? && costo.one?
    return false unless inventario.first.cuenta_contable_auxiliar_id == cuenta_contable_inventario_id &&
      inventario.first.cuenta_contable_control_id == cuenta_contable_inventario.cuenta_control_id &&
      costo.first.cuenta_contable_auxiliar_id == cuenta_contable_costo_ventas_id &&
      costo.first.cuenta_contable_control_id == cuenta_contable_costo_ventas.cuenta_control_id

    if tipo == 'reversa'
      inventario.first.valor_debito.to_d == esperado && inventario.first.valor_credito.nil? &&
        costo.first.valor_credito.to_d == esperado && costo.first.valor_debito.nil?
    else
      costo.first.valor_debito.to_d == esperado && costo.first.valor_credito.nil? &&
        inventario.first.valor_credito.to_d == esperado && inventario.first.valor_debito.nil?
    end
  end

  def posting_contable_inverso_verificado?(original)
    return false unless original.send(:posting_contable_propio_verificado?) && posting_contable_propio_verificado?

    posting = contabilizacion_automatica
    posting.evento_key == EVENTO_REVERSA_KEY && posting.origen_type == 'MovimientoInventarioValorizado' &&
      posting.origen_id.to_i == movimiento_wac_id.to_i && valor_funcional_contable_snapshot.to_d == original.valor_funcional_contable_snapshot.to_d
  end

  def reversa_completa_verificada?
    original = reversa_de
    return false unless tipo == 'reversa' && original&.tipo == 'regularizacion' &&
      original.reversa_de_id.nil? && original.movimiento_fisico_id.present? && original.movimiento_wac_id.present?

    posting_contable_inverso_verificado?(original) &&
      movimiento_fisico&.reversa_de_id == original.movimiento_fisico_id &&
      movimiento_fisico&.evento == 'regularizacion_faltante_reversa' &&
      movimiento_fisico&.cantidad_en_unidades.to_d == original.movimiento_fisico.cantidad_en_unidades.to_d &&
      OperadoresMovimiento.return_operador(movimiento_fisico&.accion) == '+' &&
      movimiento_wac&.reversa_de_id == original.movimiento_wac_id &&
      movimiento_wac&.tipo == 'reversa' && movimiento_wac&.direccion == 'entrada' &&
      movimiento_wac&.cantidad_base.to_d == original.movimiento_wac.cantidad_base.to_d &&
      movimiento_wac&.valor_funcional.to_d == original.movimiento_wac.valor_funcional.to_d
  end

  def bloquear_mutacion
    errors.add(:base, 'Las asignaciones de regularización son append-only; use una asignación de tipo reversa para cancelarlas.')
    throw(:abort)
  end
end
