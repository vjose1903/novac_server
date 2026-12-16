class ClasificacionFinancieraCuenta < ApplicationRecord
  self.table_name = 'clasificaciones_financieras_cuentas'

  FECHA_BASE_DEFAULT = Date.new(1, 1, 1).freeze

  ESTADO_RESULTADOS_CATEGORIAS = %w[
    heredar ingreso contraingreso costo contracosto gasto gasto_financiero
    otros_ingresos otros_gastos
  ].freeze
  BALANCE_CATEGORIAS = %w[heredar activo contraactivo pasivo patrimonio].freeze

  belongs_to :cuenta_contable
  belongs_to :actor, class_name: 'User', optional: true

  validates :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 500 }
  validates :cuenta_contable_id, uniqueness: { scope: :vigente_desde }
  validates :estado_resultados_categoria,
    inclusion: { in: ESTADO_RESULTADOS_CATEGORIAS }, allow_nil: true
  validates :balance_categoria, inclusion: { in: BALANCE_CATEGORIAS }, allow_nil: true
  validate :alguna_dimension_debe_ser_explicita
  validate :dimension_corresponde_al_tipo_de_cuenta
  validate :categoria_compatible_con_origen
  validate :actor_requerido_salvo_clasificacion_base

  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def alguna_dimension_debe_ser_explicita
    return if estado_resultados_categoria.present? || balance_categoria.present?

    errors.add(:base, 'Indique al menos una dimensión financiera; use “heredar” para dejar de sobrescribirla y continuar la herencia.')
  end

  def dimension_corresponde_al_tipo_de_cuenta
    case cuenta_contable&.tipo
    when 'N'
      unless estado_resultados_categoria.present? && balance_categoria.blank?
        errors.add(:base, 'Una cuenta nominal (tipo N) debe clasificarse solo en Estado de Resultados.')
      end
    when 'R'
      unless balance_categoria.present? && estado_resultados_categoria.blank?
        errors.add(:base, 'Una cuenta real (tipo R) debe clasificarse solo en Balance.')
      end
    else
      errors.add(:cuenta_contable, 'El tipo financiero de la cuenta no está soportado.')
    end
  end

  def categoria_compatible_con_origen
    categoria = estado_resultados_categoria || balance_categoria
    return if categoria.blank? || categoria == 'heredar'

    origen_esperado = {
      'ingreso' => 'C',
      'otros_ingresos' => 'C',
      'contracosto' => 'C',
      'contraingreso' => 'D',
      'costo' => 'D',
      'gasto' => 'D',
      'gasto_financiero' => 'D',
      'otros_gastos' => 'D',
      'activo' => 'D',
      'contraactivo' => 'C',
      'pasivo' => 'C',
      'patrimonio' => 'C'
    }[categoria]
    return if origen_esperado.nil?
    return if cuenta_contable&.origen == origen_esperado

    nombre_origen = origen_esperado == 'D' ? 'débito' : 'crédito'
    errors.add(:base, "La categoría “#{categoria}” requiere una cuenta de origen #{nombre_origen}.")
  end

  def actor_requerido_salvo_clasificacion_base
    return if actor_id.present?
    return if vigente_desde == FECHA_BASE_DEFAULT && motivo == 'Clasificación declarativa del catálogo estándar.'

    errors.add(:actor, 'Debe quedar registrado el usuario que realiza la clasificación.')
  end

  def rechazar_mutacion
    errors.add(:base, 'Las clasificaciones financieras son históricas; registre una nueva vigencia en lugar de modificarlas o eliminarlas.')
    throw(:abort)
  end
end
