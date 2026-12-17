class AperturaAuxiliarAplicacion < ApplicationRecord
  self.table_name = 'apertura_auxiliar_aplicaciones'
  belongs_to :apertura_auxiliar_documento
  belongs_to :origen, polymorphic: true
  belongs_to :detalle_asiento_contable
  belongs_to :aplicacion_origen, class_name: 'AperturaAuxiliarAplicacion', optional: true

  validates :evento, inclusion: { in: %w[liquidacion reversa] }
  validates :fecha_operacion, presence: true
  validates :importe_divisa, :importe_funcional, numericality: { greater_than: 0 }
  validates :origen_id, uniqueness: { scope: %i[apertura_auxiliar_documento_id origen_type evento] }
  validate :coincide_con_mayor
  validate :saldo_y_reversa_validos, on: :create
  before_update :proteger
  before_destroy :proteger

  private

  def saldo_y_reversa_validos
    doc = apertura_auxiliar_documento
    return unless doc&.persisted? && importe_divisa && importe_funcional && fecha_operacion
    doc.lock!
    movimientos = doc.apertura_auxiliar_aplicaciones
    if movimientos.where('fecha_operacion > ?', fecha_operacion).exists?
      errors.add(:base, 'Existen movimientos posteriores; reviértalos primero.')
      return
    end
    if evento == 'liquidacion'
      saldo = doc.saldo
      unless aplicacion_origen_id.nil? && importe_divisa <= saldo[:divisa] && importe_funcional <= saldo[:funcional]
        errors.add(:base, 'La liquidación supera el saldo disponible de apertura.')
      end
    elsif evento == 'reversa'
      original = aplicacion_origen
      unless original && original.apertura_auxiliar_documento_id == doc.id && original.evento == 'liquidacion' &&
          original.fecha_operacion <= fecha_operacion && original.importe_divisa == importe_divisa &&
          original.importe_funcional == importe_funcional && !self.class.exists?(aplicacion_origen_id: original.id)
        errors.add(:base, 'La reversa debe compensar una única liquidación original.')
      end
    end
  end

  def coincide_con_mayor
    documento = apertura_auxiliar_documento
    detalle = detalle_asiento_contable
    return unless documento && detalle
    origen_gl = documento.apertura_contable_linea.detalle_asiento_contable
    asiento = detalle.cabeza_asiento_contable
    lado = (documento.tipo == 'cxc') == (evento == 'liquidacion') ? :valor_credito : :valor_debito
    otro = lado == :valor_credito ? :valor_debito : :valor_credito
    valido = documento.aprobado? && asiento&.estado && asiento.is_validated &&
      detalle.cuenta_contable_auxiliar_id == origen_gl.cuenta_contable_auxiliar_id &&
      detalle.cuenta_contable_control_id == origen_gl.cuenta_contable_control_id &&
      detalle.tercero_type == documento.entidad_type && detalle.tercero_id == documento.entidad_id &&
      detalle.rol_contable == (documento.tipo == 'cxc' ? 'cuenta_por_cobrar' : 'cuenta_por_pagar') &&
      detalle.origen_type == origen_type && detalle.origen_id == origen_id &&
      asiento.fecha_equivalente.to_date == fecha_operacion && detalle.public_send(lado).to_d == importe_funcional &&
      detalle.public_send(otro).to_d.zero? && fecha_operacion >= documento.fecha_corte
    errors.add(:base, 'La aplicación no coincide con la línea histórica del mayor.') unless valido
  end

  def proteger
    errors.add(:base, 'Las aplicaciones de apertura son inmutables.')
    throw(:abort)
  end
end
