require 'bigdecimal'

class MovimientoInventarioValorizado < ApplicationRecord
  self.table_name = 'movimientos_inventario_valorizados'
  TIPOS = %w[apertura compra reversa].freeze

  belongs_to :articulo
  belongs_to :apertura_inventario_detalle, inverse_of: :movimiento_inventario_valorizado, optional: true
  belongs_to :origen, polymorphic: true
  belongs_to :origen_detalle, polymorphic: true
  belongs_to :reversa_de, class_name: 'MovimientoInventarioValorizado', optional: true
  has_one :reverso, class_name: 'MovimientoInventarioValorizado', foreign_key: :reversa_de_id,
    inverse_of: :reversa_de, dependent: :restrict_with_error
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
  validate :apertura_debe_ser_entrada, if: -> { tipo == 'apertura' }
  validate :validar_identidad_reversa, if: -> { tipo == 'reversa' }
  validate :validar_cantidades_y_valores
  validate :validar_reversa_sin_tipo
  validate :validar_identidad_detalle_articulo
  before_update :bloquear_mutacion
  before_destroy :bloquear_mutacion

  private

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

  def validar_identidad_compra
    consistente = direccion == 'entrada' && origen.is_a?(CabeceraFactura) &&
      origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
      origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id &&
      origen_detalle.articulo_id == articulo_id && reversa_de_id.nil? && apertura_inventario_detalle_id.nil?
    return if consistente

    errors.add(:base, 'La identidad del movimiento valorizado de compra no coincide con su factura y línea.')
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
