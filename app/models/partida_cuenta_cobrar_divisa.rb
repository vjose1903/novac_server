class PartidaCuentaCobrarDivisa < ApplicationRecord
  self.table_name = 'partidas_cuentas_cobrar_divisas'

  EVENTOS = %w[factura apertura cobro nota_credito nota_debito revaluacion reversa_revaluacion reversa].freeze
  LADOS = %w[debito credito].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual valor_en_libros reversa apertura].freeze

  belongs_to :cabecera_factura
  belongs_to :cliente
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :configuracion_moneda_extranjera
  belongs_to :detalle_asiento_contable, optional: true
  belongs_to :partida_origen, class_name: 'PartidaCuentaCobrarDivisa', optional: true
  belongs_to :apertura_auxiliar_documento, optional: true
  belongs_to :linea_revaluacion_auxiliar_fx, optional: true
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
  validates :tasa_aplicada, :importe_funcional, numericality: { greater_than: 0 }
  validates :importe_divisa, numericality: { greater_than: 0 }, unless: :revaluacion_fx?
  validates :importe_divisa, numericality: { equal_to: 0 }, if: :revaluacion_fx?

  validate :calculo_funcional_coincide
  validate :snapshot_factura_coincide, if: -> { evento == 'factura' }
  validate :snapshot_apertura_coincide, if: -> { evento == 'apertura' }
  validate :snapshot_reversa_coincide, if: -> { evento == 'reversa' }
  validate :snapshot_nota_credito_coincide, if: -> { evento == 'nota_credito' }
  validate :snapshot_nota_debito_coincide, if: -> { evento == 'nota_debito' }
  validate :snapshot_revaluacion_coincide, if: :revaluacion_fx?
  validate :proteger_revaluacion_pendiente, unless: :revaluacion_fx?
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

  def origen_inicial_coincide?
    evento == 'factura' ? snapshot_factura_coincide? : evento == 'apertura' && apertura_valida?
  end

  private

  def revaluacion_fx?
    %w[revaluacion reversa_revaluacion].include?(evento)
  end

  def snapshot_revaluacion_coincide
    Contabilidad::RevaluacionAuxiliaresFx.validar_partida!(self, 'cxc')
  rescue Contabilidad::RevaluacionAuxiliaresFx::Error => error
    errors.add(:base, error.message)
  end

  def proteger_revaluacion_pendiente
    return unless new_record? && cabecera_factura_id && fecha_operacion

    Contabilidad::RevaluacionAuxiliaresFx.verificar_reversa_pendiente!('cxc', cabecera_factura_id, fecha_operacion)
  rescue Contabilidad::RevaluacionAuxiliaresFx::Error => error
    errors.add(:base, error.message)
  end

  def apertura_valida?
    doc = apertura_auxiliar_documento
    doc && doc.aprobado? && doc.tipo == 'cxc' && doc.cabecera_factura_id == cabecera_factura_id &&
      doc.entidad_id == cliente_id && doc.divisa_id == divisa_id && doc.divisa_codigo == divisa_codigo_snapshot &&
      origen_type == 'AperturaAuxiliarDocumento' && origen_id == doc.id && partida_origen_id.nil? &&
      origen_detalle_type.nil? && origen_detalle_id.nil? && detalle_asiento_contable_id.nil? &&
      doc.fecha_corte == fecha_operacion && doc.fecha_tasa == fecha_tasa && fuente_tasa == 'apertura' && lado == 'debito' &&
      doc.importe_divisa == importe_divisa && doc.tasa_aplicada == tasa_aplicada && doc.importe_funcional == importe_funcional
  end

  def snapshot_apertura_coincide
    errors.add(:base, 'La partida no coincide con la apertura aprobada.') unless apertura_valida?
  end

  def calculo_funcional_coincide
    return if importe_divisa.blank? || tasa_aplicada.blank? || importe_funcional.blank?

    # A reversal copies the exact historical book-value snapshot. Its rounded
    # carrying rate is not a new conversion rate and may not multiply back exactly.
    return if revaluacion_fx? || (evento == 'reversa' && fuente_tasa == 'reversa')

    if %w[cobro nota_credito nota_debito].include?(evento) && fuente_tasa == 'valor_en_libros'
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

  def snapshot_nota_credito_coincide
    nota = origen
    detalle = origen_detalle
    original = partida_origen
    gl = detalle_asiento_contable
    valido = lado == 'credito' && fuente_tasa == 'valor_en_libros' && nota.is_a?(Nota) &&
      detalle.is_a?(DetalleFacturaNota) && detalle.factura_aplicada&.nota_id == nota.id &&
      detalle.factura_aplicada&.cabecera_factura_id == cabecera_factura_id &&
      original&.evento == 'factura' && original.origen_inicial_coincide? &&
      original.cabecera_factura_id == cabecera_factura_id && original.cliente_id == cliente_id &&
      original.divisa_id == divisa_id && original.divisa_codigo_snapshot == divisa_codigo_snapshot &&
      original.configuracion_moneda_extranjera_id == configuracion_moneda_extranjera_id &&
      original.configuracion_moneda_extranjera_version == configuracion_moneda_extranjera_version &&
      original.tasa_cambio_id == tasa_cambio_id && original.fecha_tasa == fecha_tasa &&
      importe_divisa.to_d == detalle.total.to_d.abs && importe_divisa.to_d <= original.importe_divisa &&
      importe_funcional.to_d <= original.importe_funcional && gl&.rol_contable == 'cuenta_por_cobrar' &&
      gl.origen_type == 'Nota' && gl.origen_id == nota.id && gl.origen_detalle_type == 'DetalleFacturaNota' &&
      gl.origen_detalle_id == detalle.id && gl.tercero_type == 'Cliente' && gl.tercero_id == cliente_id &&
      gl.valor_debito.to_d.zero? && gl.valor_credito.to_d == importe_funcional.to_d &&
      gl.cuenta_contable_auxiliar_id == original.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
      fecha_operacion >= original.fecha_operacion
    errors.add(:base, 'La nota no coincide con la CxC y el asiento históricos.') unless valido
  rescue NoMethodError, TypeError, ArgumentError
    errors.add(:base, 'El snapshot de nota de crédito CxC no es válido.')
  end

  def snapshot_nota_debito_coincide
    nota, detalle, original, gl = origen, origen_detalle, partida_origen, detalle_asiento_contable
    valido = lado == 'debito' && fuente_tasa == 'valor_en_libros' && nota.is_a?(Nota) &&
      nota.tipo_factura_id.to_i == TiposNotasId.debito_electronica.to_i &&
      detalle.is_a?(DetalleFacturaNota) && detalle.factura_aplicada&.nota_id == nota.id &&
      detalle.factura_aplicada&.cabecera_factura_id == cabecera_factura_id && detalle.cantidad_en_unidades.to_d.zero? &&
      original&.evento == 'factura' && original.origen_inicial_coincide? &&
      original.cabecera_factura_id == cabecera_factura_id && original.cliente_id == cliente_id &&
      original.divisa_id == divisa_id && original.divisa_codigo_snapshot == divisa_codigo_snapshot &&
      original.configuracion_moneda_extranjera_id == configuracion_moneda_extranjera_id &&
      original.configuracion_moneda_extranjera_version == configuracion_moneda_extranjera_version &&
      original.tasa_cambio_id == tasa_cambio_id && original.fecha_tasa == fecha_tasa &&
      importe_divisa == detalle.total.to_d.abs && gl&.rol_contable == 'cuenta_por_cobrar' &&
      gl.origen_type == 'Nota' && gl.origen_id == nota.id && gl.origen_detalle_type == 'DetalleFacturaNota' &&
      gl.origen_detalle_id == detalle.id && gl.tercero_type == 'Cliente' && gl.tercero_id == cliente_id &&
      gl.valor_credito.to_d.zero? && gl.valor_debito.to_d == importe_funcional &&
      gl.cuenta_contable_auxiliar_id == original.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
      fecha_operacion >= original.fecha_operacion
    errors.add(:base, 'El débito no coincide con la CxC y el asiento históricos.') unless valido
  rescue NoMethodError, TypeError, ArgumentError
    errors.add(:base, 'El snapshot de débito FX no es válido.')
  end

  def snapshot_reversa_coincide
    return snapshot_reversa_nota_coincide if %w[nota_credito nota_debito].include?(partida_origen&.evento)

    original = partida_origen
    reversion = origen
    detalle_original = original&.detalle_asiento_contable
    detalle_reverso = detalle_asiento_contable
    valido = evento == 'reversa' && fuente_tasa == 'reversa' && lado == 'debito' &&
      original&.evento == 'cobro' && original.lado == 'credito' && original.fuente_tasa == 'valor_en_libros' &&
      reversion.is_a?(ReversionReciboIngreso) && reversion.recibos_ingreso_id.to_s == original.origen_id.to_s &&
      original.origen_type == 'RecibosIngreso' &&
      detalle_original && detalle_original.rol_contable.to_s == 'cuenta_por_cobrar' &&
      detalle_reverso && detalle_reverso.rol_contable.to_s == 'cuenta_por_cobrar' &&
      detalle_reverso.origen_type == 'ReversionReciboIngreso' && detalle_reverso.origen_id.to_s == reversion.id.to_s &&
      reversion.cabeza_asiento_original_id.to_s == detalle_original.cabeza_asiento_contable_id.to_s &&
      reversion.cabeza_asiento_reverso_id.to_s == detalle_reverso.cabeza_asiento_contable_id.to_s &&
      reversion.fecha_efectiva.to_date == fecha_operacion.to_date &&
      origen_detalle_type == original.origen_detalle_type && origen_detalle_id.to_s == original.origen_detalle_id.to_s &&
      detalle_reverso.origen_detalle_type == original.origen_detalle_type &&
      detalle_reverso.origen_detalle_id.to_s == original.origen_detalle_id.to_s &&
      detalle_reverso.cuenta_contable_auxiliar_id.to_s == detalle_original.cuenta_contable_auxiliar_id.to_s &&
      detalle_reverso.cuenta_contable_control_id.to_s == detalle_original.cuenta_contable_control_id.to_s &&
      decimal_snapshot(detalle_reverso.valor_debito).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(detalle_original.valor_credito).round(6, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(detalle_reverso.valor_credito).zero? &&
      cabecera_factura_id.to_s == original.cabecera_factura_id.to_s && cliente_id.to_s == original.cliente_id.to_s &&
      divisa_id.to_s == original.divisa_id.to_s && tasa_cambio_id.to_s == original.tasa_cambio_id.to_s &&
      fecha_tasa.to_date == original.fecha_tasa.to_date &&
      configuracion_moneda_extranjera_id.to_s == original.configuracion_moneda_extranjera_id.to_s &&
      configuracion_moneda_extranjera_version.to_s == original.configuracion_moneda_extranjera_version.to_s &&
      divisa_codigo_snapshot.to_s == original.divisa_codigo_snapshot.to_s &&
      decimal_snapshot(importe_divisa).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.importe_divisa).round(6, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(tasa_aplicada).round(10, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.tasa_aplicada).round(10, BigDecimal::ROUND_HALF_UP) &&
      decimal_snapshot(importe_funcional).round(6, BigDecimal::ROUND_HALF_UP) == decimal_snapshot(original.importe_funcional).round(6, BigDecimal::ROUND_HALF_UP) &&
      fecha_operacion.present? && original.fecha_operacion.present? && fecha_operacion.to_date >= original.fecha_operacion.to_date
    errors.add(:base, 'La partida de reversa debe compensar exactamente el snapshot CxC FX de un recibo con su asiento espejo.') unless valido
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida de reversa no contiene un snapshot CxC FX válido.')
  end

  def snapshot_reversa_nota_coincide
    original = partida_origen
    nota = origen
    gl = detalle_asiento_contable
    gl_original = original.detalle_asiento_contable
    valido = nota.is_a?(Nota) && original.origen_type == 'Nota' && original.origen_id == nota.id &&
      lado == 'debito' && fuente_tasa == 'reversa' && cabecera_factura_id == original.cabecera_factura_id &&
      cliente_id == original.cliente_id && divisa_id == original.divisa_id && tasa_cambio_id == original.tasa_cambio_id &&
      configuracion_moneda_extranjera_id == original.configuracion_moneda_extranjera_id &&
      configuracion_moneda_extranjera_version == original.configuracion_moneda_extranjera_version &&
      divisa_codigo_snapshot == original.divisa_codigo_snapshot && fecha_tasa == original.fecha_tasa &&
      importe_divisa == original.importe_divisa && tasa_aplicada == original.tasa_aplicada &&
      importe_funcional == original.importe_funcional && fecha_operacion >= original.fecha_operacion &&
      origen_detalle_type == original.origen_detalle_type && origen_detalle_id == original.origen_detalle_id &&
      gl&.rol_contable == 'cuenta_por_cobrar' && gl.origen_type == 'Nota' && gl.origen_id == nota.id &&
      gl.origen_detalle_type == original.origen_detalle_type && gl.origen_detalle_id == original.origen_detalle_id &&
      gl.cuenta_contable_auxiliar_id == gl_original&.cuenta_contable_auxiliar_id &&
      gl.cuenta_contable_control_id == gl_original&.cuenta_contable_control_id &&
      (original.evento == 'nota_debito' ?
        gl.valor_credito.to_d == original.importe_funcional && gl.valor_debito.to_d.zero? :
        gl.valor_debito.to_d == original.importe_funcional && gl.valor_credito.to_d.zero?)
    errors.add(:base, 'La reversa debe compensar exactamente la nota de crédito CxC.') unless valido
  rescue NoMethodError, TypeError, ArgumentError
    errors.add(:base, 'El snapshot de reversa de nota de crédito CxC no es válido.')
  end

  def decimal_snapshot(value)
    value.blank? ? BigDecimal('0') : BigDecimal(value.to_s)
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
    Contabilidad::FeatureGateMonedaExtranjera.asegurar_partida_cxc_fx_habilitada!(evento: evento, partida: self)
  rescue Contabilidad::FeatureGateMonedaExtranjera::Error => error
    errors.add(:base, error.message)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las partidas del subledger FX son append-only; registre un evento de reversa o ajuste.')
    throw(:abort)
  end
end
