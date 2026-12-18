class FuenteAsientoInventarioCompra < ApplicationRecord
  self.table_name = 'fuentes_asiento_inventario_compras'

  EVENTOS_COMPRA = %w[
    factura_compra
    factura_compra_contado
    factura_compra_contado_efectivo
    factura_compra_credito_extranjera
  ].freeze

  belongs_to :movimiento_inventario_valorizado
  belongs_to :detalle_asiento_contable
  belongs_to :contabilizacion_automatica
  belongs_to :cabeza_asiento_contable, class_name: 'CabezaAsientoContable'
  belongs_to :cabecera_factura
  belongs_to :detalle_factura
  belongs_to :articulo
  belongs_to :cuenta_contable_auxiliar, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_control, class_name: 'CuentaContable'
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true

  validates :fecha_efectiva, :divisa_codigo_snapshot, :tasa_aplicada_snapshot,
    :tasa_fecha_aplicada_snapshot, :itbis_moneda_factura_snapshot,
    :valor_wac_snapshot, :valor_funcional_contable_snapshot, :plantilla_key, :plantilla_version,
    :configuracion_costeo_revision_snapshot, :revision, :request_key, :request_fingerprint, presence: true
  validates :movimiento_inventario_valorizado_id, :detalle_asiento_contable_id, :request_key, uniqueness: true
  validates :plantilla_key, inclusion: { in: EVENTOS_COMPRA }
  validates :itbis_recuperable_snapshot, inclusion: { in: %w[separar_credito_fiscal incluir_en_costo] }, allow_nil: true
  validates :itbis_incluido_en_costo_snapshot, inclusion: { in: [true, false] }
  validates :valor_wac_snapshot, numericality: { greater_than: 0 }
  validates :valor_funcional_contable_snapshot, numericality: { greater_than: 0 }
  validates :configuracion_costeo_revision_snapshot, numericality: { only_integer: true, greater_than: 0 }
  validate :fuentes_compra_coherentes
  validate :asiento_fuente_coherente
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def fuentes_compra_coherentes
    movimiento = movimiento_inventario_valorizado
    factura = cabecera_factura
    detalle = detalle_factura
    return unless movimiento && factura && detalle && articulo

    consistente = movimiento.tipo == 'compra' && movimiento.direccion == 'entrada' &&
      movimiento.origen_type == 'CabeceraFactura' && movimiento.origen_id == factura.id &&
      movimiento.origen_detalle_type == 'DetalleFactura' && movimiento.origen_detalle_id == detalle.id &&
      movimiento.articulo_id == articulo.id && detalle.cabecera_factura_id == factura.id &&
      detalle.articulo_id == articulo.id && factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
      movimiento.valor_funcional.to_d == valor_wac_snapshot.to_d &&
      valor_funcional_contable_snapshot.to_d == valor_wac_snapshot.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
      fecha_efectiva&.to_date == factura.fecha_equivalente&.to_date &&
      fecha_efectiva&.to_date == movimiento.fecha_efectiva&.to_date &&
      divisa_id == factura.divisa_id && divisa_codigo_snapshot == factura.divisa_codigo_snapshot &&
      tasa_cambio_id == factura.tasa_cambio_id && tasa_aplicada_snapshot.to_d == factura.tasa_aplicada.to_d &&
      tasa_fecha_aplicada_snapshot == factura.tasa_fecha_aplicada &&
      plantilla_key == contabilizacion_automatica&.evento_key &&
      plantilla_version == contabilizacion_automatica&.plantilla_version &&
      revision == contabilizacion_automatica&.revision
    errors.add(:base, 'La evidencia debe enlazar la entrada WAC, la factura/línea/artículo y los snapshots de moneda/tasa exactos.') unless consistente

    importe_itbis = detalle.itbis.to_d
    if importe_itbis.positive?
      errors.add(:itbis_recuperable_snapshot, 'debe guardar la política aplicada al ITBIS de esta compra.') if itbis_recuperable_snapshot.blank?
      errors.add(:itbis_moneda_factura_snapshot, 'debe coincidir con el ITBIS original de la línea.') unless
        itbis_moneda_factura_snapshot.to_d == importe_itbis
      errors.add(:itbis_incluido_en_costo_snapshot, 'debe reflejar la política histórica del ITBIS.') unless
        itbis_incluido_en_costo_snapshot == (itbis_recuperable_snapshot == 'incluir_en_costo')
    else
      errors.add(:itbis_recuperable_snapshot, 'debe quedar vacío si la línea no contiene ITBIS.') if itbis_recuperable_snapshot.present?
      errors.add(:itbis_moneda_factura_snapshot, 'debe ser cero si la línea no contiene ITBIS.') unless itbis_moneda_factura_snapshot.to_d.zero?
      errors.add(:itbis_incluido_en_costo_snapshot, 'debe ser false si la línea no contiene ITBIS.') unless itbis_incluido_en_costo_snapshot == false
    end
  end

  def asiento_fuente_coherente
    posting = contabilizacion_automatica
    asiento = cabeza_asiento_contable
    linea = detalle_asiento_contable
    return unless posting && asiento && linea

    origen_linea = linea.origen_type == 'CabeceraFactura' && linea.origen_id == cabecera_factura_id &&
      linea.origen_detalle_type == 'DetalleFactura' && linea.origen_detalle_id == detalle_factura_id &&
      linea.entidad_type == 'Articulo' && linea.entidad_id == articulo_id
    linea_contable = linea.rol_contable == 'inventario' && linea.valor_debito.to_d == valor_funcional_contable_snapshot.to_d &&
      linea.valor_credito.nil? && linea.cuenta_contable_auxiliar_id == cuenta_contable_auxiliar_id &&
      linea.cuenta_contable_control_id == cuenta_contable_control_id
    posting_contable = posting.procesada? && posting.procesada_historicamente? &&
      posting.origen_type == 'CabeceraFactura' && posting.origen_id == cabecera_factura_id &&
      posting.evento_key == plantilla_key && posting.revision == revision &&
      posting.cabeza_asiento_contable_id == asiento.id && asiento.estado && asiento.is_validated &&
      asiento.fecha_equivalente&.to_date == fecha_efectiva.to_date
    debitos_por_linea = asiento.detalles_asientos_contables.where(
      rol_contable: 'inventario', origen_type: 'CabeceraFactura', origen_id: cabecera_factura_id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_factura_id
    ).to_a

    errors.add(:detalle_asiento_contable, 'debe ser la única línea de débito inventario para la línea de compra.') unless
      debitos_por_linea.one? && debitos_por_linea.first.id == linea.id
    errors.add(:detalle_asiento_contable, 'debe ser una línea débito inventario exacta para la factura, línea y artículo.') unless origen_linea && linea_contable
    errors.add(:contabilizacion_automatica, 'debe ser el posting procesado y validado de esta factura de compra.') unless posting_contable
    errors.add(:cuenta_contable_auxiliar, 'debe coincidir con la cuenta auxiliar histórica de la línea.') unless
      linea.cuenta_contable_auxiliar_id == cuenta_contable_auxiliar_id &&
      cuenta_contable_auxiliar && cuenta_contable_auxiliar.is_control == false &&
      cuenta_contable_auxiliar.cuenta_control_id == cuenta_contable_control_id
    errors.add(:cuenta_contable_control, 'debe coincidir con la cuenta control histórica de la línea.') unless
      linea.cuenta_contable_control_id == cuenta_contable_control_id &&
      cuenta_contable_control && cuenta_contable_control.is_control == true
    grupo_control = cuenta_contable_control&.grupo_cuenta
    errors.add(:cuenta_contable_control, 'debe pertenecer al grupo 1 de activos para representar inventario.') unless
      grupo_control&.grupo.to_i == 1 && cuenta_contable_auxiliar&.grupo_cuenta_id == grupo_control.id

    plantilla = PlantillaAsientoAutomatico.find_by(key: plantilla_key, version: plantilla_version)
    lineas_rol = plantilla&.lineas_plantillas_asientos_automaticos&.to_a&.select do |linea_plantilla|
      linea_plantilla.rol_contable_semantico == 'inventario'
    end || []
    errors.add(:plantilla_key, 'debe conservar una única línea detalle débito WAC configurada por artículo/inventario.') unless
      lineas_rol.one? && lineas_rol.first.ambito == 'detalle' && lineas_rol.first.lado == 'debito' &&
      lineas_rol.first.importe_key == 'valor_funcional' && lineas_rol.first.omitir_si_cero == true &&
      lineas_rol.first.selector_tipo == 'entidad_configurada' && lineas_rol.first.selector_entidad == 'articulo' &&
      lineas_rol.first.selector_key == 'inventario'
  end

  def bloquear_mutacion
    errors.add(:base, 'La evidencia contable de compra es inmutable; debe conservarse como parte del historial.')
    throw(:abort)
  end
end
