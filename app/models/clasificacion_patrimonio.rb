class ClasificacionPatrimonio < ApplicationRecord
  self.table_name = 'clasificaciones_patrimonio'
  CATEGORIAS = %w[aporte distribucion resultado otro_resultado_integral transferencia otro].freeze

  belongs_to :cuenta_contable
  belongs_to :user
  validates :vigente_desde, :motivo, presence: true
  validates :motivo, length: { maximum: 500 }
  validates :categoria, inclusion: { in: CATEGORIAS }
  validates :cuenta_contable_id, uniqueness: { scope: :vigente_desde }
  validate :cuenta_auxiliar_real
  before_update :inmutable
  before_destroy :inmutable

  private

  def cuenta_auxiliar_real
    cuenta = cuenta_contable
    errors.add(:cuenta_contable, 'debe ser una cuenta auxiliar real.') unless cuenta && cuenta.tipo == 'R' && !cuenta.is_control?
  end

  def inmutable
    errors.add(:base, 'La clasificación es histórica; registre una nueva vigencia.')
    throw(:abort)
  end
end
