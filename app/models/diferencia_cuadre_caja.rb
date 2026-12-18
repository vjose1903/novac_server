class DiferenciaCuadreCaja < ApplicationRecord
  self.table_name = 'diferencias_cuadre_caja'

  belongs_to :cuadre_caja
  belongs_to :usuario, class_name: 'User'
  belongs_to :cuenta_contable_caja, class_name: 'CuentaContable'
  belongs_to :diferencia_original, class_name: 'DiferenciaCuadreCaja', optional: true
  validates :clase, inclusion: { in: %w[aprobacion reversa] }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :diferencia, numericality: { other_than: 0 }
  validates :fecha_efectiva, presence: true
  validates :motivo, presence: true, if: -> { clase == 'reversa' }

  def readonly?
    persisted? || super
  end
end
