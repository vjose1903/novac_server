class LiquidacionTarjeta < ApplicationRecord
  self.table_name = 'liquidaciones_tarjetas'
  belongs_to :origen, polymorphic: true
  belongs_to :detalle_asiento_origen, class_name: 'DetalleAsientoContable'
  belongs_to :cuenta_bancaria
  belongs_to :cuenta_contable_puente, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_banco, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_comision, class_name: 'CuentaContable', optional: true
  belongs_to :divisa
  belongs_to :usuario, class_name: 'User'
  has_one :reversion, class_name: 'ReversionLiquidacionTarjeta', dependent: :restrict_with_error

  validates :origen_type, inclusion: { in: %w[CabeceraFactura RecibosIngreso] }
  validates :request_key, :request_fingerprint, :evidencia, :fecha_efectiva, presence: true
  validates :bruto, :neto, numericality: { greater_than: 0 }
  validates :comision, numericality: { greater_than_or_equal_to: 0 }

  def readonly?
    persisted? || super
  end

  def self.activas
    where.not(id: ReversionLiquidacionTarjeta.select(:liquidacion_tarjeta_id))
  end

  # El mismo bloqueo se usa al liquidar, revertir y corregir el documento origen.
  def self.bloquear_origen!(tipo, id)
    raise ArgumentError, 'Tipo de origen inválido.' unless %w[CabeceraFactura RecibosIngreso].include?(tipo)
    tipo.constantize.lock.find(id)
    raise ArgumentError, 'El documento tiene una liquidación de tarjeta activa; reviértala primero.' if
      activas.exists?(origen_type: tipo, origen_id: id)
  end
end
