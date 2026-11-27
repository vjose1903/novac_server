class MovimientosInventario < ApplicationRecord
  belongs_to :articulo
  belongs_to :user
  belongs_to :origen, polymorphic: true, optional: true
  belongs_to :origen_detalle, polymorphic: true, optional: true
  belongs_to :reversa_de, class_name: 'MovimientosInventario', optional: true
  has_one :reversa, class_name: 'MovimientosInventario', foreign_key: :reversa_de_id, dependent: :restrict_with_error

  before_destroy :prevenir_borrado_de_historial

  validates :request_key, uniqueness: true, allow_nil: true
  validates :request_fingerprint, presence: true, if: -> { request_key.present? }
  validates :evento, :fecha_efectiva, presence: true, if: -> { request_key.present? }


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

  def prevenir_borrado_de_historial
    errors.add(:base, 'Los movimientos de inventario son parte del historial y no se pueden borrar.')
    throw :abort
  end
end
