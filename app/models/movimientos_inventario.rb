class MovimientosInventario < ApplicationRecord
  belongs_to :articulo
  belongs_to :user
  belongs_to :origen, polymorphic: true, optional: true
  belongs_to :origen_detalle, polymorphic: true, optional: true
  belongs_to :reversa_de, class_name: 'MovimientosInventario', optional: true
  has_one :reversa, class_name: 'MovimientosInventario', foreign_key: :reversa_de_id, dependent: :restrict_with_error
  belongs_to :reversion_asignacion_regularizacion_faltante,
    class_name: 'ReversionAsignacionRegularizacionFaltante', optional: true
  belongs_to :asignacion_faltante_nota_credito,
    class_name: 'AsignacionFaltanteNotaCredito', optional: true

  before_destroy :prevenir_borrado_de_historial

  validates :request_key, uniqueness: true, allow_nil: true
  validates :request_fingerprint, presence: true, if: -> { request_key.present? }
  validates :evento, :fecha_efectiva, presence: true, if: -> { request_key.present? }
  validate :regularizacion_faltante_solo_por_flujo_interno, if: -> { evento == 'regularizacion_faltante' }
  validate :reversa_regularizacion_compra_solo_por_flujo_interno, if: -> { evento == 'regularizacion_faltante_reversa' }
  validate :reversa_parcial_regularizacion_solo_por_flujo_interno, if: -> { evento == 'regularizacion_faltante_reversa_parcial' }
  validate :asignacion_regularizada_solo_por_flujo_interno, if: -> { evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO }
  validate :devolucion_compra_nota_credito_verificada, if: -> { evento == 'nota_credito_compra_devolucion' }
  validate :reversa_devolucion_compra_nota_verificada, if: -> { evento == 'nota_credito_compra_reversa' }


  # --------------------------------------------------------------------------------------------------------------------------------

  def self.movimientos_de_inventario(movimiento, operador, fecha_movimiento, accion, padre, **metadata)
    Inventario::MovimientoFisico.aplicar(
      movimiento: movimiento,
      operador: operador,
      fecha_movimiento: fecha_movimiento,
      accion: accion,
      padre: padre,
      **metadata
    )
  end

  private

  def reversa_regularizacion_compra_solo_por_flujo_interno
    original = reversa_de
    asignacion = AsignacionRegularizacionFaltante.find_by(tipo: 'regularizacion', movimiento_fisico_id: original&.id)
    autorizado = Inventario::PoliticaFaltantes::HABILITADA && Thread.current[Inventario::ReversorFaltantesCompra::CONTEXTO] == true
    consistente = original&.evento == 'regularizacion_faltante' && original.reversa.blank? &&
      asignacion&.movimiento_wac&.reverso&.reversa_de_id == asignacion&.movimiento_wac_id &&
      origen.is_a?(CabeceraFactura) && origen_detalle.is_a?(DetalleFactura) && original.origen == origen &&
      original.origen_detalle == origen_detalle && origen_detalle.cabecera_factura_id == origen.id &&
      original.articulo_id == articulo_id && original.cantidad_en_unidades.to_d == cantidad_en_unidades.to_d &&
      OperadoresMovimiento.return_operador(accion) == '+' && fecha_efectiva.to_date >= original.fecha_efectiva.to_date
    errors.add(:base, 'La reversa física debe compensar una regularización de compra exacta.') unless autorizado && consistente
  end

  def regularizacion_faltante_solo_por_flujo_interno
    habilitado = AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
      Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true
    identidad_compra = origen.is_a?(CabeceraFactura) && origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
      origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id && origen_detalle.articulo_id == articulo_id
    errors.add(:base, 'La salida física de regularización exige el gate interno y una línea de compra exacta.') unless
      habilitado && identidad_compra && OperadoresMovimiento.return_operador(accion) == '-'
  end

  def reversa_parcial_regularizacion_solo_por_flujo_interno
    reversion = reversion_asignacion_regularizacion_faltante
    nota = origen
    detalle = origen_detalle
    asignacion_nc = reversion&.asignacion_faltante_nota_credito
    asignacion_regularizacion = reversion&.asignacion_regularizacion_faltante
    movimiento_original = asignacion_nc&.movimiento_fisico
    autorizada = ReversionAsignacionRegularizacionFaltante::HABILITADA &&
      Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] == true
    consistente = autorizada && reversion&.persisted? && reversion.estado == 'pendiente' &&
      nota.is_a?(Nota) && nota.persisted? && nota.tipo_factura_id.to_i == TiposNotasId.credito&.to_i &&
      nota.serie.to_s != SerieFactura.electronica.to_s && detalle.is_a?(DetalleFacturaNota) &&
      detalle.factura_aplicada&.nota_id == nota.id && asignacion_nc&.nota_id == nota.id &&
      asignacion_nc.detalle_factura_nota_id == detalle.id && asignacion_nc.segmento == 'regularizado' &&
      asignacion_regularizacion&.tipo == 'regularizacion' && asignacion_regularizacion.reversa.blank? &&
      asignacion_nc.asignacion_regularizacion_faltante_id == asignacion_regularizacion.id &&
      reversion.cantidad_base.to_d == cantidad_en_unidades.to_d && reversion.fecha_efectiva.to_date == fecha_efectiva.to_date &&
      articulo_id == asignacion_regularizacion.faltante_inventario_valorizado.articulo_id &&
      movimiento_original&.persisted? && movimiento_original.evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
      movimiento_original.articulo_id == articulo_id && OperadoresMovimiento.return_operador(movimiento_original.accion) == '+' &&
      movimiento_original.reversa.blank? && movimiento_original.cantidad_en_unidades.to_d == cantidad_en_unidades.to_d &&
      detalle.articulo_id == articulo_id && OperadoresMovimiento.return_operador(accion) == '-' &&
      reversa_de_id.nil? && origen_type == 'Nota' && origen_id == nota.id &&
      origen_detalle_type == 'DetalleFacturaNota' && origen_detalle_id == detalle.id
    errors.add(:base, 'La reversa física parcial debe corresponder a una asignación regularizada exacta y al gate interno.') unless consistente
  end

  def prevenir_borrado_de_historial
    errors.add(:base, 'Los movimientos de inventario son parte del historial y no se pueden borrar.')
    throw :abort
  end

  def devolucion_compra_nota_credito_verificada
    wac = origen_detalle&.movimiento_wac_devolucion
    consistente = origen.is_a?(NotaCreditoCompra) && origen.persisted? &&
      origen_detalle.is_a?(DetalleNotaCreditoCompra) && origen_detalle.nota_credito_compra_id == origen.id &&
      origen_detalle.naturaleza == 'devolucion_fisica' && origen_detalle.articulo_id == articulo_id &&
      origen_detalle.cantidad_base.to_d == cantidad_en_unidades.to_d && wac&.tipo == 'devolucion_compra' &&
      wac.origen_id == origen.id && wac.origen_detalle_id == origen_detalle.id &&
      OperadoresMovimiento.return_operador(accion) == '-'
    errors.add(:base, 'La salida física de devolución de compra debe enlazarse a la nota, detalle y WAC exactos.') unless consistente
  end

  def reversa_devolucion_compra_nota_verificada
    original = reversa_de
    nota = origen
    detalle = origen_detalle
    wac_original = detalle&.movimiento_wac_devolucion
    consistente = original&.evento == 'nota_credito_compra_devolucion' && original.reversa.blank? &&
      nota.is_a?(NotaCreditoCompra) && detalle.is_a?(DetalleNotaCreditoCompra) &&
      original.origen_id.to_s == nota.id.to_s && original.origen_detalle_id.to_s == detalle.id.to_s &&
      articulo_id == original.articulo_id && cantidad_en_unidades.to_d == original.cantidad_en_unidades.to_d &&
      wac_original&.reverso.present? && OperadoresMovimiento.return_operador(accion) == '+'
    errors.add(:base, 'La entrada física de reversa debe compensar la devolución y su WAC exactos.') unless consistente
  end

  def asignacion_regularizada_solo_por_flujo_interno
    asignacion = asignacion_faltante_nota_credito
    nota = origen
    detalle = origen_detalle
    autorizada = AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA &&
      Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] == true
    consistente = autorizada && asignacion&.persisted? && asignacion.estado == 'pendiente' &&
      asignacion.segmento == 'regularizado' && asignacion.tipo == 'asignacion' &&
      asignacion.nota_id == nota&.id && asignacion.detalle_factura_nota_id == detalle&.id &&
      asignacion.asignacion_regularizacion_faltante&.tipo == 'regularizacion' &&
      nota.is_a?(Nota) && nota.tipo_factura_id.to_i == TiposNotasId.credito&.to_i &&
      nota.serie.to_s != SerieFactura.electronica.to_s && detalle.is_a?(DetalleFacturaNota) &&
      detalle.factura_aplicada&.nota_id == nota.id && detalle.articulo_id == articulo_id &&
      articulo_id == asignacion.faltante_inventario_valorizado&.articulo_id &&
      OperadoresMovimiento.return_operador(accion) == '+' && reversa_de_id.nil? &&
      cantidad_en_unidades.to_d == asignacion.cantidad_base.to_d &&
      fecha_efectiva&.to_date == asignacion.fecha_efectiva.to_date &&
      origen_type == 'Nota' && origen_id == nota.id &&
      origen_detalle_type == 'DetalleFacturaNota' && origen_detalle_id == detalle.id &&
      reversion_asignacion_regularizacion_faltante_id.nil?
    errors.add(:base, 'La entrada física de asignación regularizada exige su fila pendiente, nota normal y detalle exactos bajo el gate interno.') unless consistente
  end
end
