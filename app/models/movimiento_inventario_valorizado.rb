class MovimientoInventarioValorizado < ApplicationRecord
  self.table_name = 'movimientos_inventario_valorizados'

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
  validates :tipo, inclusion: { in: ['apertura'] }
  validates :direccion, inclusion: { in: %w[entrada salida] }
  validates :cantidad_base, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_unitario_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :request_key, uniqueness: true
  validates :reversa_de_id, uniqueness: true, allow_nil: true
  validate :no_revertirse_a_si_mismo
  validate :validar_identidad_apertura, if: -> { tipo == 'apertura' }
  validate :apertura_debe_ser_entrada, if: -> { tipo == 'apertura' }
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
      (apertura_inventario_detalle_id.nil? || apertura_inventario_detalle_id == origen_detalle.id)
    return if consistente

    errors.add(:base, 'La identidad del movimiento de apertura no coincide con su detalle y artículo.')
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
