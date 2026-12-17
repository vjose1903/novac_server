class LineaRevaluacionAuxiliarFx < ApplicationRecord
  self.table_name = 'lineas_revaluacion_auxiliares_fx'
  include HistorialFiscalInmutable
  belongs_to :revaluacion_auxiliar_fx
  belongs_to :cabecera_factura
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :cuenta_contable
  has_many :detalles_asientos_contables, -> { where(rol_contable: %w[cuenta_por_cobrar cuenta_por_pagar_fx]) },
    as: :origen_detalle, class_name: 'DetalleAsientoContable', dependent: :restrict_with_error
  validates :tipo, inclusion: { in: %w[cxc cxp] }
  validates :saldo_divisa, :saldo_funcional_antes, :saldo_funcional_despues, :tasa, numericality: { greater_than: 0 }
  validate :diferencia_coincide

  private

  def diferencia_coincide
    return if [saldo_funcional_antes, saldo_funcional_despues, diferencia].any?(&:nil?)
    errors.add(:diferencia, 'no coincide con los saldos.') unless saldo_funcional_antes + diferencia == saldo_funcional_despues
  end
end
