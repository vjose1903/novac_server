require 'bigdecimal'

class PartidaCuentaPagarDivisa < ApplicationRecord
  self.table_name = 'partidas_cuentas_pagar_divisas'

  EVENTOS = %w[factura apertura pago reversa nota_credito_compra reversa_nota_credito_compra reversa_factura revaluacion reversa_revaluacion].freeze
  LADOS = %w[credito debito].freeze
  FUENTES_TASA = %w[tasa_cambio_por_fecha captura_manual valor_en_libros reversa apertura].freeze

  belongs_to :cabecera_factura
  belongs_to :suplidor
  belongs_to :divisa
  belongs_to :tasa_cambio, optional: true
  belongs_to :detalle_asiento_contable, optional: true
  belongs_to :apertura_auxiliar_documento, optional: true
  belongs_to :linea_revaluacion_auxiliar_fx, optional: true
  belongs_to :pago_factura, optional: true
  belongs_to :pago_factura_detalle, optional: true
  belongs_to :aplicacion_pago_factura_divisa, optional: true
  belongs_to :tender_pago_factura_divisa, optional: true
  belongs_to :partida_origen, class_name: 'PartidaCuentaPagarDivisa', optional: true
  belongs_to :reversion_pago_factura_divisa, optional: true
  belongs_to :nota_credito_compra, optional: true
  belongs_to :reversion_nota_credito_compra, optional: true

  validates :evento, inclusion: { in: EVENTOS }
  validates :lado, inclusion: { in: LADOS }
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :divisa_codigo_snapshot, :idempotency_key, :fecha_operacion, :fecha_tasa, presence: true
  validates :idempotency_key, uniqueness: true
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :tasa_aplicada, :importe_funcional, numericality: { greater_than: 0 }
  validates :importe_divisa, numericality: { greater_than: 0 }, unless: :revaluacion_fx?
  validates :importe_divisa, numericality: { equal_to: 0 }, if: :revaluacion_fx?

  validate :atributos_segun_evento
  validate :revision_unica_para_fuente
  validate :snapshot_compra_coincide, if: -> { evento == 'factura' }
  validate :snapshot_apertura_coincide, if: -> { evento == 'apertura' }
  validate :linea_cxp_factura_coincide, if: -> { evento == 'factura' }
  validate :snapshot_pago_coincide, if: -> { evento == 'pago' }
  validate :snapshot_reversa_coincide, if: -> { evento == 'reversa' }
  validate :snapshot_nota_credito_compra_coincide, if: -> { evento == 'nota_credito_compra' }
  validate :snapshot_reversa_nota_credito_coincide, if: -> { evento == 'reversa_nota_credito_compra' }
  validate :snapshot_reversa_factura_coincide, if: -> { evento == 'reversa_factura' }
  validate :snapshot_revaluacion_coincide, if: :revaluacion_fx?
  validate :proteger_revaluacion_pendiente, unless: :revaluacion_fx?
  validate :bloquear_escritura_pago_fx, if: -> { %w[pago reversa].include?(evento) }
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def origen_inicial_coincide?
    return true if evento == 'factura'
    evento == 'apertura' && apertura_valida?
  end

  private

  def revaluacion_fx?
    %w[revaluacion reversa_revaluacion].include?(evento)
  end

  def snapshot_revaluacion_coincide
    Contabilidad::RevaluacionAuxiliaresFx.validar_partida!(self, 'cxp')
  rescue Contabilidad::RevaluacionAuxiliaresFx::Error => error
    errors.add(:base, error.message)
  end

  def proteger_revaluacion_pendiente
    return unless new_record? && cabecera_factura_id && fecha_operacion

    Contabilidad::RevaluacionAuxiliaresFx.verificar_reversa_pendiente!('cxp', cabecera_factura_id, fecha_operacion)
  rescue Contabilidad::RevaluacionAuxiliaresFx::Error => error
    errors.add(:base, error.message)
  end

  def apertura_valida?
    doc = apertura_auxiliar_documento
    doc && doc.aprobado? && doc.tipo == 'cxp' && doc.cabecera_factura_id == cabecera_factura_id &&
      doc.entidad_id == suplidor_id && doc.divisa_id == divisa_id && doc.divisa_codigo == divisa_codigo_snapshot &&
      partida_origen_id.nil? && detalle_asiento_contable_id.nil? && tasa_cambio_id.nil? &&
      doc.fecha_corte == fecha_operacion && doc.fecha_tasa == fecha_tasa && fuente_tasa == 'apertura' && lado == 'credito' &&
      doc.importe_divisa == importe_divisa && doc.tasa_aplicada == tasa_aplicada && doc.importe_funcional == importe_funcional
  end

  def snapshot_apertura_coincide
    errors.add(:base, 'La partida no coincide con la apertura aprobada.') unless apertura_valida?
  end

  def atributos_segun_evento
    esperado = {
      'factura' => ['credito', 'tasa_cambio_por_fecha'],
      'apertura' => ['credito', 'apertura'],
      'pago' => ['debito', 'valor_en_libros'],
      'reversa' => ['credito', 'reversa'],
      'nota_credito_compra' => ['debito', 'valor_en_libros'],
      'reversa_nota_credito_compra' => ['credito', 'reversa'],
      'reversa_factura' => ['debito', 'reversa']
    }[evento]
    return unless esperado

    errors.add(:lado, "debe ser #{esperado[0]} para el evento #{evento}.") unless lado == esperado[0]
    errors.add(:fuente_tasa, "debe ser #{esperado[1]} para el evento #{evento}.") unless fuente_tasa == esperado[1]
    if %w[factura apertura].include?(evento)
      if [pago_factura_id, pago_factura_detalle_id, aplicacion_pago_factura_divisa_id,
          tender_pago_factura_divisa_id, partida_origen_id, reversion_pago_factura_divisa_id,
          nota_credito_compra_id, reversion_nota_credito_compra_id].any?(&:present?)
        errors.add(:base, 'La partida inicial no puede vincular datos de pago o reversa.')
      end
    elsif evento == 'pago'
      errors.add(:base, 'El pago FX requiere aplicación, tender y partida de factura origen.') unless
        pago_factura && pago_factura_detalle && aplicacion_pago_factura_divisa && tender_pago_factura_divisa &&
        partida_origen&.origen_inicial_coincide? && reversion_pago_factura_divisa_id.nil?
    elsif evento == 'reversa'
      errors.add(:base, 'La reversa FX requiere una partida de pago origen y su encabezado completo.') unless
        pago_factura && pago_factura_detalle && aplicacion_pago_factura_divisa && tender_pago_factura_divisa &&
        partida_origen&.evento == 'pago' && reversion_pago_factura_divisa &&
        nota_credito_compra_id.nil? && reversion_nota_credito_compra_id.nil?
    elsif evento == 'nota_credito_compra'
      errors.add(:base, 'La NC de compra requiere solo la nota recibida como origen.') unless
        nota_credito_compra && reversion_nota_credito_compra_id.nil? && partida_origen_id.nil? &&
        pago_factura_id.nil? && pago_factura_detalle_id.nil? && aplicacion_pago_factura_divisa_id.nil? &&
        tender_pago_factura_divisa_id.nil? && reversion_pago_factura_divisa_id.nil?
    elsif evento == 'reversa_nota_credito_compra'
      errors.add(:base, 'La reversa de NC requiere la partida original y el encabezado compensatorio.') unless
        partida_origen&.evento == 'nota_credito_compra' && reversion_nota_credito_compra &&
        nota_credito_compra_id.nil? && reversion_pago_factura_divisa_id.nil? && pago_factura_id.nil? &&
        pago_factura_detalle_id.nil? && aplicacion_pago_factura_divisa_id.nil? && tender_pago_factura_divisa_id.nil?
    elsif evento == 'reversa_factura'
      errors.add(:base, 'La reversa de factura requiere la partida inicial y no admite pagos ni notas.') unless
        partida_origen&.evento == 'factura' && pago_factura_id.nil? && pago_factura_detalle_id.nil? &&
        aplicacion_pago_factura_divisa_id.nil? && tender_pago_factura_divisa_id.nil? &&
        reversion_pago_factura_divisa_id.nil? && nota_credito_compra_id.nil? && reversion_nota_credito_compra_id.nil?
    end
  end

  def revision_unica_para_fuente
    return unless revision && evento

    relation = case evento
    when 'factura', 'apertura'
      self.class.where(cabecera_factura_id: cabecera_factura_id, evento: evento, revision: revision)
    when 'pago'
      self.class.where(aplicacion_pago_factura_divisa_id: aplicacion_pago_factura_divisa_id, evento: evento, revision: revision)
    when 'reversa'
      self.class.where(partida_origen_id: partida_origen_id, evento: evento, revision: revision)
    when 'nota_credito_compra'
      self.class.where(nota_credito_compra_id: nota_credito_compra_id, evento: evento, revision: revision)
    when 'reversa_nota_credito_compra', 'reversa_factura'
      self.class.where(partida_origen_id: partida_origen_id, evento: evento, revision: revision)
    end
    return unless relation && relation.where.not(id: id).exists?

    errors.add(:revision, 'ya existe para esta fuente y evento.')
  end

  def snapshot_reversa_factura_coincide
    original = partida_origen
    detalle = detalle_asiento_contable
    asiento = detalle&.cabeza_asiento_contable
    posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_compra_reversa',
      origen_type: 'CabeceraFactura', origen_id: cabecera_factura_id, estado: 'procesada',
      cabeza_asiento_contable_id: asiento&.id)
    valido = Inventario::PoliticaFaltantes::HABILITADA && original&.evento == 'factura' &&
      original.cabecera_factura_id == cabecera_factura_id && original.suplidor_id == suplidor_id &&
      original.divisa_id == divisa_id && original.tasa_cambio_id == tasa_cambio_id &&
      original.divisa_codigo_snapshot == divisa_codigo_snapshot && original.fecha_tasa == fecha_tasa &&
      original.importe_divisa == importe_divisa && original.tasa_aplicada == tasa_aplicada &&
      original.importe_funcional == importe_funcional && fecha_operacion >= original.fecha_operacion &&
      detalle&.rol_contable == 'cuenta_por_pagar' && detalle.origen_type == 'CabeceraFactura' &&
      detalle.origen_id == cabecera_factura_id && detalle.tercero_type == 'Suplidor' && detalle.tercero_id == suplidor_id &&
      detalle.cuenta_contable_auxiliar_id == original.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
      detalle.cuenta_contable_control_id == original.detalle_asiento_contable&.cuenta_contable_control_id &&
      detalle.valor_debito.to_d == importe_funcional.to_d && detalle.valor_credito.nil? &&
      asiento&.estado && asiento.is_validated && posting&.procesada_historicamente?
    errors.add(:base, 'La reversa CxP debe compensar exactamente la factura y su asiento histórico.') unless valido
  end

  def snapshot_nota_credito_compra_coincide
    nota = nota_credito_compra
    factura = nota&.cabecera_factura
    origen = self.class.find_by(cabecera_factura_id: cabecera_factura_id, evento: 'factura', lado: 'credito')
    detalle_original = origen&.detalle_asiento_contable
    detalle_nota = detalle_asiento_contable
    valido = nota && factura && origen && !nota.dispuesta? &&
      nota.cabecera_factura_id.to_s == cabecera_factura_id.to_s &&
      nota.suplidor_id.to_s == suplidor_id.to_s && nota.divisa_id.to_s == divisa_id.to_s &&
      nota.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s &&
      nota.fecha_equivalente&.to_date == fecha_operacion&.to_date &&
      origen.fecha_tasa&.to_date == fecha_tasa&.to_date &&
      origen.tasa_cambio_id.to_s == tasa_cambio_id.to_s &&
      detalle_nota&.cuenta_contable_auxiliar_id.to_s == detalle_original&.cuenta_contable_auxiliar_id.to_s &&
      detalle_nota&.cuenta_contable_control_id.to_s == detalle_original&.cuenta_contable_control_id.to_s &&
      detalle_nota&.entidad_type.to_s == detalle_original&.entidad_type.to_s &&
      detalle_nota&.entidad_id.to_s == detalle_original&.entidad_id.to_s &&
      detalle_nota&.cuenta_comun == detalle_original&.cuenta_comun &&
      decimal(nota.importe_divisa, 6) == decimal(importe_divisa, 6) &&
      decimal(nota.tasa_factura_snapshot, 10) == decimal(tasa_aplicada, 10) &&
      decimal(nota.importe_funcional_estimado, 6) == decimal(importe_funcional, 6) &&
      linea_cxp_nota_procesada?(nota, lado: 'debito', importe: importe_funcional)
    errors.add(:base, 'La partida CxP de la NC debe coincidir con su captura FX, carrying histórico y posting procesado.') unless valido
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida CxP de la NC no contiene un snapshot monetario válido.')
  end

  def snapshot_reversa_nota_credito_coincide
    original = partida_origen
    reversion = reversion_nota_credito_compra
    detalle_original = original&.detalle_asiento_contable
    detalle_reverso = detalle_asiento_contable
    valido = original&.evento == 'nota_credito_compra' && original.lado == 'debito' &&
      original.nota_credito_compra_id.to_s == reversion&.nota_credito_compra_id.to_s &&
      reversion&.fecha_efectiva&.to_date == fecha_operacion&.to_date &&
      reversion&.cabeza_asiento_original_id.to_s == detalle_original&.cabeza_asiento_contable_id.to_s &&
      reversion&.cabeza_asiento_reverso_id.to_s == detalle_reverso&.cabeza_asiento_contable_id.to_s &&
      cabecera_factura_id.to_s == original.cabecera_factura_id.to_s &&
      suplidor_id.to_s == original.suplidor_id.to_s && divisa_id.to_s == original.divisa_id.to_s &&
      tasa_cambio_id.to_s == original.tasa_cambio_id.to_s && fecha_tasa.to_date == original.fecha_tasa.to_date &&
      divisa_codigo_snapshot.to_s == original.divisa_codigo_snapshot.to_s &&
      decimal(importe_divisa, 6) == decimal(original.importe_divisa, 6) &&
      decimal(tasa_aplicada, 10) == decimal(original.tasa_aplicada, 10) &&
      decimal(importe_funcional, 6) == decimal(original.importe_funcional, 6) &&
      detalle_original && detalle_reverso && detalle_original.rol_contable.to_s == 'cuenta_por_pagar_fx' &&
      detalle_reverso.rol_contable.to_s == detalle_original.rol_contable.to_s &&
      detalle_reverso.origen_type == 'NotaCreditoCompra' &&
      detalle_reverso.origen_id.to_s == original.nota_credito_compra_id.to_s &&
      detalle_reverso.cuenta_contable_auxiliar_id.to_s == detalle_original.cuenta_contable_auxiliar_id.to_s &&
      detalle_reverso.cuenta_contable_control_id.to_s == detalle_original.cuenta_contable_control_id.to_s &&
      detalle_reverso.tercero_type.to_s == detalle_original.tercero_type.to_s &&
      detalle_reverso.tercero_id.to_s == detalle_original.tercero_id.to_s &&
      decimal_lado_gl(detalle_reverso.valor_credito, 6) == decimal_lado_gl(detalle_original.valor_debito, 6) &&
      decimal_lado_gl(detalle_reverso.valor_debito, 6).zero? &&
      linea_cxp_nota_procesada?(reversion.nota_credito_compra, lado: 'credito', importe: importe_funcional,
        evento_key: 'nota_credito_compra_fx_reversa', asiento_id: detalle_reverso&.cabeza_asiento_contable_id)
    errors.add(:base, 'La partida de reversa debe espejear exactamente la línea CxP FX de la NC contabilizada.') unless valido
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida de reversa de NC no contiene un snapshot válido.')
  end

  def linea_cxp_nota_procesada?(nota, lado:, importe:, evento_key: 'nota_credito_compra_fx', asiento_id: nil)
    return false unless nota

    contabilizacion = ContabilizacionAutomatica.find_by(
      cabeza_asiento_contable_id: asiento_id.presence || detalle_asiento_contable&.cabeza_asiento_contable_id,
      evento_key: evento_key, origen_type: 'NotaCreditoCompra', origen_id: nota.id, estado: 'procesada'
    )
    detalle = detalle_asiento_contable
    asiento = detalle&.cabeza_asiento_contable
    debit = lado == 'debito' ? importe : 0
    credit = lado == 'credito' ? importe : 0
    detalle&.rol_contable.to_s == 'cuenta_por_pagar_fx' && asiento&.estado == true && asiento&.is_validated == true &&
      detalle.origen_type == 'NotaCreditoCompra' && detalle.origen_id.to_s == nota.id.to_s &&
      detalle.tercero_type == 'Suplidor' && detalle.tercero_id.to_s == suplidor_id.to_s &&
      detalle.cuenta_contable_auxiliar&.estado && contabilizacion.present? &&
      decimal_lado_gl(detalle.valor_debito, 6) == decimal_lado_gl(debit, 6) &&
      decimal_lado_gl(detalle.valor_credito, 6) == decimal_lado_gl(credit, 6)
  end

  def snapshot_compra_coincide
    factura = cabecera_factura
    valido = factura&.tipo.to_s.casecmp('compra').zero? &&
      factura.condicion.to_s.casecmp('crédito').zero? &&
      factura.suplidor_id.to_s == suplidor_id.to_s &&
      factura.divisa_id.to_s == divisa_id.to_s &&
      factura.tasa_cambio_id.to_s == tasa_cambio_id.to_s &&
      factura.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s &&
      factura.fecha_equivalente&.to_date == fecha_operacion&.to_date &&
      factura.tasa_fecha_aplicada&.to_date == fecha_tasa&.to_date &&
      decimal(factura.tasa_aplicada, 10) == decimal(tasa_aplicada, 10) &&
      decimal(factura.total_factura, 6) == decimal(importe_divisa, 6) &&
      divisa&.is_principal == false &&
      divisa_id.to_s == factura.divisa_id.to_s && tasa_cambio_id.to_s == factura.tasa_cambio_id.to_s &&
      (decimal(importe_divisa, 6) * decimal(tasa_aplicada, 10)).round(6, BigDecimal::ROUND_HALF_UP) ==
        decimal(importe_funcional, 6)

    errors.add(:base, 'La partida CxP FX no coincide con el snapshot histórico de la factura de compra.') unless valido
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida CxP FX no contiene un snapshot monetario válido.')
  end

  def linea_cxp_factura_coincide
    detalle = detalle_asiento_contable
    asiento = detalle&.cabeza_asiento_contable
    contabilizacion = ContabilizacionAutomatica.find_by(
      cabeza_asiento_contable_id: asiento&.id,
      evento_key: 'factura_compra_credito_extranjera',
      origen_type: 'CabeceraFactura',
      origen_id: cabecera_factura_id,
      estado: 'procesada'
    )
    es_linea = detalle&.rol_contable.to_s == 'cuenta_por_pagar' &&
      asiento&.estado == true && asiento&.is_validated == true &&
      detalle.origen_type == 'CabeceraFactura' && detalle.origen_id.to_s == cabecera_factura_id.to_s &&
      detalle.tercero_type == 'Suplidor' && detalle.tercero_id.to_s == suplidor_id.to_s &&
      detalle.cuenta_contable_auxiliar&.estado && contabilizacion.present? &&
      decimal(detalle.valor_credito, 6) == decimal(importe_funcional, 6) &&
      decimal_lado_gl(detalle.valor_debito, 6).zero?
    errors.add(:detalle_asiento_contable, 'debe ser el único crédito de CxP procesado de la factura por su valor funcional.') unless es_linea
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:detalle_asiento_contable, 'no contiene un crédito CxP válido.')
  end

  def snapshot_pago_coincide
    aplicacion = aplicacion_pago_factura_divisa
    tender = tender_pago_factura_divisa
    origen = partida_origen
    valido = aplicacion && tender && origen &&
      aplicacion.pago_factura_id.to_s == pago_factura_id.to_s &&
      aplicacion.pago_factura_detalle_id.to_s == pago_factura_detalle_id.to_s &&
      aplicacion.cabecera_factura_id.to_s == cabecera_factura_id.to_s &&
      aplicacion.suplidor_id.to_s == suplidor_id.to_s &&
      aplicacion.divisa_id.to_s == divisa_id.to_s &&
      aplicacion.partida_cuenta_pagar_divisa_id.to_s == origen.id.to_s &&
      origen.origen_inicial_coincide? && origen.cabecera_factura_id.to_s == cabecera_factura_id.to_s &&
      tender.pago_factura_id.to_s == pago_factura_id.to_s &&
      tender.divisa_id.to_s == divisa_id.to_s &&
      aplicacion.fecha_operacion&.to_date == fecha_operacion&.to_date &&
      origen.fecha_tasa&.to_date == fecha_tasa&.to_date &&
      origen.tasa_cambio_id.to_s == tasa_cambio_id.to_s &&
      decimal(aplicacion.importe_aplicado_divisa, 6) == decimal(importe_divisa, 6) &&
      decimal(aplicacion.tasa_carrying_aplicada, 10) == decimal(tasa_aplicada, 10) &&
      decimal(aplicacion.importe_funcional_liberado, 6) == decimal(importe_funcional, 6) &&
      decimal(tender.importe_divisa, 6) >= decimal(importe_divisa, 6) &&
      divisa_codigo_snapshot.to_s == aplicacion.divisa_codigo_snapshot.to_s &&
      pago_factura&.suplidor_id.to_s == suplidor_id.to_s
    errors.add(:base, 'La partida de pago CxP FX no coincide con su aplicación por factura, tender y partida inicial.') unless valido
    validar_linea_procesada(
      evento_key: 'pago_suplidor_fx', origen_type: 'PagoFactura', origen_id: pago_factura_id,
      lado_gl: 'debito', importe: importe_funcional, rol: 'cuenta_por_pagar_fx',
      detalle_origen_type: 'PagoFacturaDetalle', detalle_origen_id: pago_factura_detalle_id
    )
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida de pago CxP FX no contiene snapshots válidos.')
  end

  def snapshot_reversa_coincide
    original = partida_origen
    reversion = reversion_pago_factura_divisa
    detalle_original = original&.detalle_asiento_contable
    detalle_reverso = detalle_asiento_contable
    valido = original&.evento == 'pago' && original.lado == 'debito' &&
      reversion&.pago_factura_id.to_s == original.pago_factura_id.to_s &&
      reversion&.contabilizacion_automatica_original&.cabeza_asiento_contable_id.to_s == detalle_original&.cabeza_asiento_contable_id.to_s &&
      reversion&.contabilizacion_automatica_reversa&.cabeza_asiento_contable_id.to_s == detalle_reverso&.cabeza_asiento_contable_id.to_s &&
      reversion&.fecha_efectiva&.to_date == fecha_operacion&.to_date &&
      pago_factura_id.to_s == original.pago_factura_id.to_s &&
      pago_factura_detalle_id.to_s == original.pago_factura_detalle_id.to_s &&
      aplicacion_pago_factura_divisa_id.to_s == original.aplicacion_pago_factura_divisa_id.to_s &&
      tender_pago_factura_divisa_id.to_s == original.tender_pago_factura_divisa_id.to_s &&
      cabecera_factura_id.to_s == original.cabecera_factura_id.to_s &&
      suplidor_id.to_s == original.suplidor_id.to_s && divisa_id.to_s == original.divisa_id.to_s &&
      tasa_cambio_id.to_s == original.tasa_cambio_id.to_s && fecha_tasa.to_date == original.fecha_tasa.to_date &&
      divisa_codigo_snapshot.to_s == original.divisa_codigo_snapshot.to_s &&
      decimal(importe_divisa, 6) == decimal(original.importe_divisa, 6) &&
      decimal(tasa_aplicada, 10) == decimal(original.tasa_aplicada, 10) &&
      decimal(importe_funcional, 6) == decimal(original.importe_funcional, 6) &&
      detalle_original && detalle_reverso && detalle_original.rol_contable.to_s == 'cuenta_por_pagar_fx' &&
      detalle_reverso.rol_contable.to_s == detalle_original.rol_contable.to_s &&
      detalle_reverso.origen_type == 'PagoFactura' &&
      detalle_reverso.origen_id.to_s == reversion.pago_factura_id.to_s &&
      detalle_reverso.origen_detalle_type == detalle_original.origen_detalle_type &&
      detalle_reverso.origen_detalle_id.to_s == detalle_original.origen_detalle_id.to_s &&
      detalle_reverso.cuenta_contable_auxiliar_id.to_s == detalle_original.cuenta_contable_auxiliar_id.to_s &&
      detalle_reverso.cuenta_contable_control_id.to_s == detalle_original.cuenta_contable_control_id.to_s &&
      detalle_reverso.tercero_type.to_s == detalle_original.tercero_type.to_s &&
      detalle_reverso.tercero_id.to_s == detalle_original.tercero_id.to_s &&
      detalle_reverso.entidad_type.to_s == detalle_original.entidad_type.to_s &&
      detalle_reverso.entidad_id.to_s == detalle_original.entidad_id.to_s &&
      detalle_reverso.cuenta_comun == detalle_original.cuenta_comun &&
      decimal_lado_gl(detalle_reverso.valor_credito, 6) == decimal_lado_gl(detalle_original.valor_debito, 6) &&
      decimal_lado_gl(detalle_reverso.valor_debito, 6).zero?

    errors.add(:base, 'La partida de reversa debe espejear exactamente el pago FX y su línea histórica de CxP.') unless valido
  rescue ArgumentError, TypeError, FloatDomainError, NoMethodError
    errors.add(:base, 'La partida de reversa CxP FX no contiene un snapshot válido.')
  end

  def validar_linea_procesada(evento_key:, origen_type:, origen_id:, lado_gl:, importe:, rol:, detalle_origen_type:, detalle_origen_id:)
    detalle = detalle_asiento_contable
    asiento = detalle&.cabeza_asiento_contable
    contabilizacion = ContabilizacionAutomatica.find_by(
      cabeza_asiento_contable_id: asiento&.id,
      evento_key: evento_key,
      origen_type: origen_type,
      origen_id: origen_id,
      estado: 'procesada'
    )
    valor_debito = lado_gl == 'debito' ? importe : 0
    valor_credito = lado_gl == 'credito' ? importe : 0
    es_linea = detalle&.rol_contable.to_s == rol &&
      asiento&.estado == true && asiento&.is_validated == true &&
      detalle.origen_type == origen_type && detalle.origen_id.to_s == origen_id.to_s &&
      (!detalle_origen_type || (detalle.origen_detalle_type == detalle_origen_type && detalle.origen_detalle_id.to_s == detalle_origen_id.to_s)) &&
      detalle.tercero_type == 'Suplidor' && detalle.tercero_id.to_s == suplidor_id.to_s &&
      detalle.cuenta_contable_auxiliar&.estado && contabilizacion.present? &&
      decimal_lado_gl(detalle.valor_debito, 6) == decimal_lado_gl(valor_debito, 6) &&
      decimal_lado_gl(detalle.valor_credito, 6) == decimal_lado_gl(valor_credito, 6)
    errors.add(:detalle_asiento_contable, 'debe corresponder a la línea GL procesada de CxP con importe, tercero y origen coincidentes.') unless es_linea
  rescue ArgumentError, TypeError, FloatDomainError
    errors.add(:detalle_asiento_contable, 'contiene importes GL no válidos para el snapshot CxP FX.')
  end

  def bloquear_escritura_pago_fx
    return if Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    errors.add(:base, 'La escritura de pagos y reversas CxP FX permanece bloqueada hasta completar la revisión integral del circuito.')
  end

  def decimal(value, scale)
    raise ArgumentError if value.blank?

    BigDecimal(value.to_s).round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def decimal_lado_gl(value, scale)
    return BigDecimal('0') if value.nil?

    importe = BigDecimal(value.to_s)
    raise ArgumentError unless importe.finite?

    importe.round(scale, BigDecimal::ROUND_HALF_UP)
  end

  def rechazar_mutacion
    errors.add(:base, 'Las partidas CxP FX son append-only; registre un evento compensatorio.')
    throw(:abort)
  end
end
