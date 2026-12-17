class EvidenciaFiscal < ApplicationRecord
  self.table_name = 'evidencias_fiscales'
  include HistorialFiscalInmutable

  DOCUMENTOS = %w[CabeceraFactura Nota NotaCreditoCompra].freeze
  FORMATOS = %w[606 607 excluido].freeze

  belongs_to :documento, polymorphic: true
  belongs_to :actor, class_name: 'User'
  has_many :retenciones_fiscales, class_name: 'RetencionFiscal', dependent: :restrict_with_error
  validates :documento_type, inclusion: { in: DOCUMENTOS }
  validates :formato, inclusion: { in: FORMATOS }
  validates :version, :huella_documento, presence: true
  validates :motivo_exclusion, presence: true, if: -> { formato == 'excluido' }
end
