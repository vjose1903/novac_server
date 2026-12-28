class IdentificacionCargoBancario < ApplicationRecord
  self.table_name = 'identificaciones_cargos_bancarios'
  belongs_to :partida_extracto_bancario
  belongs_to :detalle_asiento_contable
  belongs_to :cuenta_contrapartida, class_name: 'CuentaContable'
  belongs_to :usuario, class_name: 'User'

  validates :tipo, inclusion: { in: %w[comision interes] }
  validates :motivo, :request_key, :fecha_libro, :codigo_asiento, :monto_snapshot, presence: true

  def readonly?
    persisted? || super
  end
end
