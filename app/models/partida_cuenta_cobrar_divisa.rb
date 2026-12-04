class PartidaCuentaCobrarDivisa < ApplicationRecord
  self.table_name = 'partidas_cuentas_cobrar_divisas'

  EVENTOS = %w[factura cobro nota_credito revaluacion reversa].freeze
  LADOS = %w[debito credito].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual reversa].freeze

  belongs_to :cabecera_factura
  belongs_to :cliente
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :configuracion_moneda_extranjera
  belongs_to :detalle_asiento_contable, optional: true
  belongs_to :partida_origen, class_name: 'PartidaCuentaCobrarDivisa', optional: true
  belongs_to :origen, polymorphic: true
  belongs_to :origen_detalle, polymorphic: true, optional: true

  validates :evento, inclusion: { in: EVENTOS }
  validates :lado, inclusion: { in: LADOS }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :divisa_codigo_snapshot, :idempotency_key, presence: true
  validates :idempotency_key, uniqueness: true
  validates :configuracion_moneda_extranjera_version,
    numericality: { only_integer: true, greater_than: 0 }
  validates :fecha_operacion, :fecha_tasa, presence: true
  validates :importe_divisa, :tasa_aplicada, :importe_funcional,
    numericality: { greater_than: 0 }

  validate :calculo_funcional_coincide
  validate :version_configuracion_coincide
  validate :escritura_fx_permanence_bloqueada
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def calculo_funcional_coincide
    return if importe_divisa.blank? || tasa_aplicada.blank? || importe_funcional.blank?

    calculado = (BigDecimal(importe_divisa.to_s) * BigDecimal(tasa_aplicada.to_s))
      .round(6, BigDecimal::ROUND_HALF_UP)
    registrado = BigDecimal(importe_funcional.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_funcional, 'debe coincidir con el importe en divisa convertido a moneda funcional.') unless calculado == registrado
  end

  def version_configuracion_coincide
    return unless configuracion_moneda_extranjera
    return if configuracion_moneda_extranjera.version == configuracion_moneda_extranjera_version

    errors.add(:configuracion_moneda_extranjera_version, 'no coincide con la versión de configuración referenciada.')
  end

  def escritura_fx_permanence_bloqueada
    Contabilidad::FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!
  rescue Contabilidad::FeatureGateMonedaExtranjera::Error => error
    errors.add(:base, error.message)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las partidas del subledger FX son append-only; registre un evento de reversa o ajuste.')
    throw(:abort)
  end
end
