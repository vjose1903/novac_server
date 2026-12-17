class AperturaAuxiliarDocumento < ApplicationRecord
  belongs_to :apertura_contable_linea
  belongs_to :cabecera_factura, optional: true
  belongs_to :entidad, polymorphic: true
  belongs_to :divisa
  belongs_to :divisa_funcional, class_name: 'Divisa'
  has_many :apertura_auxiliar_aplicaciones, class_name: 'AperturaAuxiliarAplicacion', dependent: :restrict_with_error

  validates :tipo, inclusion: { in: %w[cxc cxp] }
  validates :cabecera_factura_id, uniqueness: true, allow_nil: true
  validates :numero_documento, :fecha_documento, :divisa_codigo, :divisa_funcional_codigo, :fecha_corte, :fecha_tasa, :snapshot, presence: true
  validates :importe_divisa, :tasa_aplicada, :importe_funcional, numericality: { greater_than: 0 }
  before_create :solo_borrador
  before_update :proteger
  before_destroy :proteger

  def aprobado?
    apertura_contable_linea.apertura_contable.estado == 'aprobada'
  end

  def saldo
    if divisa_id != divisa_funcional_id && cabecera_factura_id && aprobado?
      clase = tipo == 'cxc' ? PartidaCuentaCobrarDivisa : PartidaCuentaPagarDivisa
      return clase.where(cabecera_factura_id: cabecera_factura_id).order(:fecha_operacion, :id).each_with_object(
        { divisa: 0.to_d, funcional: 0.to_d }
      ) do |partida, saldo|
        signo = partida.lado == (tipo == 'cxc' ? 'debito' : 'credito') ? 1 : -1
        saldo[:divisa] += signo * partida.importe_divisa
        saldo[:funcional] += signo * partida.importe_funcional
      end
    end
    apertura_auxiliar_aplicaciones.order(:fecha_operacion, :id).each_with_object(
      { divisa: importe_divisa, funcional: importe_funcional }
    ) do |aplicacion, saldo|
      signo = aplicacion.evento == 'reversa' ? 1 : -1
      saldo[:divisa] += signo * aplicacion.importe_divisa
      saldo[:funcional] += signo * aplicacion.importe_funcional
    end
  end

  private

  def solo_borrador
    return if apertura_contable_linea.apertura_contable.estado == 'borrador'
    proteger
  end

  def proteger
    errors.add(:base, 'La evidencia documental de apertura es inmutable.')
    throw(:abort)
  end
end
