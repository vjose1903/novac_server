class ConfiguracionFiscal < ApplicationRecord
  self.table_name = 'configuraciones_fiscales'
  include HistorialFiscalInmutable

  ROLES_RETENCION = %w[retencion_itbis_cobrar retencion_isr_cobrar retencion_itbis_pagar retencion_isr_pagar].freeze
  ROLES = (%w[itbis_compras itbis_ventas retencion_itbis retencion_isr] + ROLES_RETENCION).freeze
  REGIMENES = %w[general rst exento].freeze
  MODOS = %w[electronico no_electronico mixto].freeze

  belongs_to :actor, class_name: 'User'
  validates :version, :vigente_desde, :rnc, presence: true
  validates :rnc, format: { with: /\A(?:\d{9}|\d{11})\z/ }
  validates :regimen, inclusion: { in: REGIMENES }
  validates :modo_emisor, inclusion: { in: MODOS }
  validates :usa_itbis, :presenta_606, :presenta_607, inclusion: { in: [true, false] }
  validate :validar_cuentas

  def self.vigente(fecha)
    where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
  end

  private

  def validar_cuentas
    unless cuentas.is_a?(Hash) && (cuentas.keys - ROLES).empty?
      errors.add(:cuentas, 'debe contener únicamente roles fiscales reconocidos.')
      return
    end
    ids = cuentas.values.compact
    if ids.any? { |id| !id.to_s.match?(/\A[1-9]\d*\z/) } || ids.map(&:to_i).uniq.size != ids.size
      errors.add(:cuentas, 'debe indicar cuentas auxiliares diferentes para cada rol.')
      return
    end
    validas = CuentaContable.where(id: ids, estado: true, is_control: false, tipo: 'R').count
    errors.add(:cuentas, 'requiere cuentas reales auxiliares activas.') unless validas == ids.size
    ROLES_RETENCION.each do |rol|
      next if cuentas[rol].blank?

      cobrar = rol.end_with?('_cobrar')
      cuenta = CuentaContable.find_by(id: cuentas[rol])
      control = cuenta&.cuenta_control
      unless cuenta&.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == (cobrar ? 1 : 2) &&
          cuenta.origen == (cobrar ? 'D' : 'C') && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        errors.add(:cuentas, "requiere un auxiliar de #{cobrar ? 'activo débito' : 'pasivo crédito'} para #{rol}.")
      end
    end
    if usa_itbis && %w[itbis_compras itbis_ventas].any? { |rol| cuentas[rol].blank? }
      errors.add(:cuentas, 'requiere las cuentas de ITBIS de compras y ventas cuando usa ITBIS.')
    end
  end
end
