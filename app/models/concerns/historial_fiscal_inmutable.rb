module HistorialFiscalInmutable
  extend ActiveSupport::Concern

  included do
    before_update :bloquear_cambio_fiscal
    before_destroy :bloquear_cambio_fiscal
  end

  private

  def bloquear_cambio_fiscal
    errors.add(:base, 'La evidencia fiscal es inmutable. Registre una nueva versión o reversa.')
    throw(:abort)
  end
end
