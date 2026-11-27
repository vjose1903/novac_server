class DetalleProduccion < ApplicationRecord
  belongs_to :produccion
  belongs_to :articulo
  has_many :ingredientes_produccion, class_name: 'DetalleProduccionIngrediente', dependent: :destroy

  validates :articulo,    presence: { :message => 'Articulo no puede estar vacío.' }
  validates :medida,      presence: { :message => 'Medida de los ingredientes no puede estar vacia.' }
  validates :cantidad,    presence: { :message => 'Cantidad de los ingredientes no puede estar vacío.' }, numericality: { greater_than: 0, :message => 'La cantidad de los ingredientes debe de ser mayor a 0.' }

  validates :cantidad_en_unidades, presence: { message: 'La cantidad producida en unidades no puede estar vacía.' }, numericality: { greater_than: 0, message: 'La cantidad producida debe ser mayor a 0.' }

  def self.build_with_ingredients!(payload, padre)
    payload = payload.with_indifferent_access
    ingredients_payload = payload[:ingredientes]
    raise ProductionStockError, 'Debe especificar los ingredientes para guardar la producción.' unless ingredients_payload.is_a?(Array) && ingredients_payload.any?

    detalle = padre.detalles_produccion.create!(
      articulo_id: payload[:articulo_id],
      cantidad: payload[:cantidad],
      cantidad_en_unidades: payload[:cantidad_en_unidades],
      medida: payload[:medida]
    )

    ingredients_payload.each do |item|
      item = item.with_indifferent_access
      articulo_combo = item[:articulo_combo]
      articulo_id = item[:articulo_combo_id] || (articulo_combo.respond_to?(:key?) ? articulo_combo[:id] || articulo_combo['id'] : nil)
      cantidad = item[:cantidad_en_unidades]
      raise ProductionStockError, 'Cada ingrediente debe tener artículo y cantidad en unidades.' if articulo_id.blank? || cantidad.blank? || cantidad.to_d <= 0

      articulo = Articulo.find_by(id: articulo_id)
      raise ProductionStockError, "Ingrediente con id #{articulo_id} no encontrado." unless articulo
      ensure_inventory_article!(articulo)

      detalle.ingredientes_produccion.create!(
        articulo: articulo,
        cantidad_en_unidades: cantidad,
        medida: 'Unidad'
      )
    end

    detalle
  end

  def apply_inventory_movements!
    ensure_inventory_article!(articulo)
    ingredientes_produccion.includes(:articulo).each do |ingredient|
      apply_physical_movement!(ingredient.articulo, ingredient.cantidad_en_unidades, '-', "Consumo de ingrediente en producción ##{produccion_id}", produccion.fecha_equivalente)
    end
    apply_physical_movement!(articulo, cantidad_en_unidades, '+', "Ingreso de producto terminado por producción ##{produccion_id}", produccion.fecha_equivalente)
  end

  def reverse_inventory_movements!
    ensure_inventory_article!(articulo)
    ingredientes_produccion.includes(:articulo).each do |ingredient|
      ensure_inventory_article!(ingredient.articulo)
      apply_physical_movement!(ingredient.articulo, ingredient.cantidad_en_unidades, '+', "Reverso de ingrediente en producción ##{produccion_id}", produccion.fecha_equivalente)
    end
    apply_physical_movement!(articulo, cantidad_en_unidades, '-', "Reverso de producto terminado por producción ##{produccion_id}", produccion.fecha_equivalente)
  end

  def has_inventory_snapshot?
    ingredientes_produccion.exists?
  end

  def as_json(options = {})
    super(options).merge(
      'ingredientes' => ingredientes_produccion.map do |item|
        {
          articulo_combo_id: item.articulo_id,
          articulo_combo: { id: item.articulo_id },
          cantidad_en_unidades: item.cantidad_en_unidades,
          medida: item.medida
        }
      end
    )
  end

  def self.ensure_inventory_article!(articulo)
    tipo = articulo.tipo_articulo
    raise ProductionStockError, "El artículo #{articulo.nombre} no es inventariable." if articulo.nombre == 'Transporte' || tipo.tipo == TipoArticuloType.servicio
  end

  def self.apply_physical_movement!(articulo, cantidad, operador, motivo, fecha)
    movimiento = {
      'articulo_id' => articulo.id,
      'cantidad' => cantidad,
      'cantidad_en_unidades' => cantidad,
      'medida' => 'Unidad',
      'motivo' => motivo,
      'tipo_salida' => 'produccion'
    }
    result = MovimientosInventario.movimientos_de_inventario(
      movimiento,
      operador,
      fecha,
      'movimiento',
      {}
    )
    raise ProductionStockError, result.get_msgs.to_a.join(' ') unless result.status_valid
  end

  private

  def ensure_inventory_article!(item)
    self.class.ensure_inventory_article!(item)
  end

  def apply_physical_movement!(item, cantidad, operador, motivo, fecha)
    self.class.apply_physical_movement!(item, cantidad, operador, motivo, fecha)
  end
end
