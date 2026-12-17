class DetalleProduccionIngrediente < ApplicationRecord
  self.table_name = 'detalles_produccion_ingredientes'

  belongs_to :detalle_produccion
  belongs_to :articulo

  validates :cantidad_en_unidades, presence: true, numericality: { greater_than: 0 }
  validates :medida, presence: true
  validates :cantidad_desperdicio, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validate :desperdicio_no_supera_consumo
  before_update :proteger_consumo_valorizado
  before_destroy :proteger_borrado_valorizado

  def registrar_valor_desperdicio!(valor)
    @registrando_desperdicio = true
    update!(valor_desperdicio_funcional: valor)
  ensure
    @registrando_desperdicio = false
  end

  def desperdicio_no_supera_consumo
    if cantidad_desperdicio && cantidad_desperdicio > cantidad_en_unidades.to_d
      errors.add(:cantidad_desperdicio, 'no puede superar el consumo del ingrediente.')
    end
    if detalle_produccion&.tratamiento_desperdicio.present? && cantidad_desperdicio.nil?
      errors.add(:cantidad_desperdicio, 'debe indicar el desperdicio, incluso si es cero.')
    end
  end

  private

  def proteger_consumo_valorizado
    cambios = changes_to_save.keys - %w[updated_at]
    return if cambios.empty?
    return if @registrando_desperdicio && cambios == ['valor_desperdicio_funcional'] && valor_desperdicio_funcional_in_database.nil?
    proteger_borrado_valorizado
  end

  def proteger_borrado_valorizado
    return unless MovimientoInventarioValorizado.exists?(origen_detalle_type: self.class.name, origen_detalle_id: id)

    errors.add(:base, 'El consumo valorizado es histórico; registre una reversa de producción.')
    throw(:abort)
  end
end
