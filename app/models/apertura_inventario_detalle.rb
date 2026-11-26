class AperturaInventarioDetalle < ApplicationRecord
  belongs_to :apertura_inventario, inverse_of: :detalles
  belongs_to :articulo
  has_one :movimiento_inventario_valorizado, dependent: :restrict_with_error

  validates :cantidad_base, :costo_unitario_funcional, :valor_funcional, presence: true
  validates :cantidad_base, numericality: { greater_than_or_equal_to: 0 }
  validates :costo_unitario_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :valor_funcional, numericality: { greater_than_or_equal_to: 0 }
  validates :existencia_snapshot, :articulo_updated_at_snapshot, presence: true
  validates :articulo_id, uniqueness: { scope: :apertura_inventario_id }
  validate :solo_borrador
  before_update :bloquear_actualizacion_fuera_de_borrador
  before_destroy :bloquear_eliminacion_aprobada

  private

  def solo_borrador
    return if estados_padres_persistidos.all? { |estado| estado == 'borrador' }

    errors.add(:base, 'Los detalles de una apertura aprobada son inmutables.')
  end

  def bloquear_eliminacion_aprobada
    return if estado_apertura_persistido == 'borrador'

    errors.add(:base, 'Los detalles de una apertura aprobada son inmutables.')
    throw(:abort)
  end

  def bloquear_actualizacion_fuera_de_borrador
    return if estados_padres_persistidos.all? { |estado| estado == 'borrador' }

    errors.add(:base, 'Los detalles de una apertura aprobada son inmutables.')
    throw(:abort)
  end

  def estado_apertura_persistido
    apertura_id = persisted? ? apertura_inventario_id_in_database : apertura_inventario_id
    return apertura_inventario&.estado if apertura_id.blank?

    AperturaInventario.where(id: apertura_id).lock(true).pick(:estado)
  end

  def estados_padres_persistidos
    estados = [estado_apertura_persistido]
    if persisted? && apertura_inventario_id != apertura_inventario_id_in_database
      estados << AperturaInventario.where(id: apertura_inventario_id).lock(true).pick(:estado)
    end
    estados
  end
end
