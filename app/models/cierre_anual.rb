class CierreAnual < ApplicationRecord
  self.table_name = 'cierres_anuales'

  ACCIONES = %w[close_year reopen_year reverse_close].freeze
  ESTADOS = %w[procesando cerrado reabierto ajuste_registrado].freeze

  belongs_to :periodo_fiscal
  belongs_to :actor, class_name: 'User'
  belongs_to :reversa_de, class_name: 'CierreAnual', optional: true
  has_many :reversiones, class_name: 'CierreAnual', foreign_key: :reversa_de_id, inverse_of: :reversa_de
  has_many :asientos_cierre,
    -> { where(operacion_cierre_anual: %w[cierre_nominal cierre_acumulacion]) },
    class_name: 'CabezaAsientoContable', foreign_key: :cierre_anual_id
  has_many :asientos_reverso,
    -> { where(operacion_cierre_anual: %w[reverso_nominal reverso_acumulacion]) },
    class_name: 'CabezaAsientoContable', foreign_key: :cierre_anual_id

  validates :generacion, numericality: { only_integer: true, greater_than: 0 }
  validates :request_key, :request_fingerprint, :motivo, :fecha_aplicacion, presence: true
  validates :accion, inclusion: { in: ACCIONES }
  validates :estado, inclusion: { in: ESTADOS }
  validates :request_key, uniqueness: { scope: :periodo_fiscal_id }

  before_update :permitir_solo_completar_operacion
  before_destroy :bloquear_eliminacion

  def completar!(estado:)
    @completando_operacion = true
    update!(estado: estado)
  ensure
    @completando_operacion = false
  end

  def completada?
    estado != 'procesando'
  end

  private

  def permitir_solo_completar_operacion
    cambios = changes_to_save.except('updated_at')
    permitido = @completando_operacion && estado_in_database == 'procesando' && cambios.keys == ['estado'] && ESTADOS.include?(estado) && estado != 'procesando'
    return if permitido

    errors.add(:base, 'La auditoría del cierre anual es inmutable una vez completada.')
    throw(:abort)
  end

  def bloquear_eliminacion
    errors.add(:base, 'Los registros de cierre anual no se pueden eliminar.')
    throw(:abort)
  end
end
