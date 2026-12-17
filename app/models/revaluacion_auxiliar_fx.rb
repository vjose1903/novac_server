class RevaluacionAuxiliarFx < ApplicationRecord
  self.table_name = 'revaluaciones_auxiliares_fx'
  include HistorialFiscalInmutable
  belongs_to :configuracion_revaluacion_auxiliar_fx
  belongs_to :periodo_fiscal
  belongs_to :divisa_funcional, class_name: 'Divisa'
  belongs_to :actor, class_name: 'User'
  belongs_to :reversa_de, class_name: 'RevaluacionAuxiliarFx', optional: true
  has_one :reversa, class_name: 'RevaluacionAuxiliarFx', foreign_key: :reversa_de_id, dependent: :restrict_with_error
  has_many :lineas, class_name: 'LineaRevaluacionAuxiliarFx', foreign_key: :revaluacion_auxiliar_fx_id, dependent: :restrict_with_error
  validates :fecha, :request_key, :request_fingerprint, presence: true
  validates :request_key, uniqueness: true
end
