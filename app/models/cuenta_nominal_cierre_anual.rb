class CuentaNominalCierreAnual < ApplicationRecord
  self.table_name = 'cuentas_nominales_cierre_anual'

  belongs_to :configuracion_cierre_anual, inverse_of: :cuentas_nominales_cierre_anual
  belongs_to :cuenta_contable

  validates :cuenta_contable_id, uniqueness: { scope: :configuracion_cierre_anual_id }
end
