class PoliticaMonedaExtranjera < ApplicationRecord
  self.table_name = 'politicas_monedas_extranjeras'

  EVENTOS = %w[factura_venta].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual].freeze

  belongs_to :configuracion_moneda_extranjera, inverse_of: :politicas_monedas_extranjeras

  validates :evento_key, inclusion: { in: EVENTOS }, uniqueness: { scope: :configuracion_moneda_extranjera_id }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def rechazar_mutacion
    errors.add(:base, 'Las políticas publicadas son inmutables; publique una nueva versión.')
    throw(:abort)
  end
end
