class PartidaCuentaCobrarDivisa < ApplicationRecord
  self.table_name = 'partidas_cuentas_cobrar_divisas'

  EVENTOS = %w[factura cobro nota_credito revaluacion reversa].freeze
  LADOS = %w[debito credito].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual valor_en_libros reversa].freeze

  belongs_to :cabecera_factura
  belongs_to :cliente
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :configuracion_moneda_extranjera
  belongs_to :detalle_asiento_contable, optional: true
  belongs_to :partida_origen, class_name: 'PartidaCuentaCobrarDivisa', optional: true
  has_one :aplicacion_recibo_divisa, class_name: 'AplicacionReciboDivisa', dependent: :restrict_with_error
  belongs_to :origen, polymorphic: true
  belongs_to :origen_detalle, polymorphic: true, optional: true

  validates :evento, inclusion: { in: EVENTOS }
  validates :lado, inclusion: { in: LADOS }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :divisa_codigo_snapshot, :idempotency_key, presence: true
  validates :idempotency_key, uniqueness: true
  validates :configuracion_moneda_extranjera_version,
    numericality: { only_integer: true, greater_than: 0 }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: %i[cabecera_factura_id evento] }
  validates :fecha_operacion, :fecha_tasa, presence: true
  validates :importe_divisa, :tasa_aplicada, :importe_funcional,
    numericality: { greater_than: 0 }

  validate :calculo_funcional_coincide
  validate :snapshot_factura_coincide, if: -> { evento == 'factura' }
  validate :version_configuracion_coincide
  validate :escritura_fx_permanence_bloqueada
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def snapshot_factura_coincide?
    return false unless evento == 'factura' && cabecera_factura

    inconsistencias_snapshot_factura.empty?
  rescue ArgumentError, TypeError, FloatDomainError
    false
  end

  private

  def calculo_funcional_coincide
    return if importe_divisa.blank? || tasa_aplicada.blank? || importe_funcional.blank?

    if evento == 'cobro' && fuente_tasa == 'valor_en_libros'
      carrying = (BigDecimal(importe_funcional.to_s) / BigDecimal(importe_divisa.to_s)).round(10, BigDecimal::ROUND_HALF_UP)
      errors.add(:tasa_aplicada, 'debe reflejar el tipo carrying calculado desde el saldo funcional y original del subledger.') unless
        BigDecimal(tasa_aplicada.to_s).round(10, BigDecimal::ROUND_HALF_UP) == carrying
      return
    end

    calculado = if evento == 'factura' && cabecera_factura&.total_funcional_decimal.present?
      BigDecimal(cabecera_factura.total_funcional_decimal.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    else
      (BigDecimal(importe_divisa.to_s) * BigDecimal(tasa_aplicada.to_s)).round(6, BigDecimal::ROUND_HALF_UP)
    end
    registrado = BigDecimal(importe_funcional.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_funcional, 'debe coincidir con el importe en divisa convertido a moneda funcional.') unless calculado == registrado
  end

  def snapshot_factura_coincide
    errors.add(:base, 'La partida inicial no coincide con el snapshot FX inmutable de la factura.') unless snapshot_factura_coincide?
  end

  def inconsistencias_snapshot_factura
    factura = cabecera_factura
    return [:cabecera_factura] unless factura

    comparaciones = {
      cliente_id: [cliente_id, factura.cliente_id],
      divisa_id: [divisa_id, factura.divisa_id],
      configuracion_moneda_extranjera_id: [configuracion_moneda_extranjera_id, factura.configuracion_moneda_extranjera_id],
      configuracion_moneda_extranjera_version: [configuracion_moneda_extranjera_version, factura.configuracion_moneda_extranjera_version],
      tasa_cambio_id: [tasa_cambio_id, factura.tasa_cambio_id],
      divisa_codigo_snapshot: [divisa_codigo_snapshot, factura.divisa_codigo_snapshot],
      fecha_operacion: [fecha_operacion, factura.fecha_equivalente&.to_date],
      fecha_tasa: [fecha_tasa, factura.tasa_fecha_aplicada&.to_date],
      fuente_tasa: [fuente_tasa, factura.fuente_tasa_fx],
      tasa_aplicada: [tasa_aplicada, factura.tasa_aplicada],
      importe_divisa: [importe_divisa, factura.total_divisa_decimal],
      importe_funcional: [importe_funcional, factura.total_funcional_decimal]
    }
    requeridos = %i[
      cliente_id divisa_id configuracion_moneda_extranjera_id configuracion_moneda_extranjera_version
      divisa_codigo_snapshot fecha_operacion fecha_tasa fuente_tasa tasa_aplicada importe_divisa importe_funcional
    ]
    incompletos = requeridos.select do |campo|
      registrado, snapshot = comparaciones.fetch(campo)
      registrado.blank? || snapshot.blank?
    end
    inconsistencias = comparaciones.filter_map do |campo, (registrado, snapshot)|
      coincide = if %i[importe_divisa importe_funcional].include?(campo)
        registrado.present? && snapshot.present? &&
          BigDecimal(registrado.to_s).round(6, BigDecimal::ROUND_HALF_UP) ==
            BigDecimal(snapshot.to_s).round(6, BigDecimal::ROUND_HALF_UP)
      elsif campo == :tasa_aplicada
        registrado.present? && snapshot.present? &&
          BigDecimal(registrado.to_s).round(10, BigDecimal::ROUND_HALF_UP) ==
            BigDecimal(snapshot.to_s).round(10, BigDecimal::ROUND_HALF_UP)
      elsif %i[fecha_operacion fecha_tasa].include?(campo)
        registrado.present? && snapshot.present? && registrado.to_date == snapshot.to_date
      else
        registrado.to_s == snapshot.to_s
      end
      campo unless coincide
    end
    incompletos + inconsistencias
  end

  def version_configuracion_coincide
    return unless configuracion_moneda_extranjera
    return if configuracion_moneda_extranjera.version == configuracion_moneda_extranjera_version

    errors.add(:configuracion_moneda_extranjera_version, 'no coincide con la versión de configuración referenciada.')
  end

  def escritura_fx_permanence_bloqueada
    Contabilidad::FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: evento)
  rescue Contabilidad::FeatureGateMonedaExtranjera::Error => error
    errors.add(:base, error.message)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las partidas del subledger FX son append-only; registre un evento de reversa o ajuste.')
    throw(:abort)
  end
end
