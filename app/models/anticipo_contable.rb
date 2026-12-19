class AnticipoContable < ApplicationRecord
  self.table_name = 'anticipos_contables'
  belongs_to :tercero, polymorphic: true
  belongs_to :divisa
  belongs_to :usuario, class_name: 'User'
  belongs_to :cuenta_contable_anticipo, class_name: 'CuentaContable'
  belongs_to :cuenta_contable_efectivo, class_name: 'CuentaContable', optional: true
  belongs_to :nota_credito, class_name: 'Nota', optional: true
  has_many :aplicaciones, class_name: 'AplicacionAnticipoContable'
  has_many :devoluciones, class_name: 'DevolucionAnticipoContable'
  has_many :reversiones, class_name: 'ReversionAnticipoContable'
  validates :tipo, inclusion: { in: %w[cliente suplidor] }
  validates :monto, numericality: { greater_than: 0 }
  validates :fecha_efectiva, :evidencia, :request_key, :request_fingerprint, presence: true

  def saldo(fecha_corte = Date.current)
    return 0.to_d if fecha_efectiva > fecha_corte
    reversiones_corte = reversiones.where('fecha_efectiva <= ?', fecha_corte)
    return 0.to_d if reversiones_corte.exists?(revierte_origen: true)
    usado = aplicaciones.where('fecha_efectiva <= ?', fecha_corte).where.not(id: reversiones_corte.where.not(aplicacion_anticipo_contable_id: nil)
      .select(:aplicacion_anticipo_contable_id)).sum(:monto)
    devuelto = devoluciones.where('fecha_efectiva <= ?', fecha_corte).where.not(id: reversiones_corte.where.not(devolucion_anticipo_contable_id: nil)
      .select(:devolucion_anticipo_contable_id)).sum(:monto)
    monto - usado - devuelto
  end

  def readonly?; persisted? || super; end
end
