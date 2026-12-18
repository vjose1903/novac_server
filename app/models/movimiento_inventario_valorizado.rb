require 'bigdecimal'

class MovimientoInventarioValorizado < ApplicationRecord
  self.table_name = 'movimientos_inventario_valorizados'
  TIPOS = %w[apertura compra recepcion_compra venta ajuste_inicial ajuste_inventario devolucion_venta devolucion_compra transferencia_produccion regularizacion_faltante reversa reversa_parcial_regularizacion asignacion_faltante_regularizada].freeze

  belongs_to :articulo
  belongs_to :apertura_inventario_detalle, inverse_of: :movimiento_inventario_valorizado, optional: true
  belongs_to :origen, polymorphic: true
  belongs_to :origen_detalle, polymorphic: true
  belongs_to :reversa_de, class_name: 'MovimientoInventarioValorizado', optional: true
  belongs_to :movimiento_venta_origen, class_name: 'MovimientoInventarioValorizado', optional: true
  has_one :reverso, class_name: 'MovimientoInventarioValorizado', foreign_key: :reversa_de_id,
    inverse_of: :reversa_de, dependent: :restrict_with_error
  belongs_to :reversion_asignacion_regularizacion_faltante,
    class_name: 'ReversionAsignacionRegularizacionFaltante', optional: true
  belongs_to :asignacion_faltante_nota_credito, optional: true
  belongs_to :user

  validates :fecha_efectiva, :tipo, :cantidad_base, :costo_unitario_funcional,
    :valor_funcional, :request_key, :direccion, :request_fingerprint, presence: true
  validates :tipo, inclusion: { in: TIPOS }
  validates :direccion, inclusion: { in: %w[entrada salida] }
  validates :cantidad_base, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_unitario_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :request_key, uniqueness: true
  validates :reversa_de_id, uniqueness: true, allow_nil: true
  validate :no_revertirse_a_si_mismo
  validate :validar_identidad_apertura, if: -> { tipo == 'apertura' }
  validate :validar_identidad_compra, if: -> { tipo == 'compra' }
  validate :validar_identidad_recepcion_compra, if: -> { tipo == 'recepcion_compra' }
  validate :validar_identidad_venta, if: -> { tipo == 'venta' }
  validate :validar_identidad_ajuste_inicial, if: -> { tipo == 'ajuste_inicial' }
  validate :validar_identidad_ajuste_inventario, if: -> { tipo == 'ajuste_inventario' }
  validate :validar_identidad_devolucion_venta, if: -> { tipo == 'devolucion_venta' }
  validate :validar_identidad_devolucion_compra, if: -> { tipo == 'devolucion_compra' }
  validate :validar_identidad_transferencia_produccion, if: -> { tipo == 'transferencia_produccion' }
  validate :validar_identidad_regularizacion_faltante, if: -> { tipo == 'regularizacion_faltante' }
  validate :vinculo_reversa_parcial_solo_con_tipo
  validate :vinculo_asignacion_nc_solo_con_tipo
  validate :apertura_debe_ser_entrada, if: -> { tipo == 'apertura' }
  validate :validar_identidad_reversa, if: -> { tipo == 'reversa' }
  validate :validar_identidad_reversa_parcial_regularizacion, if: -> { tipo == 'reversa_parcial_regularizacion' }
  validate :validar_identidad_asignacion_faltante_regularizada, if: -> { tipo == 'asignacion_faltante_regularizada' }
  validate :validar_cantidades_y_valores
  validate :validar_reversa_sin_tipo
  validate :validar_identidad_detalle_articulo
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

  def validar_identidad_recepcion_compra
    detalle = origen_detalle
    consistente = direccion == 'entrada' && origen.is_a?(RecepcionCompra) && detalle.is_a?(RecepcionCompraDetalle) &&
      detalle.recepcion_compra_id == origen.id && detalle.articulo_id == articulo_id &&
      detalle.cantidad_base.to_d == cantidad_base.to_d && detalle.valor_funcional.to_d == valor_funcional.to_d &&
      detalle.costo_unitario_funcional.to_d == costo_unitario_funcional.to_d && reversa_de_id.nil? && apertura_inventario_detalle_id.nil?
    errors.add(:base, 'El movimiento WAC debe coincidir con la recepción de compra.') unless consistente
  end

  def validar_identidad_ajuste_inventario
    ajuste = origen
    consistente = ajuste.is_a?(AjusteInventario) && ajuste.estado == 'aprobada' &&
      origen_detalle == ajuste && ajuste.articulo_id == articulo_id && reversa_de_id.nil? &&
      !ajuste.diferencia.zero? && cantidad_base.to_d == ajuste.diferencia.abs &&
      direccion == (ajuste.diferencia.positive? ? 'entrada' : 'salida')
    errors.add(:base, 'El movimiento debe coincidir con el ajuste aprobado.') unless consistente
  end

  def no_revertirse_a_si_mismo
    return unless reversa_de_id.present? && reversa_de_id == id

    errors.add(:reversa_de_id, 'no puede referirse al mismo movimiento.')
  end

  def validar_identidad_apertura
    consistente = origen.is_a?(AperturaInventario) &&
      origen_detalle.is_a?(AperturaInventarioDetalle) &&
      origen_detalle.apertura_inventario_id == origen.id &&
      origen_detalle.articulo_id == articulo_id &&
      apertura_inventario_detalle_id == origen_detalle.id
    return if consistente

    errors.add(:base, 'La identidad del movimiento de apertura no coincide con su detalle y artículo.')
  end

  def validar_identidad_reversa
    original = reversa_de
    consistente = original.present? && original.tipo != 'reversa' && original.articulo_id == articulo_id &&
      original.origen_type == origen_type && original.origen_id == origen_id &&
      original.origen_detalle_type == origen_detalle_type && original.origen_detalle_id == origen_detalle_id &&
      original.direccion != direccion && original.cantidad_base == cantidad_base &&
      original.costo_unitario_funcional == costo_unitario_funcional && original.valor_funcional == valor_funcional &&
      apertura_inventario_detalle_id.nil?
    return if consistente

    errors.add(:base, 'La reversa debe coincidir exactamente con el movimiento valorizado original.')
  end

  def vinculo_reversa_parcial_solo_con_tipo
    if tipo == 'reversa_parcial_regularizacion'
      errors.add(:reversion_asignacion_regularizacion_faltante, 'es obligatorio para una reversa WAC parcial.') unless
        reversion_asignacion_regularizacion_faltante_id.present?
    elsif reversion_asignacion_regularizacion_faltante_id.present?
      errors.add(:reversion_asignacion_regularizacion_faltante, 'solo se permite en reversas WAC parciales de regularización.')
    end
  end

  def vinculo_asignacion_nc_solo_con_tipo
    if tipo == 'asignacion_faltante_regularizada'
      errors.add(:asignacion_faltante_nota_credito, 'es obligatorio para WAC de asignación regularizada.') unless
        asignacion_faltante_nota_credito_id.present?
    elsif asignacion_faltante_nota_credito_id.present?
      errors.add(:asignacion_faltante_nota_credito, 'solo se permite para WAC de asignación regularizada.')
    end
  end

  def validar_identidad_compra
    consistente = direccion == 'entrada' && origen.is_a?(CabeceraFactura) &&
      origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
      origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id &&
      origen_detalle.articulo_id == articulo_id && reversa_de_id.nil? && apertura_inventario_detalle_id.nil?
    return if consistente

    errors.add(:base, 'La identidad del movimiento valorizado de compra no coincide con su factura y línea.')
  end

  def validar_identidad_venta
    factura = origen.is_a?(CabeceraFactura) &&
      origen.tipo.to_s.downcase == 'venta' && !origen.is_adelantada? &&
      !origen.is_nota? && origen.pre_factura.blank? && origen_detalle.is_a?(DetalleFactura) &&
      origen_detalle.cabecera_factura_id == origen.id && origen_detalle.articulo_id == articulo_id
    conduce = origen.is_a?(CabeceraConduce) && origen_detalle.is_a?(DetalleConduce) &&
      origen_detalle.cabecera_conduce_id == origen.id && origen_detalle.articulo_id == articulo_id &&
      if origen_detalle.detalle_factura_id.nil?
        Inventario::ConducesIndependientesDisponibles.fuente_fisica_exacta?(origen_detalle, fecha: origen.fecha_equivalente)
      else
        factura_adelantada = origen_detalle.detalle_factura&.cabecera_factura
        origen_detalle.evento_salida_factura_adelantada == 'al_conducir' &&
          factura_adelantada&.estado? && factura_adelantada.is_adelantada? &&
          factura_adelantada.tipo.to_s.downcase == 'venta' &&
          factura_adelantada.evento_salida_factura_adelantada == 'al_conducir' &&
          origen_detalle.detalle_factura.articulo_id == articulo_id
      end
    consistente = direccion == 'salida' && (factura || conduce) &&
      reversa_de_id.nil? && apertura_inventario_detalle_id.nil?
    return if consistente

    errors.add(:base, 'La identidad de la salida valorizada no coincide con su factura o conduce verificable.')
  end

  def validar_identidad_ajuste_inicial
    consistente = direccion == 'entrada' && origen.is_a?(AjusteExistenciaInicial) &&
      origen.estado == 'aprobada' && origen.articulo_id == articulo_id &&
      origen_detalle.is_a?(AjusteExistenciaInicial) && origen_detalle.id == origen.id &&
      origen_detalle.articulo_id == articulo_id && reversa_de_id.nil? && apertura_inventario_detalle_id.nil?
    return if consistente

    errors.add(:base, 'La identidad del movimiento valorizado no coincide con el ajuste inicial aprobado.')
  end

  def validar_identidad_devolucion_venta
    original = movimiento_venta_origen
    detalle = origen_detalle
    nota = origen
    nota_credito = nota.is_a?(Nota) &&
      [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.include?(nota.tipo_factura_id) &&
      detalle.is_a?(DetalleFacturaNota) && detalle.factura_aplicada&.nota_id == nota.id &&
      detalle.articulo_id == articulo_id
    fuente_factura = nota_credito && detalle.factura_aplicada.cabecera_factura_id == detalle.detalle_factura&.cabecera_factura_id &&
      detalle.cantidad_en_unidades.to_d == cantidad_base.to_d && original&.persisted? && original.tipo == 'venta' &&
      original.direccion == 'salida' && original.articulo_id == articulo_id && original.origen_type == 'CabeceraFactura' &&
      original.origen_detalle_type == 'DetalleFactura' && original.origen_detalle_id == detalle.detalle_factura_id
    fuente_conduce_asignado = nota_credito &&
      detalle.factura_aplicada.cabecera_factura&.is_adelantada? &&
      detalle.factura_aplicada.cabecera_factura&.evento_salida_factura_adelantada == 'al_conducir' &&
      original&.persisted? && original.tipo == 'venta' && original.direccion == 'salida' && original.articulo_id == articulo_id &&
      original.origen_type == 'CabeceraConduce' && original.origen_detalle_type == 'DetalleConduce' &&
      AsignacionDespachoNotaCredito.exists?(
        detalle_factura_nota_id: detalle.id,
        detalle_conduce_id: original.origen_detalle_id,
        cantidad_base: cantidad_base
      )
    fuente_conduce_asignado ||= nota_credito && AsignacionDespachoNotaCredito.fuente_independiente_valida?(
      detalle: detalle, movimiento: original, articulo_id: articulo_id, cantidad: cantidad_base
    )
    consistente = direccion == 'entrada' && (fuente_factura || fuente_conduce_asignado) && reversa_de_id.nil? && apertura_inventario_detalle_id.nil?
    return if consistente

    errors.add(:base, 'La devolución valorizada no coincide con la nota, línea de venta y movimiento WAC original.')
  end

  def validar_identidad_devolucion_compra
    detalle = origen_detalle
    consistente = direccion == 'salida' && origen.is_a?(NotaCreditoCompra) &&
      detalle.is_a?(DetalleNotaCreditoCompra) && detalle.nota_credito_compra_id == origen.id &&
      detalle.naturaleza == 'devolucion_fisica' && detalle.articulo_id == articulo_id &&
      detalle.cantidad_base.to_d == cantidad_base.to_d &&
      detalle.movimiento_inventario_valorizado&.tipo == 'compra' &&
      detalle.movimiento_inventario_valorizado.direccion == 'entrada' &&
      detalle.movimiento_inventario_valorizado.articulo_id == articulo_id &&
      ((costo_unitario_funcional.to_d == detalle.costo_unitario_wac_funcional_snapshot.to_d &&
        valor_funcional.to_d == (costo_unitario_funcional.to_d * cantidad_base.to_d).round(Inventario::LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)) ||
        (valor_funcional.to_d.positive? && costo_unitario_funcional.to_d.positive?))
    errors.add(:base, 'La devolución de compra WAC debe coincidir con el detalle físico y su movimiento de compra de origen.') unless consistente
  end

  def validar_identidad_transferencia_produccion
    detalle_terminado = origen_detalle.is_a?(DetalleProduccion) && origen_detalle.produccion_id == origen_id &&
      origen_detalle.articulo_id == articulo_id && direccion == 'entrada'
    detalle_ingrediente = origen_detalle.is_a?(DetalleProduccionIngrediente) &&
      origen_detalle.detalle_produccion&.produccion_id == origen_id && origen_detalle.articulo_id == articulo_id && direccion == 'salida'
    consistente = origen.is_a?(Produccion) && (detalle_terminado || detalle_ingrediente) &&
      reversa_de_id.nil? && apertura_inventario_detalle_id.nil? && movimiento_venta_origen_id.nil?
    return if consistente

    errors.add(:base, 'La transferencia valorizada no coincide con la producción y su detalle de inventario.')
  end

  def validar_identidad_regularizacion_faltante
    fuente = if origen.is_a?(CabeceraFactura) && origen_detalle.is_a?(DetalleFactura)
      FuenteAsientoInventarioCompra.find_by(
        cabecera_factura_id: origen.id, detalle_factura_id: origen_detalle.id,
        articulo_id: articulo_id
      )
    end
    gate_abierto = AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
      Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true
    consistente = gate_abierto && direccion == 'salida' && fuente&.persisted? &&
      fuente.fecha_efectiva&.to_date == fecha_efectiva&.to_date &&
      fuente.movimiento_inventario_valorizado_id.present? &&
      fuente.cabecera_factura_id == origen_id && fuente.detalle_factura_id == origen_detalle_id &&
      apertura_inventario_detalle_id.nil? && reversa_de_id.nil? && movimiento_venta_origen_id.nil?
    errors.add(:base, 'La salida WAC de regularización requiere el gate interno y la fuente exacta de compra inventariable.') unless consistente
  end

  def validar_identidad_reversa_parcial_regularizacion
    reversion = reversion_asignacion_regularizacion_faltante
    asignacion_nc = reversion&.asignacion_faltante_nota_credito
    original = asignacion_nc&.movimiento_wac
    consistente = ReversionAsignacionRegularizacionFaltante::HABILITADA &&
      Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] == true &&
      reversion&.persisted? && reversion.estado == 'pendiente' &&
      reversion.contabilidad_habilitada_snapshot == asignacion_nc&.contabilidad_habilitada_snapshot &&
      asignacion_nc&.persisted? && asignacion_nc.estado == 'sellada' && asignacion_nc.segmento == 'regularizado' &&
      original&.persisted? && original.tipo == AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO && original.direccion == 'entrada' &&
      original.reverso.blank? && original.asignacion_faltante_nota_credito_id == asignacion_nc.id &&
      reversion.cantidad_base.to_d == cantidad_base.to_d &&
      reversion.costo_unitario_funcional_snapshot.to_d == costo_unitario_funcional.to_d &&
      reversion.valor_wac_snapshot.to_d == valor_funcional.to_d &&
      asignacion_nc.asignacion_regularizacion_faltante_id == reversion.asignacion_regularizacion_faltante_id &&
      articulo_id == original.articulo_id && origen_type == original.origen_type && origen_id == original.origen_id &&
      origen_detalle_type == original.origen_detalle_type && origen_detalle_id == original.origen_detalle_id &&
      direccion == 'salida' && reversa_de_id.nil? && apertura_inventario_detalle_id.nil? && movimiento_venta_origen_id.nil?
    errors.add(:base, 'La reversa parcial WAC requiere el gate interno y snapshots/movimiento original exactos.') unless consistente
  end

  def validar_identidad_asignacion_faltante_regularizada
    asignacion = asignacion_faltante_nota_credito
    nota = origen
    detalle = origen_detalle
    regularizacion = asignacion&.asignacion_regularizacion_faltante
    autorizado = AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA &&
      Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] == true &&
      Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] == true
    consistente = autorizado && asignacion&.persisted? && asignacion.estado == 'pendiente' &&
      asignacion.tipo == 'asignacion' && asignacion.segmento == 'regularizado' &&
      nota.is_a?(Nota) && nota.id == asignacion.nota_id && nota.tipo_factura_id.to_i == TiposNotasId.credito&.to_i &&
      nota.serie.to_s != SerieFactura.electronica.to_s && detalle.is_a?(DetalleFacturaNota) &&
      detalle.id == asignacion.detalle_factura_nota_id && detalle.factura_aplicada&.nota_id == nota.id &&
      detalle.articulo_id == articulo_id && regularizacion&.tipo == 'regularizacion' && regularizacion.reversa.blank? &&
      articulo_id == asignacion.faltante_inventario_valorizado&.articulo_id && direccion == 'entrada' &&
      cantidad_base.to_d == asignacion.cantidad_base.to_d &&
      costo_unitario_funcional.to_d == asignacion.costo_unitario_wac_snapshot.to_d &&
      valor_funcional.to_d == asignacion.valor_wac_snapshot.to_d &&
      fecha_efectiva&.to_date == asignacion.fecha_efectiva&.to_date && reversa_de_id.nil? &&
      apertura_inventario_detalle_id.nil? && movimiento_venta_origen_id.nil? &&
      reversion_asignacion_regularizacion_faltante_id.nil?
    errors.add(:base, 'El WAC de asignación NC regularizada requiere snapshot, identidad y gate interno exactos.') unless consistente
  end

  def validar_reversa_sin_tipo
    return if tipo == 'reversa' || reversa_de_id.nil?

    errors.add(:reversa_de_id, 'solo se permite en movimientos de tipo reversa.')
  end

  def validar_cantidades_y_valores
    if cantidad_base.to_d.zero?
      unless tipo == 'apertura' && costo_unitario_funcional.to_d.zero? && valor_funcional.to_d.zero?
        errors.add(:cantidad_base, 'solo puede ser cero en una apertura de valor cero.')
      end
      return
    end

    costo = costo_unitario_funcional.to_d
    valor = valor_funcional.to_d
    errors.add(:costo_unitario_funcional, 'debe ser mayor que cero cuando la cantidad es positiva.') unless costo.positive?
    errors.add(:valor_funcional, 'debe ser mayor que cero cuando la cantidad es positiva.') unless valor.positive?
    if tipo == 'reversa_parcial_regularizacion'
      reversion = reversion_asignacion_regularizacion_faltante
      errors.add(:valor_funcional, 'debe coincidir con el importe WAC histórico asignado a esta reversa.') unless
        reversion&.valor_wac_snapshot&.to_d == valor
      return
    elsif tipo == 'asignacion_faltante_regularizada'
      asignacion = asignacion_faltante_nota_credito
      errors.add(:valor_funcional, 'debe coincidir con el snapshot WAC de la asignación regularizada.') unless
        asignacion&.valor_wac_snapshot&.to_d == valor
      return
    end
    valor_esperado = (cantidad_base.to_d * costo).round(8, BigDecimal::ROUND_HALF_UP)
    errors.add(:valor_funcional, 'debe coincidir con la cantidad por el costo unitario redondeado a 8 decimales.') unless valor == valor_esperado
  end

  def validar_identidad_detalle_articulo
    return unless origen_detalle.respond_to?(:articulo_id)
    return if origen_detalle.articulo_id == articulo_id

    errors.add(:articulo_id, 'no coincide con el artículo del detalle origen.')
  end

  def apertura_debe_ser_entrada
    return if direccion == 'entrada'

    errors.add(:direccion, 'debe ser de entrada para una apertura inicial.')
  end

  def bloquear_mutacion
    errors.add(:base, 'Los movimientos valorizados son inmutables; corríjalos con un movimiento compensatorio.')
    throw(:abort)
  end
end
