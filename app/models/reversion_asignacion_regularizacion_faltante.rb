require 'bigdecimal'

class ReversionAsignacionRegularizacionFaltante < ApplicationRecord
  self.table_name = 'reversiones_asignaciones_regularizacion_faltantes'

  HABILITADA = Inventario::PoliticaFaltantes::HABILITADA
  CONTEXTO_OPERATIVO_KEY = :reversion_asignacion_regularizacion_faltante_interno
  LOCK_GLOBAL_KEY = :reversion_asignacion_regularizacion_faltante_lock

  belongs_to :asignacion_regularizacion_faltante
  belongs_to :asignacion_faltante_nota_credito
  belongs_to :movimiento_fisico, class_name: 'MovimientosInventario', optional: true
  belongs_to :movimiento_wac, class_name: 'MovimientoInventarioValorizado', optional: true
  belongs_to :contabilizacion_automatica, optional: true
  belongs_to :cabeza_asiento_contable, class_name: 'CabezaAsientoContable', optional: true
  belongs_to :cuenta_contable_inventario, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_costo_ventas, class_name: 'CuentaContable', optional: true
  belongs_to :user

  def nota_id
    asignacion_faltante_nota_credito&.nota_id
  end

  def detalle_factura_nota_id
    asignacion_faltante_nota_credito&.detalle_factura_nota_id
  end

  def faltante_inventario_valorizado_id
    asignacion_faltante_nota_credito&.faltante_inventario_valorizado_id
  end

  def segmento
    asignacion_faltante_nota_credito&.segmento
  end

  # Return the still-active quantity of one NC allocation. A pending or
  # inconsistent partial reversal is not capacity that can be reassigned.
  def self.cantidad_neta_activa_nc(allocation)
    return nil unless allocation&.persisted? && allocation.tipo == 'asignacion'
    # A pending original assignment has not atomically sealed both ledger
    # movements, so it cannot be counted as available/consumed capacity.
    return nil unless allocation.estado == 'sellada'

    full_reversal = allocation.reversa
    partial_reversal = find_by(asignacion_faltante_nota_credito_id: allocation.id)
    return nil if full_reversal && partial_reversal
    if full_reversal
      return reversa_total_exacta_para_nc?(allocation, full_reversal) ? 0.to_d : nil
    end
    return allocation.cantidad_base.to_d unless partial_reversal
    return nil unless partial_reversal.estado == 'sellada' && partial_reversal.exacta_para_asignacion_nc?(allocation)

    allocation.cantidad_base.to_d - partial_reversal.cantidad_base.to_d
  rescue StandardError
    nil
  end

  def self.reversa_total_exacta_para_nc?(allocation, reversal)
    original_note = allocation.nota
    assignment = allocation.asignacion_regularizacion_faltante
    original_physical = allocation.movimiento_fisico
    reversed_physical = reversal.movimiento_fisico
    original_wac = allocation.movimiento_wac
    reversed_wac = reversal.movimiento_wac

    identity = reversal.persisted? && reversal.tipo == 'reversa' && reversal.reversa_de_id == allocation.id &&
      original_note&.persisted? && !original_note.estado? &&
      original_note.tipo_factura_id.to_i == TiposNotasId.credito&.to_i &&
      original_note.serie.to_s != SerieFactura.electronica.to_s &&
      reversal.nota_id == allocation.nota_id && reversal.detalle_factura_nota_id == allocation.detalle_factura_nota_id &&
      reversal.faltante_inventario_valorizado_id == allocation.faltante_inventario_valorizado_id &&
      reversal.segmento == allocation.segmento &&
      reversal.asignacion_regularizacion_faltante_id == allocation.asignacion_regularizacion_faltante_id &&
      reversal.cantidad_base.to_d == allocation.cantidad_base.to_d &&
      reversal.valor_wac_snapshot.to_d == allocation.valor_wac_snapshot.to_d &&
      reversal.valor_funcional_cogs_snapshot.to_d == allocation.valor_funcional_cogs_snapshot.to_d &&
      reversal.cuenta_contable_inventario_id == allocation.cuenta_contable_inventario_id &&
      reversal.cuenta_contable_costo_ventas_id == allocation.cuenta_contable_costo_ventas_id &&
      reversal.contabilidad_habilitada_snapshot == allocation.contabilidad_habilitada_snapshot &&
      reversal.fecha_efectiva.present?
    return false unless identity

    if allocation.segmento == 'pendiente_no_entregado'
      return false unless original_physical.nil? && original_wac.nil? && reversed_physical.nil? && reversed_wac.nil? &&
        allocation.valor_wac_snapshot.to_d.zero? && allocation.valor_funcional_cogs_snapshot.to_d.zero? &&
        allocation.cuenta_contable_inventario_id.nil? && allocation.cuenta_contable_costo_ventas_id.nil?
    else
      return false unless original_physical&.persisted? && original_wac&.persisted?
      return false unless original_physical.articulo_id == allocation.faltante_inventario_valorizado.articulo_id &&
        original_physical.origen_type == 'Nota' && original_physical.origen_id == allocation.nota_id &&
        original_physical.origen_detalle_type == 'DetalleFacturaNota' &&
        original_physical.origen_detalle_id == allocation.detalle_factura_nota_id &&
        original_physical.evento == 'nota_credito_devolucion' &&
        OperadoresMovimiento.return_operador(original_physical.accion) == '+' &&
        original_physical.cantidad_en_unidades.to_d == allocation.cantidad_base.to_d

      if allocation.segmento == 'cubierto_wac'
        return false unless original_wac.tipo == 'devolucion_venta' && original_wac.direccion == 'entrada' &&
          original_wac.reversa_de_id.nil? && original_wac.origen_type == 'Nota' && original_wac.origen_id == allocation.nota_id &&
          original_wac.origen_detalle_type == 'DetalleFacturaNota' &&
          original_wac.origen_detalle_id == allocation.detalle_factura_nota_id
      elsif allocation.segmento == 'regularizado'
        return false unless assignment&.persisted? && assignment.tipo == 'regularizacion' && assignment.reversa.blank? &&
          original_wac.tipo == 'reversa' && original_wac.direccion == 'entrada' &&
          original_wac.reversa_de_id == assignment.movimiento_wac_id &&
          original_physical.reversa_de_id == assignment.movimiento_fisico_id
      else
        return false
      end
      return false if allocation.segmento == 'cubierto_wac' && original_physical.reversa_de_id.present?
      return false unless original_wac.articulo_id == allocation.faltante_inventario_valorizado.articulo_id &&
        original_wac.cantidad_base.to_d == allocation.cantidad_base.to_d &&
        original_wac.valor_funcional.to_d == allocation.valor_wac_snapshot.to_d
    end

    if original_physical.nil?
      return false if reversed_physical
    else
      return false unless reversed_physical&.persisted? &&
        reversed_physical.reversa_de_id == original_physical.id &&
        OperadoresMovimiento.return_operador(reversed_physical.accion) == '-' &&
        reversed_physical.evento == 'nota_credito_anulacion' &&
        reversed_physical.articulo_id == original_physical.articulo_id &&
        reversed_physical.origen_type == 'Nota' && reversed_physical.origen_id == allocation.nota_id &&
        reversed_physical.origen_detalle_type == 'DetalleFacturaNota' &&
        reversed_physical.origen_detalle_id == allocation.detalle_factura_nota_id &&
        reversed_physical.cantidad_en_unidades.to_d == original_physical.cantidad_en_unidades.to_d &&
        reversed_physical.fecha_efectiva&.to_date == reversal.fecha_efectiva.to_date
    end

    if original_wac.nil?
      return false if reversed_wac
    else
      return false unless reversed_wac&.persisted? && reversed_wac.tipo == 'reversa' &&
        reversed_wac.reversa_de_id == original_wac.id && reversed_wac.articulo_id == original_wac.articulo_id &&
        reversed_wac.origen_type == original_wac.origen_type && reversed_wac.origen_id == original_wac.origen_id &&
        reversed_wac.origen_detalle_type == original_wac.origen_detalle_type &&
        reversed_wac.origen_detalle_id == original_wac.origen_detalle_id &&
        reversed_wac.direccion != original_wac.direccion &&
        reversed_wac.cantidad_base.to_d == original_wac.cantidad_base.to_d &&
        reversed_wac.costo_unitario_funcional.to_d == original_wac.costo_unitario_funcional.to_d &&
        reversed_wac.valor_funcional.to_d == original_wac.valor_funcional.to_d &&
        reversed_wac.fecha_efectiva&.to_date == reversal.fecha_efectiva.to_date
    end

    posting_de_nota_revertido?(original_note)
  rescue StandardError
    false
  end

  def self.posting_de_nota_revertido?(note)
    original = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: note.id,
      revision: 1, estado: 'procesada')
    reversal = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta_reversion', origen_type: 'Nota', origen_id: note.id,
      revision: 1, estado: 'procesada')
    return reversal.nil? unless original
    return false unless original.procesada_historicamente? && reversal&.procesada_historicamente?

    original_journal = original.cabeza_asiento_contable
    reversal_journal = reversal.cabeza_asiento_contable
    return false unless original_journal&.estado && original_journal.is_validated && reversal_journal&.estado && reversal_journal.is_validated

    source_lines = original_journal.detalles_asientos_contables.order(:id).to_a
    reverse_lines = reversal_journal.detalles_asientos_contables.order(:id).to_a
    return false unless source_lines.any? && source_lines.length == reverse_lines.length

    source_lines.zip(reverse_lines).all? do |source, reverse|
      source.cuenta_contable_auxiliar_id == reverse.cuenta_contable_auxiliar_id &&
        source.cuenta_contable_control_id == reverse.cuenta_contable_control_id &&
        source.valor_debito.to_d == reverse.valor_credito.to_d &&
        source.valor_credito.to_d == reverse.valor_debito.to_d &&
        source.rol_contable == reverse.rol_contable && source.tercero_type == reverse.tercero_type &&
        source.tercero_id == reverse.tercero_id && source.entidad_type == reverse.entidad_type &&
        source.entidad_id == reverse.entidad_id && source.origen_detalle_type == reverse.origen_detalle_type &&
        source.origen_detalle_id == reverse.origen_detalle_id && source.origen_type == reverse.origen_type &&
        source.origen_id.to_i == reverse.origen_id.to_i
    end
  rescue StandardError
    false
  end

  def self.posting_reversa_nota_exacta?(allocation, reversal_posting)
    note = allocation&.nota
    original_posting = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta',
      origen_type: 'Nota', origen_id: note&.id, revision: 1, estado: 'procesada')
    reversal_posting ||= ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta_reversion',
      origen_type: 'Nota', origen_id: note&.id, revision: 1, estado: 'procesada')
    return false unless note&.persisted? && original_posting&.procesada_historicamente? &&
      reversal_posting&.procesada_historicamente? && reversal_posting.evento_key == 'nota_credito_venta_reversion' &&
      reversal_posting.origen_type == 'Nota' && reversal_posting.origen_id.to_i == note.id &&
      original_posting.cabeza_asiento_contable&.estado && original_posting.cabeza_asiento_contable.is_validated &&
      reversal_posting.cabeza_asiento_contable&.estado && reversal_posting.cabeza_asiento_contable.is_validated &&
      posting_de_nota_revertido?(note)

    origin_filters = { origen_type: 'Nota', origen_id: note.id,
      origen_detalle_type: 'AsignacionFaltanteNotaCredito', origen_detalle_id: allocation.id }
    source = original_posting.cabeza_asiento_contable.detalles_asientos_contables.where(origin_filters).to_a
    reverse = reversal_posting.cabeza_asiento_contable.detalles_asientos_contables.where(origin_filters).to_a
    inventory_source = source.select { |line| line.rol_contable == 'inventario' }
    cogs_source = source.select { |line| line.rol_contable == 'costo_ventas' }
    inventory_reverse = reverse.select { |line| line.rol_contable == 'inventario' }
    cogs_reverse = reverse.select { |line| line.rol_contable == 'costo_ventas' }
    amount = allocation.valor_funcional_cogs_snapshot.to_d
    return false unless source.length == 2 && reverse.length == 2 && inventory_source.one? && cogs_source.one? &&
      inventory_reverse.one? && cogs_reverse.one? && amount.positive? && amount == amount.round(6, BigDecimal::ROUND_HALF_UP)

    inventory = inventory_source.first
    cogs = cogs_source.first
    inventory_inverse = inventory_reverse.first
    cogs_inverse = cogs_reverse.first
    inventory_account = CuentaContable.find_by(id: allocation.cuenta_contable_inventario_id, estado: true, is_control: false)
    cogs_account = CuentaContable.find_by(id: allocation.cuenta_contable_costo_ventas_id, estado: true, is_control: false)
    inventory.cuenta_contable_auxiliar_id == allocation.cuenta_contable_inventario_id &&
      cogs.cuenta_contable_auxiliar_id == allocation.cuenta_contable_costo_ventas_id &&
      inventory_account&.persisted? && cogs_account&.persisted? &&
      inventory.cuenta_contable_control_id == inventory_account.cuenta_control_id &&
      inventory_inverse.cuenta_contable_control_id == inventory_account.cuenta_control_id &&
      cogs.cuenta_contable_control_id == cogs_account.cuenta_control_id &&
      cogs_inverse.cuenta_contable_control_id == cogs_account.cuenta_control_id &&
      inventory.valor_debito.to_d == amount && inventory.valor_credito.nil? &&
      cogs.valor_credito.to_d == amount && cogs.valor_debito.nil? &&
      inventory_inverse.valor_credito.to_d == amount && inventory_inverse.valor_debito.nil? &&
      cogs_inverse.valor_debito.to_d == amount && cogs_inverse.valor_credito.nil? &&
      misma_dimension_contable?(inventory, inventory_inverse) && misma_dimension_contable?(cogs, cogs_inverse) &&
      [inventory, inventory_inverse].all? { |line| line.cuenta_contable_auxiliar_id == allocation.cuenta_contable_inventario_id && line.cuenta_comun == allocation.cuenta_comun_inventario_snapshot && line.entidad_type == allocation.entidad_type_inventario_snapshot && line.entidad_id == allocation.entidad_id_inventario_snapshot } &&
      [cogs, cogs_inverse].all? { |line| line.cuenta_contable_auxiliar_id == allocation.cuenta_contable_costo_ventas_id && line.cuenta_comun == allocation.cuenta_comun_cogs_snapshot && line.entidad_type == allocation.entidad_type_cogs_snapshot && line.entidad_id == allocation.entidad_id_cogs_snapshot }
  rescue StandardError
    false
  end

  def self.misma_dimension_contable?(source, reverse)
    source.cuenta_contable_control_id == reverse.cuenta_contable_control_id &&
      source.cuenta_comun == reverse.cuenta_comun && source.tercero_type == reverse.tercero_type &&
      source.tercero_id == reverse.tercero_id && source.entidad_type == reverse.entidad_type &&
      source.entidad_id == reverse.entidad_id && source.rol_contable == reverse.rol_contable &&
      source.origen_type == reverse.origen_type && source.origen_id.to_i == reverse.origen_id.to_i &&
      source.origen_detalle_type == reverse.origen_detalle_type && source.origen_detalle_id == reverse.origen_detalle_id
  end

  validates :fecha_efectiva, :fecha_nota_snapshot, :estado, :cantidad_base, :costo_unitario_funcional_snapshot,
    :valor_wac_snapshot, :valor_funcional_cogs_snapshot, :request_key, :request_fingerprint, presence: true
  validates :estado, inclusion: { in: %w[pendiente sellada] }
  validates :request_key, uniqueness: true
  validates :cantidad_base, numericality: { greater_than: 0 }
  validates :costo_unitario_funcional_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_wac_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional_cogs_snapshot, numericality: { greater_than_or_equal_to: 0 }
  validates :contabilidad_habilitada_snapshot, inclusion: { in: [true, false] }
  validate :gate_y_contexto_cerrados
  validate :identidad_de_asignacion_y_nota
  validate :capacidad_acumulada
  validate :snapshots_historicos_coherentes
  validate :movimientos_parciales_coherentes, if: -> { estado == 'sellada' }
  validate :posting_sellado_coherente, if: -> { estado == 'sellada' }
  before_update :permitir_solo_sellado_atomico
  before_destroy :bloquear_borrado

  private

  public

  def exacta_para_asignacion_nc?(allocation)
    note = allocation.nota
    physical = movimiento_fisico
    wac = movimiento_wac
    physical_source = allocation.movimiento_fisico
    wac_source = allocation.movimiento_wac
    coherent = allocation.id == asignacion_faltante_nota_credito_id &&
      allocation.segmento == 'regularizado' && allocation.asignacion_regularizacion_faltante_id == asignacion_regularizacion_faltante_id &&
      asignacion_regularizacion_faltante&.persisted? && asignacion_regularizacion_faltante.tipo == 'regularizacion' &&
      asignacion_regularizacion_faltante.reversa.blank? &&
      physical_source&.persisted? && physical_source.evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
      physical_source.asignacion_faltante_nota_credito_id == allocation.id &&
      physical_source.reversa.blank? && OperadoresMovimiento.return_operador(physical_source.accion) == '+' &&
      physical_source.articulo_id == allocation.faltante_inventario_valorizado.articulo_id &&
      physical_source.origen_type == 'Nota' && physical_source.origen_id == allocation.nota_id &&
      physical_source.origen_detalle_type == 'DetalleFacturaNota' && physical_source.origen_detalle_id == allocation.detalle_factura_nota_id &&
      physical_source.cantidad_en_unidades.to_d == allocation.cantidad_base.to_d &&
      physical_source.fecha_efectiva&.to_date == allocation.fecha_efectiva&.to_date &&
      wac_source&.persisted? && wac_source.tipo == AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO &&
      wac_source.asignacion_faltante_nota_credito_id == allocation.id &&
      wac_source.direccion == 'entrada' && wac_source.reverso.blank? &&
      wac_source.articulo_id == allocation.faltante_inventario_valorizado.articulo_id &&
      wac_source.origen_type == 'Nota' && wac_source.origen_id == allocation.nota_id &&
      wac_source.origen_detalle_type == 'DetalleFacturaNota' && wac_source.origen_detalle_id == allocation.detalle_factura_nota_id &&
      wac_source.cantidad_base.to_d == allocation.cantidad_base.to_d &&
      wac_source.valor_funcional.to_d == allocation.valor_wac_snapshot.to_d &&
      wac_source.costo_unitario_funcional.to_d == allocation.costo_unitario_wac_snapshot.to_d &&
      wac_source.fecha_efectiva&.to_date == allocation.fecha_efectiva&.to_date &&
      # A later, valid annulment marks the note inactive; the sealed reversal
      # remains historical evidence and must still release its exact capacity.
      note&.persisted? && note.tipo_factura_id.to_i == TiposNotasId.credito&.to_i &&
      note.serie.to_s != SerieFactura.electronica.to_s &&
      estado == 'sellada' && cantidad_base.to_d.positive? && cantidad_base.to_d == allocation.cantidad_base.to_d &&
      fecha_nota_snapshot&.to_date == allocation.fecha_efectiva&.to_date && fecha_efectiva.present? &&
      valor_wac_snapshot.to_d == allocation.valor_wac_snapshot.to_d &&
      contabilidad_habilitada_snapshot == allocation.contabilidad_habilitada_snapshot &&
      valor_funcional_cogs_snapshot.to_d == allocation.valor_funcional_cogs_snapshot.to_d &&
      cuenta_contable_inventario_id == allocation.cuenta_contable_inventario_id &&
      cuenta_contable_costo_ventas_id == allocation.cuenta_contable_costo_ventas_id &&
      cuenta_comun_inventario_snapshot == allocation.cuenta_comun_inventario_snapshot &&
      entidad_type_inventario_snapshot == allocation.entidad_type_inventario_snapshot &&
      entidad_id_inventario_snapshot == allocation.entidad_id_inventario_snapshot &&
      cuenta_comun_cogs_snapshot == allocation.cuenta_comun_cogs_snapshot &&
      entidad_type_cogs_snapshot == allocation.entidad_type_cogs_snapshot &&
      entidad_id_cogs_snapshot == allocation.entidad_id_cogs_snapshot &&
      physical&.persisted? && physical.reversion_asignacion_regularizacion_faltante_id == id &&
      physical.reversa_de_id.nil? && physical.articulo_id == physical_source.articulo_id &&
      physical.origen_type == 'Nota' && physical.origen_id == allocation.nota_id &&
      physical.origen_detalle_type == 'DetalleFacturaNota' && physical.origen_detalle_id == allocation.detalle_factura_nota_id &&
      physical.evento == 'regularizacion_faltante_reversa_parcial' &&
      OperadoresMovimiento.return_operador(physical.accion) == '-' &&
      physical.cantidad_en_unidades.to_d == allocation.cantidad_base.to_d && physical.fecha_efectiva&.to_date == fecha_efectiva.to_date &&
      wac&.persisted? && wac.reversion_asignacion_regularizacion_faltante_id == id && wac.reversa_de_id.nil? &&
      wac.tipo == 'reversa_parcial_regularizacion' && wac.direccion == 'salida' && wac.articulo_id == wac_source.articulo_id &&
      wac.origen_type == wac_source.origen_type && wac.origen_id == wac_source.origen_id &&
      wac.origen_detalle_type == wac_source.origen_detalle_type &&
      wac.origen_detalle_id == wac_source.origen_detalle_id &&
      wac.cantidad_base.to_d == cantidad_base.to_d && wac.valor_funcional.to_d == valor_wac_snapshot.to_d &&
      wac.costo_unitario_funcional.to_d == costo_unitario_funcional_snapshot.to_d &&
      wac.fecha_efectiva&.to_date == fecha_efectiva.to_date
    return false unless coherent
    unless contabilidad_habilitada_snapshot
      return valor_funcional_cogs_snapshot.to_d.zero? && cuenta_contable_inventario_id.nil? &&
        cuenta_contable_costo_ventas_id.nil? && contabilizacion_automatica_id.nil? && cabeza_asiento_contable_id.nil?
    end

    self.class.posting_reversa_nota_exacta?(allocation, contabilizacion_automatica) &&
      cabeza_asiento_contable_id == contabilizacion_automatica&.cabeza_asiento_contable_id
  rescue StandardError
    false
  end

  private

  def gate_y_contexto_cerrados
    return if self.class::HABILITADA && Thread.current[self.class::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[self.class::LOCK_GLOBAL_KEY] == true

    errors.add(:base, 'Las reversas parciales de regularización siguen bloqueadas hasta completar y aprobar el flujo de notas y su posting contable.')
  end

  def identidad_de_asignacion_y_nota
    asignacion = asignacion_regularizacion_faltante
    nc = asignacion_faltante_nota_credito
    consistente = asignacion&.persisted? && asignacion.tipo == 'regularizacion' && asignacion.reversa.blank? &&
      nc&.persisted? && nc.tipo == 'asignacion' && nc.segmento == 'regularizado' &&
      nc.asignacion_regularizacion_faltante_id == asignacion.id &&
      nc.faltante_inventario_valorizado_id == asignacion.faltante_inventario_valorizado_id &&
      cantidad_base.to_d == nc.cantidad_base.to_d &&
      fecha_nota_snapshot&.to_date == nc.fecha_efectiva&.to_date && fecha_efectiva.present? &&
      fecha_efectiva.to_date >= fecha_nota_snapshot.to_date &&
      nc.reversa.blank?
    consistente &&= asignacion.movimiento_fisico&.persisted? && asignacion.movimiento_fisico.reversa.blank? &&
      asignacion.movimiento_wac&.persisted? && asignacion.movimiento_wac.reverso.blank?
    errors.add(:base, 'La reversa parcial debe corresponder a una asignación regularizada activa y a un tramo regularizado exacto de una nota de crédito normal.') unless consistente
  end

  def capacidad_acumulada
    asignacion = asignacion_regularizacion_faltante
    return unless asignacion&.persisted? && cantidad_base.present?

    anteriores = self.class.where(asignacion_regularizacion_faltante_id: asignacion.id, estado: 'sellada')
    anteriores = anteriores.where.not(id: id) if id.present?
    acumulado = anteriores.sum(:cantidad_base).to_d + cantidad_base.to_d
    errors.add(:cantidad_base, 'la suma de reversas parciales excede la cantidad de la asignación original.') if
      acumulado > asignacion.cantidad_base.to_d
    unless Thread.current[self.class::LOCK_GLOBAL_KEY] == true && ActiveRecord::Base.connection.transaction_open?
      errors.add(:base, 'La capacidad parcial debe validarse bajo el lock global del ledger dentro de una transacción.')
    end
  rescue StandardError
    errors.add(:base, 'No se pudo verificar la capacidad parcial; la operación debe fallar cerrada.')
  end

  def snapshots_historicos_coherentes
    asignacion = asignacion_regularizacion_faltante
    return unless asignacion

    esperado_wac = prorrateo_acumulado(
      total: asignacion.valor_wac_snapshot.to_d,
      cantidad_total: asignacion.cantidad_base.to_d,
      escala: 8
    )
    errors.add(:valor_wac_snapshot, 'debe prorratear el valor WAC histórico con residuo en el último tramo.') unless
      esperado_wac && valor_wac_snapshot.to_d == esperado_wac
    errors.add(:costo_unitario_funcional_snapshot, 'debe conservar el costo unitario WAC histórico de la asignación.') unless
      costo_unitario_funcional_snapshot.to_d == asignacion.costo_unitario_funcional_snapshot.to_d
    errors.add(:contabilidad_habilitada_snapshot, 'debe coincidir con el snapshot de la asignación original.') unless
      contabilidad_habilitada_snapshot == asignacion.contabilidad_habilitada_snapshot
    nc = asignacion_faltante_nota_credito
    errors.add(:valor_wac_snapshot, 'debe coincidir con el valor asignado en la nota de crédito.') unless
      nc && nc.valor_wac_snapshot.to_d == valor_wac_snapshot.to_d

    if asignacion.contabilidad_habilitada_snapshot
      esperado_gl = prorrateo_acumulado(
        total: asignacion.valor_funcional_contable_snapshot.to_d,
        cantidad_total: asignacion.cantidad_base.to_d,
        escala: 6
      )
      errors.add(:valor_funcional_cogs_snapshot, 'debe prorratear el COGS histórico a seis decimales, con residuo en el último tramo.') unless
        esperado_gl && valor_funcional_cogs_snapshot.to_d == esperado_gl
      errors.add(:cuenta_contable_inventario_id, 'debe conservar la cuenta de inventario histórica.') unless
        cuenta_contable_inventario_id == asignacion.cuenta_contable_inventario_id
      errors.add(:cuenta_contable_costo_ventas_id, 'debe conservar la cuenta COGS histórica.') unless
        cuenta_contable_costo_ventas_id == asignacion.cuenta_contable_costo_ventas_id
      errors.add(:base, 'Debe conservar las dimensiones históricas de cuenta común y entidad de inventario/COGS.') unless
        cuenta_comun_inventario_snapshot == nc&.cuenta_comun_inventario_snapshot &&
        entidad_type_inventario_snapshot == nc&.entidad_type_inventario_snapshot &&
        entidad_id_inventario_snapshot == nc&.entidad_id_inventario_snapshot &&
        cuenta_comun_cogs_snapshot == nc&.cuenta_comun_cogs_snapshot &&
        entidad_type_cogs_snapshot == nc&.entidad_type_cogs_snapshot &&
        entidad_id_cogs_snapshot == nc&.entidad_id_cogs_snapshot
      errors.add(:valor_funcional_cogs_snapshot, 'debe coincidir con el importe asignado en la nota de crédito.') unless
        nc && nc.valor_funcional_cogs_snapshot.to_d == valor_funcional_cogs_snapshot.to_d
    else
      errors.add(:valor_funcional_cogs_snapshot, 'debe ser cero cuando la asignación original no tenía contabilidad.') unless
        valor_funcional_cogs_snapshot.to_d.zero?
      errors.add(:cuenta_contable_inventario_id, 'debe quedar vacío sin contabilidad en el origen.') if cuenta_contable_inventario_id.present?
      errors.add(:cuenta_contable_costo_ventas_id, 'debe quedar vacío sin contabilidad en el origen.') if cuenta_contable_costo_ventas_id.present?
    end
  end

  def movimientos_parciales_coherentes
    asignacion = asignacion_regularizacion_faltante
    asignacion_nc = asignacion_faltante_nota_credito
    fisico_original = asignacion_nc&.movimiento_fisico
    wac_original = asignacion_nc&.movimiento_wac
    fisico = movimiento_fisico
    wac = movimiento_wac
    nota = asignacion_faltante_nota_credito
    fisico_ok = fisico&.persisted? && fisico.reversion_asignacion_regularizacion_faltante_id == id &&
      fisico.reversa_de_id.nil? && fisico_original&.persisted? && fisico_original.reversa.blank? &&
      fisico.articulo_id == fisico_original.articulo_id &&
      fisico.origen_type == 'Nota' && fisico.origen_id == nota.nota_id &&
      fisico.origen_detalle_type == 'DetalleFacturaNota' && fisico.origen_detalle_id == nota.detalle_factura_nota_id &&
      fisico.evento == 'regularizacion_faltante_reversa_parcial' &&
      OperadoresMovimiento.return_operador(fisico.accion) == '-' &&
      fisico.cantidad_en_unidades.to_d == cantidad_base.to_d && fisico.fecha_efectiva&.to_date == fecha_efectiva.to_date
    wac_ok = wac&.persisted? && wac.reversion_asignacion_regularizacion_faltante_id == id &&
      wac.reversa_de_id.nil? && wac.tipo == 'reversa_parcial_regularizacion' && wac.direccion == 'salida' &&
      wac_original&.persisted? && wac_original.reverso.blank? &&
      wac.articulo_id == wac_original.articulo_id &&
      wac.origen_type == wac_original.origen_type && wac.origen_id == wac_original.origen_id &&
      wac.origen_detalle_type == wac_original.origen_detalle_type &&
      wac.origen_detalle_id == wac_original.origen_detalle_id &&
      wac.cantidad_base.to_d == cantidad_base.to_d && wac.valor_funcional.to_d == valor_wac_snapshot.to_d &&
      wac.costo_unitario_funcional.to_d == costo_unitario_funcional_snapshot.to_d &&
      wac.fecha_efectiva&.to_date == fecha_efectiva.to_date
    errors.add(:movimiento_fisico, 'debe ser el movimiento físico parcial exacto de esta reversion; no una reversa total genérica.') unless fisico_ok
    errors.add(:movimiento_wac, 'debe ser el movimiento WAC parcial exacto de esta reversion; no una reversa total genérica.') unless wac_ok
  end

  def posting_sellado_coherente
    return unless contabilidad_habilitada_snapshot

    posting = contabilizacion_automatica
    asiento = cabeza_asiento_contable
    consistente = posting&.persisted? && posting.cabeza_asiento_contable_id == asiento&.id &&
      cuenta_contable_inventario&.persisted? && cuenta_contable_costo_ventas&.persisted? &&
      self.class.posting_reversa_nota_exacta?(asignacion_faltante_nota_credito, posting)
    errors.add(:contabilizacion_automatica, 'debe demostrar el asiento inverso histórico exacto de COGS/inventario.') unless consistente
  end

  def prorrateo_acumulado(total:, cantidad_total:, escala:)
    return nil unless cantidad_total.positive?

    scope = self.class.where(asignacion_regularizacion_faltante_id: asignacion_regularizacion_faltante_id, estado: 'sellada')
    scope = scope.where.not(id: id) if id.present?
    filas = scope.order(:id).to_a
    cantidad_previa = filas.sum { |fila| fila.cantidad_base.to_d }
    importe_previo = filas.sum do |fila|
      escala == 8 ? fila.valor_wac_snapshot.to_d : fila.valor_funcional_cogs_snapshot.to_d
    end
    return nil if cantidad_previa + cantidad_base.to_d > cantidad_total

    objetivo = if cantidad_previa + cantidad_base.to_d == cantidad_total
      total
    else
      (total * (cantidad_previa + cantidad_base.to_d) / cantidad_total).round(escala, BigDecimal::ROUND_HALF_UP)
    end
    objetivo - importe_previo
  end

  def permitir_solo_sellado_atomico
    sellado_unico = estado_was == 'pendiente' && estado == 'sellada' &&
      Thread.current[self.class::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[self.class::LOCK_GLOBAL_KEY] == true &&
      ActiveRecord::Base.connection.transaction_open?
    return if sellado_unico

    bloquear_mutacion
  end

  def bloquear_mutacion
    errors.add(:base, 'El historial de reversas parciales es append-only y no se puede modificar ni borrar.')
    throw :abort
  end

  def bloquear_borrado
    bloquear_mutacion
  end
end
