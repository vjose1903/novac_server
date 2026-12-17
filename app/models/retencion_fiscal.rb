class RetencionFiscal < ApplicationRecord
  self.table_name = 'retenciones_fiscales'
  include HistorialFiscalInmutable

  belongs_to :evidencia_fiscal
  belongs_to :detalle_asiento_contable
  belongs_to :reversa_de, class_name: 'RetencionFiscal', optional: true
  belongs_to :actor, class_name: 'User'
  has_one :reversa, class_name: 'RetencionFiscal', foreign_key: :reversa_de_id
  validates :tipo, inclusion: { in: %w[itbis isr] }
  validates :fecha, presence: true
  validates :monto, numericality: { greater_than: 0 }
  validates :motivo, presence: true, if: -> { reversa_de_id.present? }
end
