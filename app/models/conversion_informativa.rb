class ConversionInformativa < ApplicationRecord
  self.table_name = 'conversiones_informativas'
  include HistorialFiscalInmutable
  belongs_to :origen, class_name: 'CabeceraFactura'
  belongs_to :destino, class_name: 'CabeceraFactura'
  belongs_to :actor, class_name: 'User'
  belongs_to :configuracion_conversion_informativa
  validates :huella, :snapshot, presence: true
end
