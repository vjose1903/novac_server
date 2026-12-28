class ImportacionExtractoBancario < ApplicationRecord
  self.table_name = 'importaciones_extractos_bancarios'
  belongs_to :conciliacion_bancaria
  belongs_to :usuario, class_name: 'User'
  def readonly?
    persisted? || super
  end
end
