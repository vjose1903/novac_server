class MovimientosInventario < ApplicationRecord
  belongs_to :articulo
  belongs_to :user
  before_destroy :prevenir_borrado_de_historial

  # --------------------------------------------------------------------------------------------------------------------------------

  def self.movimientos_de_inventario(movimiento, operador, fecha_movimiento, accion, padre )
    Inventario::MovimientoFisico.aplicar(
      movimiento: movimiento,
      operador: operador,
      fecha_movimiento: fecha_movimiento,
      accion: accion,
      padre: padre
    )
  end

  private

  def prevenir_borrado_de_historial
    errors.add(:base, 'Los movimientos de inventario son parte del historial y no se pueden borrar.')
    throw :abort
  end
end
