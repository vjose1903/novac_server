class PoliticaUltimoCosto < ApplicationRecord
  self.table_name = 'politicas_ultimo_costo'

  OPCIONES = {
    tratamiento_transitoria: [
      { value: 'pasivo_acreedor', label: 'Pasivo transitorio acreedor', example: 'La salida provisional debita COGS y acredita el pasivo transitorio; la recepción debita el pasivo y compensa la diferencia contra COGS.' }
    ],
    fuente: [
      { value: 'ultima_entrada_wac_verificable', label: 'Última entrada WAC verificable', example: 'Usar el costo funcional de la última entrada valorizada válida del artículo anterior a la salida, con su referencia y fecha.' }
    ],
    sin_fuente: [
      { value: 'bloquear', label: 'Bloquear sin fuente histórica', example: 'Si el artículo no tiene una entrada valorizada verificable, no se permite la salida al último costo.' }
    ],
    diferencias: [
      { value: 'ajustar_costo_ventas', label: 'Ajustar costo de ventas al regularizar', example: 'Si se estimó 100 y el costo real es 115, se reconoce una diferencia de 15; si es 90, se compensa 10. Si coincide no hay ajuste.' }
    ],
    reversas: [
      { value: 'revertir_importes_historicos', label: 'Compensar importes históricos exactos', example: 'Una devolución o anulación debe referenciar la salida y las regularizaciones aplicadas, compensando sus importes históricos sin recalcularlos.' }
    ],
    cierre: [
      { value: 'bloquear_con_pendientes', label: 'Bloquear con faltantes pendientes', example: 'El cierre mensual espera a que se regularicen todos los faltantes de esta política.' }
    ]
  }.freeze

  belongs_to :cuenta_transitoria, class_name: 'CuentaContable'
  belongs_to :cuenta_costo_ventas, class_name: 'CuentaContable'
  belongs_to :actor, class_name: 'User'

  validates :version, numericality: { only_integer: true, greater_than: 0 }, uniqueness: true
  validates :vigente_desde, presence: true, uniqueness: true
  validates :motivo, presence: true, length: { maximum: 500 }
  validates :cuentas_snapshot, presence: true
  OPCIONES.each do |campo, opciones|
    validates campo, inclusion: { in: opciones.map { |opcion| opcion.fetch(:value) } }
  end
  validate :cuentas_elegibles
  before_update :inmutable
  before_destroy :inmutable

  def self.cuenta_elegible?(cuenta, grupo)
    control = cuenta&.cuenta_control
    cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == (grupo == 2 ? 'R' : 'N') && cuenta.origen == (grupo == 2 ? 'C' : 'D') &&
      cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == grupo &&
      control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
      control.tipo == cuenta.tipo && control.origen == cuenta.origen &&
      !CuentaContable.vinculo_bancario_existente?([cuenta.id])
  end

  private

  def cuentas_elegibles
    { cuenta_transitoria: 2, cuenta_costo_ventas: 5 }.each do |campo, grupo|
      cuenta = public_send(campo)
      next if cuenta.nil?
      errors.add(campo, "debe ser una cuenta auxiliar activa no bancaria del grupo #{grupo} y origen correspondiente.") unless self.class.cuenta_elegible?(cuenta, grupo)
    end
  end

  def inmutable
    errors.add(:base, 'La política publicada es inmutable; cree una nueva versión.')
    throw(:abort)
  end
end
