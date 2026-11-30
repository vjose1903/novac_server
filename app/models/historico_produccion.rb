class HistoricoProduccion < ApplicationRecord
  belongs_to :user
  belongs_to :articulo
  has_many :ingredientes, class_name: 'HistoricoProduccionIngrediente', dependent: :destroy

  validates :cantidad, presence: true, numericality: { greater_than: 0 }
  validates :medida, presence: true

  attr_accessor :actualizando_con_reversion, :destruyendo_con_reversion
  before_update :bloquear_actualizacion_directa, unless: :actualizando_con_reversion
  before_destroy :bloquear_destruccion_directa, unless: :destruyendo_con_reversion

  def as_json(options = {})
    options = options.deep_dup
    options[:except] = Array(options[:except]) | %i[idempotency_key request_fingerprint]
    super(options)
  end

  def save_inventory_snapshot!(payloads)
    normalized = validate_ingredient_payloads!(payloads)
    normalized.each do |item|
      ingredientes.create!(
        articulo_id: item[:articulo].id,
        cantidad_en_unidades: item[:cantidad_en_unidades],
        medida: item[:medida]
      )
    end
  end

  def self.article_ids_from_payload(payloads)
    return [] unless payloads.is_a?(Array)

    payloads.map do |payload|
      payload = payload.with_indifferent_access
      payload[:articulo_id] || payload[:articulo_combo_id] || begin
        nested = payload[:articulo_combo]
        nested.respond_to?(:key?) ? nested[:id] || nested['id'] : nil
      end
    end.compact.map(&:to_i)
  end

  def self.lock_stock_articles!(ids)
    ids = ids.compact.map(&:to_i).uniq.sort
    articles = Articulo.where(id: ids).order(:id).lock.to_a
    raise ProductionStockError, 'Uno o más artículos de la producción histórica no existen.' unless articles.map(&:id) == ids
  end

  def apply_inventory_movements!
    ensure_stock_article!(articulo)
    bloquear_si_articulos_valorizados!(articulos_involucrados)
    ingredientes.includes(:articulo).each do |item|
      apply_stock_movement!(item.articulo, item.cantidad_en_unidades, '-', "Consumo de ingrediente en producción histórica ##{id}")
    end
    apply_stock_movement!(articulo, cantidad, '+', "Ingreso histórico de producto terminado ##{id}")
  end

  def reverse_inventory_movements!
    raise ProductionStockError, 'El registro histórico no conserva los ingredientes para revertir el inventario.' unless ingredientes.exists?

    ensure_stock_article!(articulo)
    bloquear_si_articulos_valorizados!(articulos_involucrados)
    ingredientes.includes(:articulo).each do |item|
      ensure_stock_article!(item.articulo)
      apply_stock_movement!(item.articulo, item.cantidad_en_unidades, '+', "Reverso de ingrediente de producción histórica ##{id}")
    end
    apply_stock_movement!(articulo, cantidad, '-', "Reverso de ingreso histórico de producto terminado ##{id}")
  end

  private

  def bloquear_actualizacion_directa
    errors.add(:base, 'Los registros históricos de producción deben actualizarse mediante el flujo de reversión de inventario.')
    throw :abort
  end

  def bloquear_destruccion_directa
    errors.add(:base, 'Los registros históricos de producción deben eliminarse mediante el flujo de reversión de inventario.')
    throw :abort
  end

  def validate_ingredient_payloads!(payloads)
    raise ProductionStockError, 'Debe especificar los ingredientes para guardar el registro histórico.' unless payloads.is_a?(Array) && payloads.any?

    payloads.map do |payload|
      payload = payload.with_indifferent_access
      articulo_combo = payload[:articulo_combo]
      articulo_id = payload[:articulo_id] || payload[:articulo_combo_id] || (articulo_combo.respond_to?(:key?) ? articulo_combo[:id] || articulo_combo['id'] : nil)
      cantidad = payload[:cantidad_en_unidades] || payload[:cantidad]
      raise ProductionStockError, 'Cada ingrediente debe tener artículo y cantidad en unidades.' if articulo_id.blank? || cantidad.blank? || cantidad.to_d <= 0

      articulo_ingrediente = Articulo.find_by(id: articulo_id)
      raise ProductionStockError, "Ingrediente con id #{articulo_id} no encontrado." unless articulo_ingrediente
      DetalleProduccion.ensure_inventory_article!(articulo_ingrediente)
      { articulo: articulo_ingrediente, cantidad_en_unidades: cantidad, medida: 'Unidad' }
    end
  end

  def ensure_stock_article!(item)
    DetalleProduccion.ensure_inventory_article!(item)
  end

  def apply_stock_movement!(item, amount, operator, reason)
    DetalleProduccion.apply_physical_movement!(item, amount, operator, reason, created_at || Time.current)
  end

  def articulos_involucrados
    [articulo_id, *ingredientes.pluck(:articulo_id)].compact.uniq
  end

  def bloquear_si_articulos_valorizados!(ids)
    return unless MovimientoInventarioValorizado.where(articulo_id: ids).exists?

    raise ProductionStockError, 'La producción histórica no puede mover inventario de artículos con ledger WAC porque no cuenta con valoración ni asientos de transferencia.'
  end
end
