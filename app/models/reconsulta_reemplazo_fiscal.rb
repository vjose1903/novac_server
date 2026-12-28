class ReconsultaReemplazoFiscal < ApplicationRecord
  self.table_name = 'reconsultas_reemplazos_fiscales'
  include HistorialFiscalInmutable
  belongs_to :reemplazo_fiscal_electronico, class_name: 'ReemplazoFiscalElectronico'
  belongs_to :actor, class_name: 'User'
end
