class FaltanteInventarioValorizado < ApplicationRecord
  self.table_name = 'faltantes_inventario_valorizados'
  TIPOS = %w[faltante reversa].freeze
  NOTA_CREDITO_BLOQUEADA_MESSAGE = 'No se puede crear, aplicar ni anular esta nota de crédito: la factura tiene un faltante de inventario registrado. Una reversa genérica no vincula la nota con sus tramos; complete la integración de notas y faltantes antes de continuar.'.freeze
  SNAPSHOT_CUENTA_COGS = %i[
    contabilidad_habilitada_snapshot cuenta_contable_costo_ventas_id cuenta_contable_costo_ventas_control_id
    entidad_cuenta_contable_costo_ventas_id configuracion_entidad_cuenta_costo_ventas_id
    agrupacion_costo_ventas_snapshot cuenta_comun_costo_ventas_snapshot
    cuenta_costo_ventas_origen_type_snapshot cuenta_costo_ventas_origen_id_snapshot
    cuenta_costo_ventas_categoria_type_snapshot cuenta_costo_ventas_categoria_id_snapshot
    configuracion_entidad_cuenta_key_snapshot plantilla_costo_ventas_id
    plantilla_costo_ventas_key_snapshot plantilla_costo_ventas_version_snapshot
    linea_plantilla_costo_ventas_id
  ].freeze

  belongs_to :articulo
  belongs_to :movimiento_fisico, class_name: 'MovimientosInventario'
  belongs_to :movimiento_wac, class_name: 'MovimientoInventarioValorizado', optional: true
  belongs_to :user
  belongs_to :origen, polymorphic: true
  belongs_to :origen_detalle, polymorphic: true
  belongs_to :reversa_de, class_name: 'FaltanteInventarioValorizado', optional: true
  belongs_to :cuenta_contable_costo_ventas, class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_costo_ventas_control, class_name: 'CuentaContable', optional: true
  belongs_to :entidad_cuenta_contable_costo_ventas, class_name: 'EntidadCuentaContable', optional: true
  belongs_to :configuracion_entidad_cuenta_costo_ventas, class_name: 'ConfiguracionEntidadCuenta', optional: true
  belongs_to :plantilla_costo_ventas, class_name: 'PlantillaAsientoAutomatico', optional: true
  belongs_to :linea_plantilla_costo_ventas, class_name: 'LineaPlantillaAsientoAutomatico', optional: true
  has_many :reversas, class_name: 'FaltanteInventarioValorizado', foreign_key: :reversa_de_id,
    dependent: :restrict_with_error
  has_many :asignaciones_regularizacion, class_name: 'AsignacionRegularizacionFaltante',
    dependent: :restrict_with_error
  has_many :asignaciones_nota_credito, class_name: 'AsignacionFaltanteNotaCredito',
    dependent: :restrict_with_error

  def self.facturas_venta_con_faltantes?(factura_ids)
    ids = Array(factura_ids).compact.map(&:to_i).select(&:positive?).uniq
    return false if ids.empty?

    where(tipo: 'faltante', origen_type: 'CabeceraFactura', origen_id: ids).exists?
  end

  validates :fecha_efectiva, :cantidad_solicitada_base, :cantidad_cubierta_fisica_base, :cantidad_faltante_base,
    :politica_snapshot, :orden_regularizacion_snapshot, :tratamiento_cierre_snapshot, :tipo,
    :request_key, :request_fingerprint, presence: true
  validates :tipo, inclusion: { in: TIPOS }
  validates :politica_snapshot, inclusion: { in: %w[permitir_costo_provisional_cero permitir_con_ultimo_costo] }
  validates :orden_regularizacion_snapshot,
    inclusion: { in: ConfiguracionInventarioCosteo::ORDEN_REGULARIZACION_FALTANTES }
  validates :tratamiento_cierre_snapshot,
    inclusion: { in: ConfiguracionInventarioCosteo::TRATAMIENTO_FALTANTES_CIERRE }
  validates :request_key, uniqueness: true
  validates :movimiento_fisico_id, uniqueness: true, if: -> { tipo == 'faltante' }
  validates :cantidad_solicitada_base, numericality: { greater_than: 0 }, if: -> { tipo == 'faltante' }
  validates :cantidad_solicitada_base, numericality: { equal_to: 0 }, if: -> { tipo == 'reversa' }
  validates :cantidad_cubierta_fisica_base, numericality: { greater_than_or_equal_to: 0 }, if: -> { tipo == 'faltante' }
  validates :cantidad_cubierta_fisica_base, numericality: { equal_to: 0 }, if: -> { tipo == 'reversa' }
  validates :cantidad_faltante_base, numericality: { greater_than: 0 }
  validates :cantidad_wac_cubierta_base, presence: true, if: -> { tipo == 'faltante' && new_record? }
  validates :cantidad_wac_cubierta_base, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validate :identidad_movimiento_fisico
  validate :cantidades_coherentes
  validate :snapshot_cuenta_cogs_coherente
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def identidad_movimiento_fisico
    return unless movimiento_fisico && articulo_id && fecha_efectiva && origen && origen_detalle

    operador_esperado = tipo == 'reversa' ? '+' : '-'
    consistente = movimiento_fisico.articulo_id == articulo_id &&
      OperadoresMovimiento.return_operador(movimiento_fisico.accion) == operador_esperado &&
      movimiento_fisico.fecha_efectiva&.to_date == fecha_efectiva.to_date &&
      origen_detalle.respond_to?(:articulo_id) && origen_detalle.articulo_id == articulo_id
    consistente &&= movimiento_fisico.origen_type == origen_type && movimiento_fisico.origen_id == origen_id &&
      movimiento_fisico.origen_detalle_type == origen_detalle_type && movimiento_fisico.origen_detalle_id == origen_detalle_id
    if tipo == 'faltante' && cantidad_wac_cubierta_base.present?
      cantidad_wac = cantidad_wac_cubierta_base.to_d
      wac = movimiento_wac
      consistente &&= cantidad_wac == movimiento_fisico.cantidad_en_unidades.to_d
      if cantidad_wac.zero?
        consistente &&= wac.nil?
      else
        consistente &&= wac&.persisted? && wac.tipo == 'venta' && wac.direccion == 'salida' &&
          wac.articulo_id == articulo_id && wac.cantidad_base.to_d == cantidad_wac &&
          wac.fecha_efectiva&.to_date == fecha_efectiva.to_date &&
          wac.origen_type == origen_type && wac.origen_id == origen_id &&
          wac.origen_detalle_type == origen_detalle_type && wac.origen_detalle_id == origen_detalle_id
      end
    end
    errors.add(:movimiento_fisico, 'debe coincidir con el artículo, documento, detalle, dirección y fecha del registro.') unless consistente
    if tipo == 'reversa'
      validar_reversa
    elsif reversa_de_id.present?
      errors.add(:reversa_de, 'solo se permite en un registro de tipo reversa.')
    end
  end

  def cantidades_coherentes
    return if movimiento_fisico.blank? || origen_detalle.blank? || cantidad_solicitada_base.blank? ||
      cantidad_cubierta_fisica_base.blank? || cantidad_faltante_base.blank?

    if tipo == 'reversa'
      errors.add(:cantidad_solicitada_base, 'debe quedar en cero en una reversa.') unless cantidad_solicitada_base.to_d.zero?
      errors.add(:cantidad_cubierta_fisica_base, 'debe quedar en cero en una reversa.') unless cantidad_cubierta_fisica_base.to_d.zero?
      errors.add(:cantidad_faltante_base, 'debe indicar la cantidad de faltante que se revierte.') unless cantidad_faltante_base.to_d.positive?
      errors.add(:movimiento_fisico, 'debe reflejar exactamente la cantidad de faltante revertida.') unless
        cantidad_faltante_base.to_d == movimiento_fisico.cantidad_en_unidades.to_d
      return
    end

    solicitada = cantidad_solicitada_base.to_d
    cubierta = cantidad_cubierta_fisica_base.to_d
    cubierta_wac = cantidad_wac_cubierta_base&.to_d
    faltante = cantidad_faltante_base.to_d
    errors.add(:cantidad_solicitada_base, 'debe coincidir con la cantidad solicitada en el detalle origen.') unless
      origen_detalle.respond_to?(:cantidad_en_unidades) && solicitada == origen_detalle.cantidad_en_unidades.to_d
    errors.add(:cantidad_cubierta_fisica_base, 'debe coincidir con la cantidad aplicada en el movimiento físico.') unless
      cubierta == movimiento_fisico.cantidad_en_unidades.to_d
    if cubierta_wac.nil?
      errors.add(:cantidad_faltante_base, 'debe ser el remanente positivo entre la cantidad solicitada y la cubierta física.') unless
        faltante.positive? && cubierta < solicitada && faltante == solicitada - cubierta
      return
    end

    errors.add(:cantidad_wac_cubierta_base, 'debe coincidir con la cantidad cubierta física tras conciliar ambos saldos.') unless
      cubierta_wac == cubierta
    errors.add(:cantidad_faltante_base, 'debe ser el remanente positivo entre la cantidad solicitada y la cobertura WAC conciliada.') unless
      faltante.positive? && cubierta_wac < solicitada && faltante == solicitada - cubierta_wac
  end

  def validar_reversa
    original = reversa_de
    reversas_previas = original&.reversas&.where.not(id: id)&.sum(:cantidad_faltante_base).to_d || 0.to_d
    regularizado_neto = if original&.persisted?
      AsignacionRegularizacionFaltante.where(faltante_inventario_valorizado_id: original.id).to_a.sum do |asignacion|
        asignacion.tipo == 'reversa' ? -asignacion.cantidad_base.to_d : asignacion.cantidad_base.to_d
      end
    else
      0.to_d
    end
    consistente = original&.persisted? && original.tipo == 'faltante' &&
      movimiento_fisico.reversa_de_id == original.movimiento_fisico_id &&
      reversa_fisica_wac_gl_verificada?(self) &&
      reversas_previas + cantidad_faltante_base.to_d <= original.cantidad_faltante_base.to_d - regularizado_neto
    unless consistente
      errors.add(:reversa_de, 'debe referirse a un faltante original y no puede revertir más unidades de las pendientes.')
      return
    end

    snapshots_coinciden = articulo_id == original.articulo_id &&
      politica_snapshot == original.politica_snapshot &&
      orden_regularizacion_snapshot == original.orden_regularizacion_snapshot &&
      tratamiento_cierre_snapshot == original.tratamiento_cierre_snapshot &&
      SNAPSHOT_CUENTA_COGS.all? { |campo| public_send(campo) == original.public_send(campo) }
    errors.add(:base, 'La reversa debe conservar artículo y snapshots de política del faltante original.') unless snapshots_coinciden

    errors.add(:cantidad_faltante_base, 'no puede revertir unidades que ya estén regularizadas por una recepción.') if
      reversas_previas + cantidad_faltante_base.to_d + regularizado_neto > original.cantidad_faltante_base.to_d
  end

  def snapshot_cuenta_cogs_coherente
    if contabilidad_habilitada_snapshot.nil?
      errors.add(:contabilidad_habilitada_snapshot, 'debe congelar si contabilidad estaba activa al registrar el faltante.') if new_record?
      return
    end

    if contabilidad_habilitada_snapshot == false
      campos_configurados = SNAPSHOT_CUENTA_COGS - [:contabilidad_habilitada_snapshot]
      errors.add(:base, 'Un snapshot sin contabilidad no puede guardar cuentas ni configuración COGS.') if
        campos_configurados.any? { |campo| !public_send(campo).nil? }
      return
    end

    errores_campo = {
      cuenta_contable_costo_ventas: cuenta_contable_costo_ventas,
      cuenta_contable_costo_ventas_control: cuenta_contable_costo_ventas_control,
      entidad_cuenta_contable_costo_ventas: entidad_cuenta_contable_costo_ventas,
      configuracion_entidad_cuenta_costo_ventas: configuracion_entidad_cuenta_costo_ventas,
      agrupacion_costo_ventas_snapshot: agrupacion_costo_ventas_snapshot,
      cuenta_costo_ventas_origen_type_snapshot: cuenta_costo_ventas_origen_type_snapshot,
      cuenta_costo_ventas_origen_id_snapshot: cuenta_costo_ventas_origen_id_snapshot,
      configuracion_entidad_cuenta_key_snapshot: configuracion_entidad_cuenta_key_snapshot,
      plantilla_costo_ventas: plantilla_costo_ventas,
      plantilla_costo_ventas_key_snapshot: plantilla_costo_ventas_key_snapshot,
      plantilla_costo_ventas_version_snapshot: plantilla_costo_ventas_version_snapshot,
      linea_plantilla_costo_ventas: linea_plantilla_costo_ventas
    }
    errores_campo.each do |campo, valor|
      errors.add(campo, 'es obligatorio cuando la contabilidad estaba activa.') if valor.blank?
    end
    errors.add(:cuenta_comun_costo_ventas_snapshot, 'debe guardar true o false cuando la contabilidad estaba activa.') unless
      [true, false].include?(cuenta_comun_costo_ventas_snapshot)
    return if errores_campo.values.any?(&:blank?)

    cuenta = cuenta_contable_costo_ventas
    control = cuenta_contable_costo_ventas_control
    mapping = entidad_cuenta_contable_costo_ventas
    configuracion = configuracion_entidad_cuenta_costo_ventas
    plantilla = plantilla_costo_ventas
    linea = linea_plantilla_costo_ventas
    grupo_cuenta = cuenta.grupo_cuenta
    grupo_control = control.grupo_cuenta
    consistente = cuenta.is_control == false && control.is_control == true && cuenta.cuenta_control_id == control.id &&
      cuenta.grupo_cuenta_id == control.grupo_cuenta_id && grupo_cuenta&.grupo == 5 && grupo_control&.grupo == 5 &&
      configuracion.entidad == 'articulo' && configuracion.key == 'costo_ventas' &&
      configuracion_entidad_cuenta_key_snapshot == configuracion.key &&
      mapping.configuracion_entidad_cuenta_id == configuracion.id && mapping.cuenta_contable_id == cuenta.id &&
      mapping.origen_entidad_type == cuenta_costo_ventas_origen_type_snapshot &&
      mapping.origen_entidad_id.to_s == cuenta_costo_ventas_origen_id_snapshot.to_s &&
      mapping.origen_entidad_type == 'Articulo' && mapping.origen_entidad_id == articulo_id &&
      mapping.tipo_agrupacion_contable == agrupacion_costo_ventas_snapshot &&
      mapping.is_comun == cuenta_comun_costo_ventas_snapshot &&
      mapping.origen_categoria_type == cuenta_costo_ventas_categoria_type_snapshot &&
      mapping.origen_categoria_id.to_s == cuenta_costo_ventas_categoria_id_snapshot.to_s &&
      plantilla.key == 'factura_venta_costo_ventas' &&
      plantilla_costo_ventas_key_snapshot == plantilla.key &&
      plantilla.version == plantilla_costo_ventas_version_snapshot &&
      linea.plantilla_asiento_automatico_id == plantilla.id && linea.configuracion_entidad_cuenta_id == configuracion.id &&
      linea.rol_contable_semantico == 'costo_ventas' && linea.error_rol_contable_semantico.nil? &&
      linea.ambito == 'detalle' && linea.lado == 'debito' && linea.importe_key == 'valor_funcional'
    consistente &&= if agrupacion_costo_ventas_snapshot == 'individual'
      cuenta_costo_ventas_categoria_type_snapshot.nil? && cuenta_costo_ventas_categoria_id_snapshot.nil?
    elsif agrupacion_costo_ventas_snapshot == 'categoria'
      cuenta_costo_ventas_categoria_type_snapshot == 'TipoArticulo' && cuenta_costo_ventas_categoria_id_snapshot.present?
    elsif agrupacion_costo_ventas_snapshot == 'sub_categoria'
      cuenta_costo_ventas_categoria_type_snapshot == 'SubTipoArticulo' && cuenta_costo_ventas_categoria_id_snapshot.present?
    else
      false
    end
    errors.add(:base, 'El snapshot COGS debe conservar una auxiliar de grupo 5 y su configuración, agrupación, origen y plantilla exactos.') unless consistente
  end

  def bloquear_mutacion
    errors.add(:base, 'El subledger de faltantes es append-only; use un registro de tipo reversa para cancelar unidades pendientes.')
    throw(:abort)
  end
end
