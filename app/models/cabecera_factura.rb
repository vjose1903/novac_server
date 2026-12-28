require 'bigdecimal'

class CabeceraFactura < ApplicationRecord
  def self.dgii_creation_context
    Thread.current[:novac_dgii_creation_context] ||= {}
    Thread.current[:novac_dgii_creation_context][name] ||= {}
  end

  TOLERANCIA_IMPORTES_FACTURA = BigDecimal('0.01').freeze
  MENSAJE_BLOQUEO_ASIENTO_PROCESADO = 'La factura tiene un asiento automático procesado y no se puede modificar, anular ni eliminar. Se requiere un flujo seguro de reversa antes de cambiarla; ese flujo todavía no está disponible.'.freeze

  attr_accessor :inventory_idempotency_key, :inventario_costeo_configuracion_snapshot, :diferir_efectos_venta_electronica

  belongs_to :tipo_factura
  belongs_to :suplidor, optional: true
  belongs_to :divisa, optional: true
  belongs_to :tasa_cambio, optional: true
  belongs_to :cliente,  optional: true
  belongs_to :user
  belongs_to :vendedor, class_name: 'User', optional: true

  has_many :detalle_facturas, dependent: :destroy
  has_many :detalle_recibos,  dependent: :destroy
  has_many :aplicaciones_recibo_divisas, class_name: 'AplicacionReciboDivisa', dependent: :restrict_with_error
  has_many :partidas_cuentas_pagar_divisas, class_name: 'PartidaCuentaPagarDivisa', dependent: :restrict_with_error
  has_many :notas_credito_compras, class_name: 'NotaCreditoCompra', dependent: :restrict_with_error
  has_one :reversion_factura_recepcion_compra, class_name: 'ReversionFacturaRecepcionCompra', dependent: :restrict_with_error
  has_many :aplicaciones_pago_factura_divisas, class_name: 'AplicacionPagoFacturaDivisa', dependent: :restrict_with_error
  has_many :pago_factura_detalles, dependent: :destroy
  has_many :metodos_de_pago, as: :metodo_de_pago_able, class_name: 'MetodoDePago', dependent: :destroy
  has_many :facturas_aplicadas
  has_one :dgii_send_job, as: :document, dependent: :restrict_with_error
  has_one :reconocimiento_venta_electronica, dependent: :restrict_with_error

  def dgii_print_mode
    if (reemplazo = ReemplazoFiscalElectronico.find_by(factura_fiscal_id: id))
      return 'normal' if reemplazo.estado == 'aplicado'
      return reemplazo.estado == 'rechazado' ? 'blocked' : 'wait'
    end
    if (reconocimiento = reconocimiento_venta_electronica) && reconocimiento.estado != 'aplicado'
      return reconocimiento.estado == 'rechazado' ? 'blocked' : 'wait'
    end
    return 'normal' if %w[accepted accepted_conditional].include?(dgii_fiscal_status)
    return 'blocked' if dgii_fiscal_status == 'rejected' || dgii_send_status == 'needs_review'
    return 'contingency' if dgii_contingency

    'wait'
  end

  def dgii_send_job_id
    dgii_send_job&.id
  end

  has_one  :document_reference_as_origin, -> { order(id: :desc) }, :as => :document_origin,     dependent: :destroy, class_name: 'DocumentReference'
  has_one  :document_reference_as_referenced, :as => :document_referenced, dependent: :destroy, class_name: 'DocumentReference'

  has_many :movimientos_viaje, dependent: :destroy

  validates :tipo_factura,              presence: { :message => 'El tipo de la factura no puede estar vacio.' }
  validate :fecha_equivalente_no_modificable_despues_dgii, on: :update
  validate :bloquear_venta_en_moneda_extranjera
  before_update :proteger_snapshot_monetario_fx
  before_update :proteger_snapshot_cargos_indirectos
  before_destroy -> { proteger_snapshot_cargos_indirectos(true) }
  before_update :proteger_liquidacion_tarjeta
  before_destroy :proteger_liquidacion_tarjeta
  before_update :proteger_anticipo_contable
  before_destroy -> { proteger_anticipo_contable(true) }
  before_update :proteger_retencion_aplicada
  before_destroy -> { proteger_retencion_aplicada(true) }
  before_update :proteger_ajuste_cobro
  before_destroy -> { proteger_ajuste_cobro(true) }
  before_update :proteger_nota_credito_compra_local
  before_destroy -> { proteger_nota_credito_compra_local(true) }
  before_destroy :proteger_borrado_snapshot_monetario_fx
  before_update :proteger_partida_cxp_fx
  before_destroy :proteger_borrado_partida_cxp_fx
  before_update :proteger_factura_recepcion_compra
  before_destroy -> { proteger_factura_recepcion_compra(true) }
  before_create :proteger_creacion_apertura_auxiliar
  before_update :proteger_apertura_auxiliar
  before_update :proteger_reconocimiento_electronico
  before_destroy -> { proteger_reconocimiento_electronico(true) }
  before_destroy :proteger_apertura_auxiliar
  before_update :proteger_origen_conversion_informativa
  before_destroy :proteger_origen_conversion_informativa

  def proteger_origen_conversion_informativa
    return unless persisted? && %w[cotizacion pre_venta].include?(tipo_in_database.to_s.downcase)
    CabeceraFactura.lock.find(id)
    return unless Contabilidad::ConversionInformativa.origen_protegido?(id)
    errors.add(:base, 'El documento informativo conserva una conversión histórica.')
    throw :abort
  end

  # Callbacks
  after_create :generar_identificador

  def proteger_liquidacion_tarjeta
    LiquidacionTarjeta.bloquear_origen!('CabeceraFactura', id)
  rescue ArgumentError => error
    errors.add(:base, error.message)
    throw(:abort)
  end

  def proteger_anticipo_contable(destruyendo = false)
    return if !destruyendo && (changes_to_save.keys - %w[balance pagada fecha_completada updated_at]).empty?
    return unless AplicacionAnticipoContable.where(cabecera_factura_id: id)
      .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists?

    errors.add(:base, 'La factura tiene anticipos aplicados; reviértalos antes de modificarla.')
    throw(:abort)
  end

  def proteger_retencion_aplicada(destruyendo = false)
    return if !destruyendo && (changes_to_save.keys - %w[balance pagada fecha_completada updated_at]).empty?
    return unless RetencionAplicadaContable.activas.exists?(cabecera_factura_id: id)

    errors.add(:base, 'La factura tiene retenciones aplicadas; reviértalas antes de modificarla.')
    throw(:abort)
  end

  def proteger_ajuste_cobro(destruyendo = false)
    return if !destruyendo && (changes_to_save.keys - %w[balance pagada fecha_completada updated_at]).empty?
    return unless AjusteCobroContable.activas.exists?(cabecera_factura_id: id)

    errors.add(:base, 'La factura tiene descuentos financieros aplicados; reviértalos antes de modificarla.')
    throw(:abort)
  end

  def proteger_nota_credito_compra_local(destruyendo = false)
    return if !destruyendo && @actualizando_saldo_nc_compra_local &&
      (changes_to_save.keys - %w[balance pagada fecha_completada updated_at]).empty?
    return if !destruyendo && changes_to_save.empty?
    activas = AplicacionNotaCreditoCompraLocal.where(cabecera_factura_id: id)
      .where.not(nota_credito_compra_id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id))
    return unless activas.exists?
    errors.add(:base, 'La compra tiene una nota de crédito local activa; reviértala antes de modificar o liquidar la factura.')
    throw(:abort)
  end

  # Únicamente la aprobación de apertura crea estas cabeceras técnicas; no emiten
  # documentos fiscales ni ejecutan el proceso normal de ventas o compras.
  def registrar_cabecera_apertura_auxiliar!
    raise ArgumentError, 'Se requiere una cabecera nueva de apertura.' unless new_record? && es_apertura_auxiliar?
    @creando_apertura_auxiliar = true
    save!(validate: false)
  ensure
    @creando_apertura_auxiliar = false
  end

  def actualizar_saldo_apertura_auxiliar!(atributos)
    raise ArgumentError, 'La operación requiere una cabecera de apertura.' unless es_apertura_auxiliar?
    @actualizando_apertura_auxiliar = true
    update!(atributos.slice(:balance, :pagada, :fecha_completada))
  ensure
    @actualizando_apertura_auxiliar = false
  end

  # ===================================================================================================================================================

  private

  def proteger_factura_recepcion_compra(destruyendo = false)
    return unless persisted? && AsignacionRecepcionCompra.exists?(detalle_factura_id: detalle_facturas.select(:id))
    return if (@revirtiendo_factura_recepcion || @actualizando_saldo_nc_compra_local) &&
      (changes_to_save.keys - %w[estado balance pagada fecha_completada updated_at]).empty?
    return if !destruyendo && changes_to_save.empty?

    errors.add(:base, 'La factura conserva una recepción valorizada; utilice su reversa contable.')
    throw(:abort)
  end

  public

  def revertir_factura_desde_recepcion!(reversion)
    raise ArgumentError, 'La reversa debe estar vinculada a esta factura.' unless reversion.cabecera_factura_id == id &&
      self.class.connection.transaction_open?
    @revirtiendo_factura_recepcion = true
    update!(estado: false, balance: 0, pagada: true, fecha_completada: reversion.fecha_efectiva)
  ensure
    @revirtiendo_factura_recepcion = false
  end

  # Solo los servicios de pago y reversa que publican la CxP histórica pueden
  # modificar el saldo operativo de una factura enlazada a recepción.
  def actualizar_saldo_desde_recepcion!(atributos)
    raise ArgumentError, 'Se requiere una factura de recepción en transacción.' unless self.class.connection.transaction_open? &&
      detalle_facturas.joins(:asignacion_recepcion_compra).exists?
    @revirtiendo_factura_recepcion = true
    update!(atributos.slice(:balance, :pagada, :fecha_completada))
  ensure
    @revirtiendo_factura_recepcion = false
  end

  private

  def proteger_creacion_apertura_auxiliar
    return unless es_apertura_auxiliar? && !@creando_apertura_auxiliar
    errors.add(:base, 'Los documentos de apertura se crean únicamente al aprobar sus auxiliares.')
    throw(:abort)
  end

  def proteger_apertura_auxiliar
    return unless es_apertura_auxiliar_in_database || es_apertura_auxiliar?
    return if (@actualizando_apertura_auxiliar || @actualizacion_balance_cxp_fx) &&
      (changes_to_save.keys - %w[balance pagada fecha_completada updated_at]).empty?
    errors.add(:base, 'El documento de apertura es histórico; utilice el flujo de liquidación o reversa.')
    throw(:abort)
  end

  def generar_identificador
    update_column(:identificador, make_identificador)
  end

  def fecha_equivalente_no_modificable_despues_dgii
    return unless fecha_equivalente_changed?
    return unless fiscal_document_locked?

    errors.add(:fecha_equivalente, 'no puede modificarse después de reservar el envío a DGII.')
  end

  def bloquear_venta_en_moneda_extranjera
    return if es_apertura_auxiliar? && (@actualizando_apertura_auxiliar || @actualizacion_balance_cxp_fx)

    mensaje = Contabilidad::FeatureGateMonedaExtranjera.mensaje_bloqueo_venta(
      params: { tipo: tipo, divisa_id: divisa_id },
      factura_actual: self
    )
    errors.add(:base, mensaje) if mensaje
  end

  def proteger_snapshot_monetario_fx
    return unless total_funcional_decimal_in_database.present?

    campos = %w[
      divisa_id tasa_cambio_id tasa_aplicada tasa_fecha_aplicada divisa_codigo_snapshot
      configuracion_moneda_extranjera_id configuracion_moneda_extranjera_version fuente_tasa_fx
      divisa_funcional_id divisa_funcional_codigo_snapshot total_divisa_decimal itbis_divisa_decimal
      descuento_divisa_decimal total_funcional_decimal itbis_funcional_decimal descuento_funcional_decimal
      total_funcional_redondeo_decimal itbis_funcional_redondeo_decimal descuento_funcional_redondeo_decimal
      cargos_indirectos_politica_snapshot base_prorrateo_snapshot itbis_recuperable_compra_snapshot cargo_indirecto_total_divisa
    ]
    return unless campos.any? { |campo| will_save_change_to_attribute?(campo) }

    errors.add(:base, 'El snapshot monetario de una factura FX es inmutable; registre una nota de crédito o un evento compensatorio.')
    throw(:abort)
  end

  def proteger_snapshot_cargos_indirectos(destruyendo = false)
    if itbis_recuperable_compra_snapshot_in_database == Inventario::ItbisCompra::POR_LINEA &&
        (destruyendo || will_save_change_to_itbis_recuperable_compra_snapshot?)
      errors.add(:base, 'La política histórica de ITBIS por línea no se puede modificar ni eliminar.')
      throw(:abort)
    end
    return unless cargo_indirecto_total_divisa_in_database.present?

    campos = %w[cargos_indirectos_politica_snapshot base_prorrateo_snapshot itbis_recuperable_compra_snapshot cargo_indirecto_total_divisa]
    return unless destruyendo || campos.any? { |campo| will_save_change_to_attribute?(campo) }

    errors.add(:base, 'La distribución histórica de cargos de compra no se puede modificar ni eliminar.')
    throw(:abort)
  end

  def proteger_borrado_snapshot_monetario_fx
    return unless total_funcional_decimal_in_database.present?

    errors.add(:base, 'No se puede eliminar una factura con snapshot FX; use el flujo de nota de crédito.')
    throw(:abort)
  end

  def proteger_partida_cxp_fx
    return unless persisted? && PartidaCuentaPagarDivisa.exists?(cabecera_factura_id: id)
    return if @actualizacion_balance_cxp_fx && cambios_cache_cxp_fx_validos? && balance_coincide_subledger_cxp_fx?
    return if @reversion_compra_faltantes &&
      (changes_to_save.keys - %w[estado balance pagada fecha_completada updated_at]).empty? &&
      balance.to_d.zero? && balance_coincide_subledger_cxp_fx?

    errors.add(:base, 'La compra tiene una partida CxP FX histórica; no se puede modificar ni eliminar hasta que exista una reversa contable segura.')
    throw(:abort)
  end

  def proteger_borrado_partida_cxp_fx
    return unless persisted? && PartidaCuentaPagarDivisa.exists?(cabecera_factura_id: id)

    errors.add(:base, 'La compra tiene una partida CxP FX histórica; no se puede modificar ni eliminar hasta que exista una reversa contable segura.')
    throw(:abort)
  end

  def cambios_cache_cxp_fx_validos?
    (changes_to_save.keys - %w[balance pagada fecha_completada updated_at]).empty?
  end

  def balance_coincide_subledger_cxp_fx?(saldo_solicitado = balance)
    partidas = PartidaCuentaPagarDivisa.where(cabecera_factura_id: id).order(:id).lock.to_a
    iniciales = partidas.select { |partida| %w[factura apertura].include?(partida.evento) && partida.lado == 'credito' }
    return false unless iniciales.one? && tipo.to_s.casecmp('compra').zero? &&
      condicion.to_s.casecmp('crédito').zero? && divisa&.is_principal == false

    saldo = partidas.sum(BigDecimal('0')) do |partida|
      importe = BigDecimal(partida.importe_divisa.to_s)
      partida.lado == 'credito' ? importe : -importe
    end.round(6, BigDecimal::ROUND_HALF_UP)
    saldo >= 0 && BigDecimal(saldo_solicitado.to_s).round(6, BigDecimal::ROUND_HALF_UP) == saldo
  rescue ArgumentError, TypeError, FloatDomainError
    false
  end

  public

  def actualizar_saldo_nc_compra_local!(balance:, pagada:, fecha_completada:)
    raise ArgumentError, 'El saldo requiere una transacción de nota de crédito local.' unless self.class.connection.transaction_open?
    aplicaciones = AplicacionNotaCreditoCompraLocal.where(cabecera_factura_id: id)
    raise ArgumentError, 'Falta la aplicación contable de la nota.' unless aplicaciones.exists?
    esperado = total_funcional_decimal.to_d - aplicaciones.where.not(
      nota_credito_compra_id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id)).sum(:monto).to_d
    raise ArgumentError, 'El saldo solicitado no coincide con las notas históricas.' if esperado.negative?
    raise ArgumentError, 'El saldo solicitado no coincide con la aplicación histórica.' unless balance.to_d.round(6) == esperado
    @actualizando_saldo_nc_compra_local = true
    update!(balance: balance, pagada: pagada, fecha_completada: fecha_completada)
  ensure
    @actualizando_saldo_nc_compra_local = false
  end

  def anular_desde_reversa_compra_faltante!(fecha:)
    raise ArgumentError, 'La reversa requiere compra, transacción y asiento compensatorio.' unless
      Inventario::PoliticaFaltantes::HABILITADA && self.class.connection.transaction_open? &&
      tipo.to_s.casecmp('compra').zero? && estado && ContabilizacionAutomatica.exists?(
        evento_key: 'factura_compra_reversa', origen_type: 'CabeceraFactura', origen_id: id, estado: 'procesada')
    @reversion_compra_faltantes = true
    self.estado = false
    self.balance = 0
    self.pagada = true
    self.fecha_completada = fecha
    save!
  ensure
    @reversion_compra_faltantes = false
  end

  # The operational balance is a cache of the immutable CxP FX ledger. Writers
  # may refresh only these three cache fields, inside the ledger transaction,
  # and only to the balance that the persisted append-only entries derive.
  def actualizar_balance_desde_subledger_cxp_fx!(balance:, pagada: self.pagada, fecha_completada: self.fecha_completada)
    raise ArgumentError, 'La actualización del saldo CxP FX requiere una transacción activa.' unless self.class.connection.transaction_open?
    raise ArgumentError, 'No se puede actualizar el saldo sin partidas CxP FX persistidas.' unless
      persisted? && PartidaCuentaPagarDivisa.exists?(cabecera_factura_id: id)
    raise ArgumentError, 'El balance solicitado no coincide con el saldo firmado del subledger CxP FX.' unless
      balance_coincide_subledger_cxp_fx?(balance)
    raise ArgumentError, 'La factura pagada debe tener saldo cero y fecha de completado.' if pagada &&
      (!BigDecimal(balance.to_s).zero? || fecha_completada.blank?)
    raise ArgumentError, 'La fecha de completado solo se conserva cuando la factura está pagada.' if !pagada && fecha_completada.present?
    cambios_no_cache = changes_to_save.keys - %w[balance pagada fecha_completada updated_at]
    raise ArgumentError, 'La actualización CxP FX solo puede modificar balance, estado de pago y fecha de completado.' if cambios_no_cache.any?

    self.balance = balance
    self.pagada = pagada
    self.fecha_completada = fecha_completada
    return true if changes_to_save.empty?

    @actualizacion_balance_cxp_fx = true
    save!
  ensure
    @actualizacion_balance_cxp_fx = false
  end

  def fiscal_document_locked?
    serie == SerieFactura.electronica &&
      (dgii_send_job.present? || dgii_fiscal_status.present? ||
        ['aceptado', 'aceptado condicional', 'rechazado'].include?(is_aceptada.to_s.strip.downcase))
  end

  def proteger_reconocimiento_electronico(destruyendo = false)
    reemplazo = ReemplazoFiscalElectronico.find_by(factura_fiscal_id: id) ||
      ReemplazoFiscalElectronico.where(factura_origen_id: id, estado: 'pendiente').first
    if reemplazo
      errors.add(:base, 'La factura conserva un reemplazo fiscal pendiente o histórico.')
      throw :abort
    end
    return if Thread.current[:novac_aplicando_reconocimiento_electronico] == id
    registro = ReconocimientoVentaElectronica.find_by(cabecera_factura_id: id)
    return unless registro
    return if !destruyendo && registro.estado == 'aplicado' &&
      (changes_to_save.keys - %w[balance pagada fecha_completada tiene_nota updated_at]).empty?
    return if !destruyendo && registro.estado == 'aplicado' &&
      (changes_to_save.keys - %w[balance pagada fecha_completada tiene_nota estado updated_at]).empty? &&
      FacturaAplicada.exists?(cabecera_factura_id: id)

    errors.add(:base, 'La venta electrónica conserva un reconocimiento histórico; use el flujo autorizado.')
    throw :abort
  end

  # ===================================================================================================================================================

  def otras_validaciones(params, tipo_de_factura)

    documento = tipo_de_factura.descripcion == TiposFacturasDescripcion.cotizacion  ? 'Cotización' : tipo_de_factura.descripcion == TiposFacturasDescripcion.pre_venta ? 'Pre-Venta' : 'Factura'

    self.errors.add(:base, "Total de la #{documento} no puede estar vacio.")   if self.total_factura == nil
    self.errors.add(:base, "Total de la #{documento} no puede estar vacio.")   if self.Bruto == nil
    self.errors.add(:base, "Para realizar una factura de viajes, tiene que seleccionar un cliente.") if self.is_viaje && self.cliente_id == nil

  end

  # ===================================================================================================================================================


  def self.models_includes
    user_includes   = [:documentos_de_identidad, :roles_permisos_acciones ]
    includes = [ :tipo_factura,
        :suplidor,
        :vendedor,
        {cliente: :documentos_de_identidad},
        {user: user_includes},
        {detalle_facturas: {articulo: [:tipo_articulo, :contenido_articulos]}},
        {detalle_recibos: {recibos_ingreso: :user}},
        {pago_factura_detalles: {pago_factura: :user}},
        :metodos_de_pago,
        {movimientos_viaje: [{user: :documentos_de_identidad}, {vehiculo: :user}]},
        {facturas_aplicadas: [:nota, {detalles_facturas_notas:[:articulo]}]},
        :document_reference_as_origin,
        :document_reference_as_referenced
    ]
    return includes
  end

  def self.models_includes_for(params={})
    includes = [
      :tipo_factura,
      { cliente: :documentos_de_identidad },
      :user,
      :vendedor,
      { detalle_facturas: { articulo: [:tipo_articulo, :contenido_articulos] } },
      { detalle_recibos: { recibos_ingreso: :user } },
      { pago_factura_detalles: { pago_factura: :user } },
      :metodos_de_pago,
      { facturas_aplicadas: [:nota, { detalles_facturas_notas: :articulo }] },
      { suplidor: :documentos_de_identidad },
      :document_reference_as_origin,
      :document_reference_as_referenced
    ]
    includes << { movimientos_viaje: [{ user: :documentos_de_identidad }, { vehiculo: :user }] } if params[:movimientos_viaje] || params['movimientos_viaje']
    includes
  end

  # ===================================================================================================================================================

  def is_contado
    return self.condicion == 'Contado'
  end

  # ===================================================================================================================================================

  def self.create_factura(params, is_save = false, encolar_fallo: true, solicitud_reproceso: nil)
    res = Response.new
    if system_has_contabilidad == true && obtener_parametro(params, :tipo).to_s.casecmp('venta').zero? &&
        obtener_parametro(params, :serie).to_s == SerieFactura.electronica.to_s
      begin
        Contabilidad::ReconocimientoVentaElectronica.validar_solicitud!(params)
      rescue Contabilidad::ReconocimientoVentaElectronica::Error => error
        return set_error_response(res, error.message)
      end
    end
    dgii_result = nil
    dgii_job_id = nil
    dgii_route = nil

    DgiiServiceStatusPoller.refresh_snapshot if params[:serie] == SerieFactura.electronica && dgii_microservice_enabled?

    error_payload_asignaciones = validar_payload_asignaciones_conduces(params)
    return error_payload_asignaciones if error_payload_asignaciones

    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :cabecera_factura)
      fingerprint_payload = Inventario::Idempotency.payload_from(params, wrapper: :cabecera_factura)
        .merge('actor_id' => get_current_user[:id])
      fingerprint = Inventario::Idempotency.fingerprint(fingerprint_payload)
      if solicitud_reproceso
        Contabilidad::SolicitudesContablesPendientes.validar_reproceso!(solicitud_reproceso, params, get_current_user)
        fingerprint = solicitud_reproceso.fingerprint
      end

      CabeceraFactura.transaction(requires_new: true) do
        solicitud_contable = Contabilidad::SolicitudesContablesPendientes.validar_clave!(idempotency_key, fingerprint)
        Inventario::Ledger.lock!
        ActiveRecord::Base.connection.execute('SELECT pg_advisory_xact_lock(874310237)')
        dgii_creation_context[:tipo_de_documento] = TipoFactura.find_by_id(params[:FACTURA_DE])
        dgii_creation_context[:tipo_de_factura] = TipoFactura.find_by_id(params[:tipo_factura_id])
        dgii_creation_context[:increment_secuencia_comprobante] = false
        dgii_creation_context[:is_electronica] = params[:serie].present? && params[:serie] == SerieFactura.electronica
        dgii_creation_context[:res_valid_dgii] = nil
        dgii_creation_context[:dgii_send_job_id] = nil
        dgii_creation_context[:dgii_route] = nil
        if (request = Inventario::Idempotency.find_request!(
          entity_type: 'cabecera_factura', action: 'create', key: idempotency_key, fingerprint: fingerprint
        ))
          res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
          res.add_msg('Factura ya procesada; se devolvió la respuesta original.')
          next
        end

        configuracion_costeo_snapshot = nil
        es_compra_con_costeo = obtener_parametro(params, :tipo).to_s.downcase == TiposFacturasDescripcion.compra.downcase
        if es_compra_con_costeo
          Contabilidad::AdvisoryLock.acquire!(Inventario::ConfiguracionCosteo::LOCK_KEY)
          configuracion_costeo_snapshot = ConfiguracionInventarioCosteo.lock.find_by(
            singleton_key: Inventario::ConfiguracionCosteo::SINGLETON_KEY
          )
        end

        conversion = Contabilidad::ConversionInformativa.preparar!(params) if system_has_contabilidad == true
        dgii_creation_context[:conversion_informativa] = conversion
        res = validar_y_crear_factura(
          params,
          is_save,
          idempotency_key: idempotency_key,
          configuracion_costeo_snapshot: configuracion_costeo_snapshot
        )
        dgii_result = dgii_creation_context[:res_valid_dgii]
        dgii_job_id = dgii_creation_context[:dgii_send_job_id]
        dgii_route = dgii_creation_context[:dgii_route]
        unless res.status_valid
          raise ActiveRecord::Rollback
        end

        response_payload = res.get_data
        record_id = response_payload.respond_to?(:[]) ? (response_payload[:id] || response_payload['id']) : nil
        raise ActiveRecord::Rollback if record_id.blank?
        Contabilidad::ConversionInformativa.registrar!(conversion, CabeceraFactura.find(record_id), User.find(get_current_user[:id])) if conversion

        Inventario::Idempotency.store_request!(
          entity_type: 'cabecera_factura',
          action: 'create',
          key: idempotency_key,
          fingerprint: fingerprint,
          record_id: record_id,
          actor_id: get_current_user[:id],
          response_payload: response_payload
        )
        Contabilidad::SolicitudesContablesPendientes.resolver!(solicitud_contable, record_id)
      end
      if encolar_fallo && !res.status_valid && dgii_creation_context[:fallo_contable_reintentable]
        pendiente = Contabilidad::SolicitudesContablesPendientes.registrar_venta_local!(
          params: params, actor: get_current_user, error: dgii_creation_context[:fallo_contable_reintentable],
          fecha: dgii_creation_context[:fecha_fallo_contable], divisa_id: dgii_creation_context[:divisa_fallo_contable]
        )
        res.add_msg("Solicitud contable ##{pendiente.id} pendiente de reproceso.") if pendiente.respond_to?(:id)
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Contabilidad::ConversionInformativa::Error => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotUnique
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'cabecera_factura', action: 'create', idempotency_key: idempotency_key)
      if request && request.request_fingerprint == fingerprint
        res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
        res.add_msg('Factura ya procesada; se devolvió la respuesta original.')
      else
        res.add_msg('La clave de idempotencia ya se utilizó con datos distintos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    if dgii_job_id && res.status_valid
      DgiiSendWorker.process_direct_initial_job!(dgii_job_id) if dgii_route == :direct
      DgiiSendWorker.prepare_contingency_initial_job!(dgii_job_id) if dgii_route == :contingency_prepare
      job = DgiiSendJob.find(dgii_job_id)
      if job.document_type == 'CabeceraFactura' && (reconocimiento = ReconocimientoVentaElectronica.find_by(cabecera_factura_id: job.document_id))
        begin
          Contabilidad::ReconocimientoVentaElectronica.reconciliar!(reconocimiento.id)
        rescue StandardError => error
          Rails.logger.error({ event: 'venta_electronica_reconocimiento_pendiente', reconocimiento_id: reconocimiento.id,
            code: error.class.name }.to_json)
        end
      end
      res.set_data(job.document,
        { all: true, movimientos_viaje: true, dgii_send_job_id: true, dgii_print_mode: true })
      if job.document.dgii_print_mode == 'contingency'
        res.add_msg('Factura creada y encolada para envío en contingencia.')
      end
    end

    dgii_result&.status_valid == false ? dgii_result : res
  ensure
    dgii_creation_context.clear
  end
  

  def self.validar_y_crear_factura(params, is_save, idempotency_key: nil, configuracion_costeo_snapshot: nil)
    detalles_recepcion = Array(obtener_parametro(params, :detalle_facturas))
    if detalles_recepcion.any? { |d| obtener_parametro(d, :recepcion_compra_detalle_id).present? }
      unless RecepcionCompra.habilitada? && obtener_parametro(params, :tipo).to_s.casecmp('compra').zero?
        return set_error_response(Response.new, 'La facturación desde recepción está cerrada o no corresponde a una compra.')
      end
    end
    mensaje_bloqueo_fx = Contabilidad::FeatureGateMonedaExtranjera.mensaje_bloqueo_venta(params: params)
    return set_error_response(Response.new, mensaje_bloqueo_fx) if mensaje_bloqueo_fx

    res_importes = validar_consistencia_importes(params, validar_clasificacion_fiscal: true)
    return res_importes unless res_importes.status_valid

    if obtener_parametro(params, :tipo).to_s.downcase == TiposFacturasDescripcion.compra.downcase && requiere_costeo_compra?(params)
      begin
        Inventario::CompraValorizada.validar_configuracion!(
          requiere_itbis: requiere_itbis_compra?(params),
          configuracion: configuracion_costeo_snapshot
        )
      rescue Inventario::CompraValorizada::Error => error
        return set_error_response(Response.new, error.message)
      end
    end

    compra = compra_para_caja?(params)
    params[:fecha_equivalente] = CajaOperativa.fecha_documento(params[:fecha_equivalente]) unless compra
    res_cuadre = validar_fecha_equivalente_sin_cuadre(params, bloquear_caja: !compra)
    return res_cuadre unless res_cuadre.status_valid

    res_secuencias = CabeceraFactura.find_secuencias(params)
    return set_error_response(Response.new, res_secuencias.get_msgs.to_a) unless res_secuencias.status_valid

    data_secuencias = res_secuencias.get_data

    return set_error_response(Response.new, "El número de factura ya existe.") if factura_existente?(params, data_secuencias)

    cabecera_factura = build_cabecera_factura(params, data_secuencias)
    error_fiscal = error_politica_itbis_fiscal(cabecera_factura.tipo, cabecera_factura.fecha_equivalente, params)
    return set_error_response(Response.new, error_fiscal) if error_fiscal
    cabecera_factura.inventario_costeo_configuracion_snapshot = configuracion_costeo_snapshot
    if cabecera_factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
      begin
        detalles = Array(obtener_parametro(params, :detalle_facturas))
        reparto = Inventario::ProrrateoCargosCompra.preparar!(detalles: detalles,
          configuracion: configuracion_costeo_snapshot, contabilidad: system_has_contabilidad == true)
        cabecera_factura.assign_attributes(cargos_indirectos_politica_snapshot: reparto[:politica],
          base_prorrateo_snapshot: reparto[:base], itbis_recuperable_compra_snapshot: reparto[:itbis],
          cargo_indirecto_total_divisa: reparto[:total])
        detalles = detalles.map.with_index do |detalle, index|
          detalle.merge(es_cargo_indirecto: reparto[:cargos][index],
            cargo_indirecto_asignado_divisa: reparto[:asignaciones][index],
            itbis_tratamiento_snapshot: reparto[:tratamientos_itbis][index])
        end
        params = params.merge(detalle_facturas: detalles)
      rescue Inventario::ProrrateoCargosCompra::Error => error
        return set_error_response(Response.new, error.message)
      end
    end
    if cabecera_factura.is_adelantada?
      begin
        detalles_payload = Array(obtener_parametro(params, :detalle_facturas))
        articulo_ids = detalles_payload.map { |detalle| obtener_parametro(detalle, :articulo_id) }.compact
        cabecera_factura.evento_salida_factura_adelantada = Inventario::EventoSalidaFacturaAdelantada.capturar_para_factura!(articulo_ids: articulo_ids)
      rescue Inventario::EventoSalidaFacturaAdelantada::Error => error
        return set_error_response(Response.new, error.message)
      end
    end
    snapshot_divisa, error_divisa = snapshot_divisa_compra(params, nil, cabecera_factura.fecha_equivalente)
    return set_error_response(Response.new, error_divisa) if error_divisa
    cabecera_factura.assign_attributes(snapshot_divisa)
    pagos = nil
    if params[:condicion] == 'Crédito' || factura_sin_metodo_pago?(params[:tipo], dgii_creation_context[:tipo_de_documento]&.descripcion, dgii_creation_context[:tipo_de_factura]&.descripcion)
      cabecera_factura.forma_pago = nil
      pagos = []
    else
      begin
        pagos = MetodoDePago.normalizar(params[:metodos_de_pago], cabecera_factura.total_factura, cabecera_factura.forma_pago)
      rescue ArgumentError => error
        return set_error_response(Response.new, error.message)
      end
      compra_local_contado = cabecera_factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
        cabecera_factura.condicion.to_s.casecmp('Contado').zero? &&
        cabecera_factura.divisa&.estado && cabecera_factura.divisa.is_principal
      if system_has_contabilidad == true && cabecera_factura.tipo.to_s.casecmp('venta').zero? &&
          cabecera_factura.serie == SerieFactura.electronica && cabecera_factura.condicion == 'Contado' &&
          !(MetodoDePago.contado_en_efectivo_completo?(pagos, cabecera_factura.total_factura) ||
            (Contabilidad::ReconocimientoVentaElectronica.contado_mixto_habilitado? &&
              Contabilidad::ReconocimientoVentaElectronica.contado_mixto_local?(pagos, total: cabecera_factura.total_factura)) ||
            (Contabilidad::ReconocimientoVentaElectronica.contado_tarjeta_habilitado? &&
              Contabilidad::ReconocimientoVentaElectronica.contado_tarjeta_local?(pagos, total: cabecera_factura.total_factura)) ||
            (Contabilidad::ReconocimientoVentaElectronica.contado_efectivo_tarjeta_habilitado? &&
              Contabilidad::ReconocimientoVentaElectronica.contado_efectivo_tarjeta_local?(pagos, total: cabecera_factura.total_factura)))
        return set_error_response(Response.new, 'El contado requiere medios habilitados que sumen el total.')
      end
      if system_has_contabilidad == true && compra_local_contado &&
          !MetodoDePago.total_coincide?(pagos, cabecera_factura.total_factura)
        return set_error_response(
          Response.new,
          'Los pagos de una compra local de contado deben sumar exactamente el total de la factura.'
        )
      end
      cabecera_factura.forma_pago = MetodoDePago.resumen(pagos)
    end

    cabecera_factura.inventory_idempotency_key = idempotency_key
    cabecera_factura.diferir_efectos_venta_electronica = system_has_contabilidad == true &&
      cabecera_factura.tipo.to_s.casecmp('venta').zero? && cabecera_factura.serie == SerieFactura.electronica
    # Persist the document first to give every physical event a stable source ID.
    unless cabecera_factura.save!
      return set_error_response(Response.new, cabecera_factura.errors.to_a)
    end

    res = crear_dependencias_factura(cabecera_factura, params)
    return set_error_response(res, cabecera_factura.errors.to_a) unless res.status_valid && cabecera_factura.errors.empty?

    return set_error_response(res, cabecera_factura.errors.to_a) unless cabecera_factura.save!
    cabecera_factura.update_column(:identificador, cabecera_factura.make_identificador)
    MetodoDePago.reemplazar!(cabecera_factura, pagos) if pagos

    begin
      Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.capturar!(factura: cabecera_factura)
      Contabilidad::MonedaExtranjera::ImportesFacturaCompra.new.capturar!(factura: cabecera_factura)
    rescue Contabilidad::MonedaExtranjera::ImportesFacturaVenta::Error,
      Contabilidad::MonedaExtranjera::ImportesFacturaCompra::Error => error
      return set_error_response(Response.new, error.message)
    end

    unless cabecera_factura.diferir_efectos_venta_electronica
      res_balance = validar_balance_credito(params, total_funcional: cabecera_factura.total_funcional_decimal)
      return set_error_response(Response.new, res_balance.get_msgs.to_a) unless res_balance.status_valid
    end

    # La reserva del e-NCF y el avance del paquete deben quedar en la misma transacción.
    dgii_creation_context[:increment_secuencia_comprobante] = true if cabecera_factura.diferir_efectos_venta_electronica
    res_valid = finalizar_cabecera_factura(cabecera_factura, data_secuencias)

    return set_error_response(res, res_valid.get_msgs.to_a) unless res_valid.status_valid

    begin
      anterior_conduces = Thread.current[:novac_conduces_electronicos]
      Thread.current[:novac_conduces_electronicos] = cabecera_factura.diferir_efectos_venta_electronica &&
        (ENV.fetch('NOVAC_VENTA_CONDUCES_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true' ||
          Contabilidad::ReconocimientoVentaElectronica.conduces_diferidos_habilitados?)
      begin
        persistir_asignaciones_conduces_factura!(cabecera_factura, params)
      ensure
        Thread.current[:novac_conduces_electronicos] = anterior_conduces
      end
      Inventario::RecepcionesCompra.new.vincular_factura!(cabecera_factura, Array(obtener_parametro(params, :detalle_facturas)))
    rescue AsignacionConduceFactura::Error, Inventario::RecepcionesCompra::Error => error
      return set_error_response(Response.new, error.message)
    end

    if cabecera_factura.diferir_efectos_venta_electronica
      mensajes_contabilidad = ['La venta queda pendiente de aceptación fiscal y aplicación contable.']
    else
    mensajes_contabilidad = begin
      mensajes = contabilizar_venta_si_aplica!(cabecera_factura) + contabilizar_compra_si_aplica!(cabecera_factura) +
        contabilizar_costo_venta_si_aplica!(cabecera_factura) +
        Contabilidad::AsientosAutomaticos::ReclasificacionConduceFacturado.procesar_asignaciones_factura!(
          factura: cabecera_factura, actor: cabecera_factura.user
        )
      Inventario::RegularizadorFaltantesPorCompra.new.procesar_compra!(factura: cabecera_factura, actor: cabecera_factura.user)
      if Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(cabecera_factura) &&
          cabecera_factura.condicion.to_s.casecmp('crédito').zero?
        Contabilidad::MonedaExtranjera::PartidaCuentaCobrar.new.registrar_factura!(factura: cabecera_factura)
      end
      if system_has_contabilidad == true && cabecera_factura.tipo.to_s.casecmp('compra').zero? &&
          cabecera_factura.condicion.to_s.casecmp('crédito').zero? && cabecera_factura.tasa_cambio_id.present? &&
          cabecera_factura.divisa&.is_principal == false
        Contabilidad::MonedaExtranjera::PartidaCuentaPagar.new.registrar_factura!(factura: cabecera_factura)
      end
      mensajes
    rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Inventario::RecepcionesCompra::Error,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      Contabilidad::AsientosAutomaticos::PeriodoCerradoError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      Contabilidad::MonedaExtranjera::PartidaCuentaCobrar::Error,
      Contabilidad::MonedaExtranjera::PartidaCuentaPagar::Error,
      Inventario::SalidaValorizada::Error,
      Inventario::UltimoCosto::Error,
      Inventario::FuenteAsientoInventarioCompra::Error,
      Inventario::RegularizadorFaltantesPorCompra::Error,
      ActiveRecord::RecordInvalid,
      ArgumentError => error
      dgii_creation_context[:fallo_contable_reintentable] = error.message
      dgii_creation_context[:fecha_fallo_contable] = cabecera_factura.fecha_equivalente
      dgii_creation_context[:divisa_fallo_contable] = cabecera_factura.divisa_id
      return set_error_response(Response.new, "No se pudo crear el asiento automático de la factura; la operación fue revertida. #{error.message}")
    end
    end

    # La venta electrónica diferida conserva el documento y aplica sus efectos al confirmar DGII.
    res_dgii = procesar_dgii(cabecera_factura, data_secuencias)
    return set_error_response(res, res_dgii.get_msgs.to_a) unless res_dgii.status_valid

    if cabecera_factura.diferir_efectos_venta_electronica
      begin
        job = cabecera_factura.reload.dgii_send_job
        raise Contabilidad::ReconocimientoVentaElectronica::Error, 'No se reservó el envío fiscal de la venta.' unless job
        Contabilidad::ReconocimientoVentaElectronica.registrar_pendiente!(factura: cabecera_factura, actor: cabecera_factura.user, job: job)
        cabecera_factura.update_columns(estado: false)
      rescue Contabilidad::ReconocimientoVentaElectronica::Error, PeriodoFiscal::PeriodoCerradoError,
        Contabilidad::AsientosAutomaticos::ReglaIncompletaError, Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
        Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError => error
        return set_error_response(Response.new, error.message)
      end
    end

    respuesta = success_create_response(cabecera_factura)
    respuesta.add_msgs(mensajes_contabilidad)
    respuesta
  end

  private_class_method def self.factura_existente?(params, data_secuencias)
    CabeceraFactura.exists?(
      numero_factura: data_secuencias[:numero_factura],
      tipo: params[:tipo],
      tipo_factura_id: params[:tipo_factura_id],
      condicion: params[:condicion],
      serie: params[:serie]
    )
  end

  private_class_method def self.validar_consistencia_importes(params, validar_clasificacion_fiscal: false)
    errores = []
    detalles = obtener_parametro(params, :detalle_facturas)
    unless detalles.is_a?(Array) && detalles.any?
      return set_error_response(Response.new, 'La factura debe incluir al menos un detalle para validar sus importes.')
    end

    detalle_total = BigDecimal('0')
    detalle_itbis = BigDecimal('0')
    detalle_descuento = BigDecimal('0')
    detalle_invalido = false

    # Coincide con el filtrado del frontend al reconstruir/preparar los detalles.
    detalles.each_with_index do |detalle, index|
      next if booleano?(obtener_parametro(detalle, :is_devuelto)) && !booleano?(obtener_parametro(detalle, :is_defectuoso))

      total = importe_decimal(obtener_parametro(detalle, :total), "detalle #{index + 1}: total", errores)
      itbis = importe_decimal(obtener_parametro(detalle, :itbis), "detalle #{index + 1}: itbis", errores)
      if validar_clasificacion_fiscal && system_has_contabilidad == true && itbis&.positive?
        flag = if detalle.respond_to?(:key?) && (detalle.key?(:calcular_itbis_snapshot) || detalle.key?('calcular_itbis_snapshot'))
          obtener_parametro(detalle, :calcular_itbis_snapshot)
        else
          obtener_parametro(detalle, :calcular_itbis)
        end
        if !flag.nil? && ActiveModel::Type::Boolean.new.cast(flag) == false
          errores << "El detalle #{index + 1} indica que no calcula ITBIS, pero contiene un importe de ITBIS."
        end
      end
      # El formulario envía descuento_valor como null cuando no hay descuento.
      descuento = importe_decimal(obtener_parametro(detalle, :descuento_valor), "detalle #{index + 1}: descuento_valor", errores, nil_como_cero: true)
      detalle_invalido ||= total.nil? || itbis.nil? || descuento.nil?
      next if total.nil? || itbis.nil? || descuento.nil?

      detalle_total += total
      detalle_itbis += itbis
      detalle_descuento += descuento
    end

    cabecera = {}
    { total_factura: 'total_factura', itbis: 'itbis', descuento: 'descuento', Bruto: 'Bruto' }.each do |campo, label|
      cabecera[campo] = importe_decimal(obtener_parametro(params, campo), label, errores)
    end

    unless detalle_invalido || cabecera.values.any?(&:nil?)
      validar_diferencia_importe(errores, 'La suma de los totales de líneas no coincide con total_factura.', detalle_total, cabecera[:total_factura])
      validar_diferencia_importe(errores, 'La suma del ITBIS de líneas no coincide con el ITBIS de cabecera.', detalle_itbis, cabecera[:itbis])
      validar_diferencia_importe(errores, 'La suma de descuentos de líneas no coincide con el descuento de cabecera.', detalle_descuento, cabecera[:descuento])
      bruto_esperado = cabecera[:total_factura] + cabecera[:descuento] - cabecera[:itbis]
      validar_diferencia_importe(errores, 'Bruto debe ser igual a total_factura + descuento - itbis.', bruto_esperado, cabecera[:Bruto])
    end

    errores.empty? ? Response.new : set_error_response(Response.new, errores)
  end

  private_class_method def self.error_politica_itbis_fiscal(tipo, fecha, params)
    return unless system_has_contabilidad == true && %w[compra venta].include?(tipo.to_s.downcase)
    return unless importe_decimal(obtener_parametro(params, :itbis), 'ITBIS', []).to_d.positive?

    return 'La factura requiere una fecha válida para consultar el régimen fiscal.' unless fecha.respond_to?(:to_date)
    config = ConfiguracionFiscal.vigente(fecha.to_date)
    return 'Configure el régimen fiscal vigente antes de registrar ITBIS.' unless config
    return 'La configuración fiscal de la empresa indica que no usa ITBIS.' unless config.usa_itbis?
    nil
  end

  private_class_method def self.obtener_parametro(hash, key)
    return nil unless hash.respond_to?(:key?)
    return hash[key] if hash.key?(key)
    return hash[key.to_s] if hash.key?(key.to_s)

    nil
  end

  private_class_method def self.bloquear_asignaciones_conduces_sin_integracion(params)
    wrapper = obtener_parametro(params, :cabecera_factura)
    origenes = [params, wrapper].compact.select { |origen| origen.respond_to?(:key?) }
    detalles = origenes.flat_map do |origen|
      lineas = obtener_parametro(origen, :detalle_facturas)
      lineas.is_a?(Array) ? lineas : (lineas.respond_to?(:key?) ? [lineas] : [])
    end
    root_asignacion = origenes.any? do |origen|
      origen.respond_to?(:key?) && (origen.key?(:asignaciones_conduces) || origen.key?('asignaciones_conduces'))
    end

    asignaciones_presentes = root_asignacion || detalles.any? do |detalle|
      next false unless detalle.respond_to?(:key?)
      next false unless detalle.key?(:asignaciones_conduces) || detalle.key?('asignaciones_conduces')

      asignaciones = obtener_parametro(detalle, :asignaciones_conduces)
      !asignaciones.is_a?(Array) || asignaciones.any?
    end
    return nil unless asignaciones_presentes

    set_error_response(
      Response.new,
      'La facturación con asignación de despachos independientes sigue bloqueada hasta completar la devolución y reversa por despacho. No se guardó la factura ni se aplicaron movimientos.'
    )
  end

  private_class_method def self.validar_payload_asignaciones_conduces(params)
    origenes = [params, obtener_parametro(params, :cabecera_factura)].compact.select { |origen| origen.respond_to?(:key?) }
    if origenes.any? { |origen| origen.key?(:asignaciones_conduces) || origen.key?('asignaciones_conduces') }
      return set_error_response(Response.new, 'Las asignaciones de conduces deben enviarse dentro de cada detalle de factura.')
    end

    detalles = origenes.flat_map do |origen|
      lineas = obtener_parametro(origen, :detalle_facturas)
      lineas.is_a?(Array) ? lineas : []
    end
    detalles.each do |detalle|
      next unless detalle.respond_to?(:key?) && (detalle.key?(:asignaciones_conduces) || detalle.key?('asignaciones_conduces'))

      asignaciones = obtener_parametro(detalle, :asignaciones_conduces)
      unless asignaciones.is_a?(Array)
        return set_error_response(Response.new, 'asignaciones_conduces debe ser una lista de IDs y cantidades base.')
      end
    end
    nil
  end

  private_class_method def self.persistir_asignaciones_conduces_factura!(factura, params)
    detalles_payload = obtener_parametro(params, :detalle_facturas)
    detalles_payload ||= obtener_parametro(obtener_parametro(params, :cabecera_factura), :detalle_facturas)
    return if detalles_payload.blank?

    detalles_guardados = factura.detalle_facturas.order(:id).to_a
    raise AsignacionConduceFactura::Error, 'No se pudieron emparejar las líneas recibidas con las líneas persistidas.' unless detalles_guardados.length == detalles_payload.length

    detalles_payload.each_with_index do |payload, index|
      asignaciones = obtener_parametro(payload, :asignaciones_conduces)
      next if asignaciones.blank?

      AsignacionConduceFactura.persistir_lote!(
        detalle_factura: detalles_guardados[index],
        asignaciones: asignaciones
      )
    end
  end

  private_class_method def self.booleano?(valor)
    ActiveModel::Type::Boolean.new.cast(valor)
  end

  private_class_method def self.importe_decimal(valor, etiqueta, errores, nil_como_cero: false)
    return BigDecimal('0') if valor.nil? && nil_como_cero
    if valor.nil?
      errores << "Falta el importe #{etiqueta}."
      return nil
    end

    decimal = BigDecimal(valor.to_s)
    unless decimal.finite?
      errores << "El importe #{etiqueta} debe ser un número finito."
      return nil
    end
    decimal
  rescue ArgumentError, TypeError, FloatDomainError
    errores << "El importe #{etiqueta} no es numérico."
    nil
  end

  private_class_method def self.validar_diferencia_importe(errores, mensaje, esperado, recibido)
    return if (esperado - recibido).abs <= TOLERANCIA_IMPORTES_FACTURA

    errores << mensaje
  end

  private_class_method def self.validar_balance_credito(params, total_funcional: nil)
    return Response.new unless requiere_validacion_credito?(params)

    total = total_funcional.presence || params[:total_factura]
    Cliente.calculate_balance_cliente(params[:cliente_id], total, '+')
  end

  private_class_method def self.requiere_costeo_compra?(params)
    detalles = obtener_parametro(params, :detalle_facturas)
    articulo_ids = Array(detalles).map { |detalle| obtener_parametro(detalle, :articulo_id).presence }.compact.uniq
    return false if articulo_ids.empty?

    Articulo.includes(:tipo_articulo).where(id: articulo_ids).any? do |articulo|
      Inventario::MovimientoFisico.inventariable?(articulo)
    end
  end

  private_class_method def self.requiere_itbis_compra?(params)
    detalles = Array(obtener_parametro(params, :detalle_facturas))
    articulo_ids = detalles.map { |detalle| obtener_parametro(detalle, :articulo_id).presence }.compact.uniq
    return false if articulo_ids.empty?

    articulos_inventariables = Articulo.includes(:tipo_articulo).where(id: articulo_ids).to_a.select do |articulo|
      Inventario::MovimientoFisico.inventariable?(articulo)
    end
    ids_inventariables = articulos_inventariables.map(&:id)
    detalles.any? do |detalle|
      next false unless ids_inventariables.include?(obtener_parametro(detalle, :articulo_id).to_i)

      begin
        BigDecimal(obtener_parametro(detalle, :itbis).to_s).positive?
      rescue ArgumentError, TypeError
        false
      end
    end
  end

  private_class_method def self.validar_fecha_equivalente_sin_cuadre(params, bloquear_caja: true)
    res = Response.new
    raw_datetime = params[:fecha_equivalente]
    return res unless raw_datetime.present?

    document_datetime = Time.zone.parse(raw_datetime.to_s)
    return set_error_response(res, 'La fecha equivalente enviada no es valida.') unless document_datetime

    return res unless bloquear_caja
    return res if CajaOperativa.find_by(fecha_operativa: document_datetime.to_date)&.estado == 'abierta'
    return res unless CuadreCaja.blocking_for_documents_on(document_datetime.to_date).exists?

    set_error_response(res, 'No se puede crear la factura en esta fecha/hora porque ya existe un cuadre realizado para esa fecha.')
  rescue ArgumentError
    set_error_response(res, 'La fecha equivalente enviada no es valida.')
  end

  private_class_method def self.snapshot_divisa_compra(params, factura = nil, fecha_efectiva = nil)
    tipo = obtener_parametro(params, :tipo).presence || factura&.tipo
    unless tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
      tipo_venta = tipo.to_s.downcase == 'venta'
      tiene_divisa = params.respond_to?(:key?) && (params.key?(:divisa_id) || params.key?('divisa_id'))
      cambia_compra_a_venta_sin_divisa = factura && factura.tipo.to_s.downcase != 'venta' && !tiene_divisa
      return snapshot_divisa_venta(params, factura, fecha_efectiva) if tipo_venta && !cambia_compra_a_venta_sin_divisa

      return [{}, nil] unless factura&.divisa_id.present?
      return [{ divisa_id: nil, tasa_cambio_id: nil, tasa_aplicada: nil, tasa_fecha_aplicada: nil, divisa_codigo_snapshot: nil }, nil]
    end

    tiene_divisa = params.respond_to?(:key?) && (params.key?(:divisa_id) || params.key?('divisa_id'))
    fecha = fecha_efectiva || (factura ? factura.fecha_equivalente : obtener_parametro(params, :fecha_equivalente).presence) || Time.current
    fecha = fecha.respond_to?(:to_date) ? fecha.to_date : Date.parse(fecha.to_s)

    if factura
      return [snapshot_actual_divisa(factura), nil] unless tiene_divisa

      divisa_id = obtener_parametro(params, :divisa_id)
      return [{}, nil] if divisa_id.blank? && factura.divisa_id.nil?
    else
      divisa_id = obtener_parametro(params, :divisa_id) if tiene_divisa
      divisa_id = Suplidor.find_by(id: obtener_parametro(params, :suplidor_id))&.divisa_id if divisa_id.blank?
      divisa_id ||= Divisa.find_by(is_principal: true, estado: true)&.id
    end

    if factura && factura.divisa_id.to_s == divisa_id.to_s && factura.tasa_fecha_aplicada == fecha && factura.tasa_aplicada.present?
      return [snapshot_actual_divisa(factura), nil]
    end

    divisa = Divisa.find_by(id: divisa_id)
    return [nil, 'La divisa seleccionada no existe o está inactiva.'] unless divisa&.estado

    if divisa.is_principal
      tasa = BigDecimal('1')
      tasa_cambio_id = nil
    else
      tasas = TasaCambio.where(divisa_id: divisa.id, fecha_equivalente: fecha).limit(2).to_a
      return [nil, 'No existe una tasa de cambio para la divisa y fecha de la factura.'] if tasas.empty?
      return [nil, 'Existe más de una tasa de cambio para la divisa y fecha de la factura.'] if tasas.length > 1

      tasa_cambio = tasas.first
      return [nil, 'La tasa de cambio de la factura debe ser mayor que cero.'] unless tasa_cambio.valor.to_d.positive?

      tasa = BigDecimal(tasa_cambio.valor.to_s)
      tasa_cambio_id = tasa_cambio.id
    end

    atributos = {
        divisa_id: divisa.id,
        tasa_cambio_id: tasa_cambio_id,
        tasa_aplicada: tasa,
        tasa_fecha_aplicada: fecha,
        divisa_codigo_snapshot: divisa.code.presence || divisa.simbolo.presence || divisa.nombre
    }
    if divisa.is_principal
      atributos.merge!(divisa_funcional_id: divisa.id, divisa_funcional_codigo_snapshot: atributos[:divisa_codigo_snapshot],
        fuente_tasa_fx: 'moneda_funcional')
    end
    [atributos, nil]
  rescue ArgumentError, TypeError
    [nil, 'La fecha de la factura no es válida para resolver la tasa de cambio.']
  end

  private_class_method def self.snapshot_divisa_venta(params, factura = nil, fecha_efectiva = nil)
    tiene_divisa = params.respond_to?(:key?) && (params.key?(:divisa_id) || params.key?('divisa_id'))
    return [snapshot_actual_divisa(factura), nil] if factura && !tiene_divisa

    divisa_id = obtener_parametro(params, :divisa_id) if tiene_divisa
    if divisa_id.blank? && factura.nil? && system_has_contabilidad == true
      principales = Divisa.where(estado: true, is_principal: true).limit(2).to_a
      return [nil, 'Debe existir exactamente una divisa funcional activa para registrar la venta.'] unless principales.one?

      divisa_id = principales.first.id
    end
    return [{}, nil] if divisa_id.blank?

    divisa = Divisa.find_by(id: divisa_id, estado: true)
    return [nil, 'La divisa seleccionada no existe o está inactiva.'] unless divisa
    return [{ divisa_id: divisa.id }, nil] if divisa.is_principal

    fecha = fecha_efectiva || factura&.fecha_equivalente || obtener_parametro(params, :fecha_equivalente) || Time.current
    snapshot = Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.resolver!(
      divisa: divisa,
      fecha: fecha,
      tasa_manual: obtener_parametro(params, :tasa_manual) || obtener_parametro(params, :tasa_aplicada)
    )
    return [snapshot, nil]
  rescue Contabilidad::MonedaExtranjera::TasaFacturaVenta::Error => error
    [nil, error.message]
  end

  private_class_method def self.snapshot_actual_divisa(factura)
    {
      divisa_id: factura.divisa_id,
      tasa_cambio_id: factura.tasa_cambio_id,
      tasa_aplicada: factura.tasa_aplicada,
      tasa_fecha_aplicada: factura.tasa_fecha_aplicada,
      divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
      divisa_funcional_id: factura.try(:divisa_funcional_id),
      divisa_funcional_codigo_snapshot: factura.try(:divisa_funcional_codigo_snapshot),
      fuente_tasa_fx: factura.try(:fuente_tasa_fx),
      configuracion_moneda_extranjera_id: factura.try(:configuracion_moneda_extranjera_id),
      configuracion_moneda_extranjera_version: factura.try(:configuracion_moneda_extranjera_version)
    }
  end

  private_class_method def self.compra_para_caja?(params)
    compra = TiposFacturasDescripcion.compra.to_s.downcase
    [params[:tipo], dgii_creation_context[:tipo_de_documento]&.descripcion].compact.any? { |tipo| tipo.to_s.downcase == compra }
  end

  private_class_method def self.factura_sin_metodo_pago?(*tipos)
    tipos_sin_pago = [TiposFacturasDescripcion.cotizacion, TiposFacturasDescripcion.pre_venta]
      .map { |tipo| tipo.to_s.downcase }

    tipos.compact.any? do |tipo|
      tipos_sin_pago.include?(tipo.to_s.downcase)
    end
  end

  private_class_method def self.preparar_pagos_actualizacion(factura, params, snapshot_divisa)
    es_compra = factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
    compra_a_credito = es_compra && factura.condicion.to_s.downcase == 'crédito'
    sin_pagos = compra_a_credito || factura_sin_metodo_pago?(params[:tipo], factura.tipo, factura.tipo_factura&.descripcion)
    return [[], nil, false, nil] if sin_pagos

    preserva_pagos = es_compra && !params.key?(:metodos_de_pago) && params[:forma_pago].blank?
    if preserva_pagos
      pagos_actuales = factura.metodos_de_pago.reload.to_a
      if pagos_actuales.empty?
        return [nil, nil, false, 'La compra no tiene formas de pago persistidas. Incluya metodos_de_pago para actualizarla.']
      end
      pagos = MetodoDePago.normalizar(
        pagos_actuales.map { |pago| { forma_pago: pago.forma_pago, monto: pago.monto } },
        params['total_factura'],
        factura.forma_pago
      )
      forma_pago = factura.forma_pago
    else
      pagos = MetodoDePago.normalizar(params[:metodos_de_pago], params['total_factura'], params['forma_pago'])
      forma_pago = MetodoDePago.resumen(pagos)
    end

    divisa = es_compra ? Divisa.find_by(id: snapshot_divisa[:divisa_id]) : nil
    compra_local_contado = es_compra && factura.condicion.to_s.casecmp('Contado').zero? &&
      divisa&.estado && divisa.is_principal
    if system_has_contabilidad == true && compra_local_contado &&
        !MetodoDePago.total_coincide?(pagos, params['total_factura'])
      return [nil, nil, false, 'Los pagos de una compra local de contado deben sumar exactamente el total de la factura.']
    end

    [preserva_pagos ? nil : pagos, forma_pago, preserva_pagos, nil]
  rescue ArgumentError => error
    [nil, nil, false, error.message]
  end

  private_class_method def self.requiere_validacion_credito?(params)
    return false unless params[:condicion] == 'Crédito'

    tipo_downcase = params[:tipo].downcase
    tipo_downcase != TiposFacturasDescripcion.compra.downcase &&
      tipo_downcase != TiposFacturasDescripcion.cotizacion.downcase
  end

  private_class_method def self.can_pagar_por_fecha_catalogo?(tipo)
    return false unless tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase

    fecha_primer_grupo_catalogo = GrupoCuenta.minimum(:created_at)
    fecha_primer_grupo_catalogo.present? && Time.current >= fecha_primer_grupo_catalogo
  end

  private_class_method def self.build_cabecera_factura(params, data_secuencias)
    cabecera_factura                          = CabeceraFactura.new

    # Despues de un cuadre cerrado, facturas/notas/recibos comparten
    # CalendarEvent.next_working_day_after para saltar domingos y dias no laborables.
    cabecera_factura.fecha_equivalente        = params[:fecha_equivalente].present? ? FechaOperativa.en_zona(params[:fecha_equivalente]) : Time.current
    cabecera_factura.fecha_completada         = params[:condicion] == 'Contado' ? cabecera_factura.fecha_equivalente : nil
    cabecera_factura.user_id                  = get_current_user[:id]
    cabecera_factura.numero_comprobante       = data_secuencias[:numero_comprobante]
    cabecera_factura.numero_factura           = data_secuencias[:numero_factura]
    cabecera_factura.estado                   = true

    cabecera_factura.tipo_factura_id          = params[:tipo_factura_id]
    cabecera_factura.suplidor_id              = params[:suplidor_id]
    cabecera_factura.cliente_id               = params[:cliente_id]
    cabecera_factura.fecha_viaje              = params[:fecha_viaje]
    cabecera_factura.fecha_vencimiento        = params[:fecha_vencimiento]
    cabecera_factura.fecha_valida             = params[:fecha_valida]
    cabecera_factura.condicion                = params[:condicion]
    cabecera_factura.forma_pago               = params[:forma_pago]
    cabecera_factura.total_factura            = params[:total_factura]
    cabecera_factura.itbis                    = params[:itbis]
    cabecera_factura.descuento                = params[:descuento]
    cabecera_factura.Bruto                    = params[:Bruto]
    cabecera_factura.tipo                     = params[:tipo]
    cabecera_factura.NoCliente_nombre         = params[:NoCliente_nombre]
    cabecera_factura.NoCliente_direccion      = params[:NoCliente_direccion]
    cabecera_factura.NoCliente_rnc            = params[:NoCliente_rnc]
    cabecera_factura.costoYgasto              = params[:costoYgasto]
    cabecera_factura.pagada                   = params[:pagada]
    cabecera_factura.vendedor_id              = params[:vendedor_id]
    cabecera_factura.balance                  = params[:balance]
    cabecera_factura.devuelta                 = params[:devuelta]
    cabecera_factura.is_adelantada            = params[:is_adelantada]
    cabecera_factura.is_nota                  = params[:is_nota]
    cabecera_factura.is_viaje                 = params[:is_viaje]
    cabecera_factura.tiene_nota               = params[:tiene_nota]
    cabecera_factura.pre_factura              = params[:pre_factura] unless dgii_creation_context[:conversion_informativa]
    cabecera_factura.cotizacion               = params[:cotizacion] unless dgii_creation_context[:conversion_informativa]
    cabecera_factura.serie                    = params[:serie]
    cabecera_factura.is_external              = params[:is_external] if params.key?(:is_external)
    cabecera_factura.can_pagar                = can_pagar_por_fecha_catalogo?(params[:tipo])

    cabecera_factura.otras_validaciones(params, dgii_creation_context[:tipo_de_factura])
    cabecera_factura
  end

  private_class_method def self.crear_dependencias_factura(cabecera_factura, params)
    dependencias = [
      { modelo: DetalleFactura,  key_object: "detalle_facturas",  padre: cabecera_factura },
      { modelo: MovimientoViaje, key_object: "movimientos_viaje", padre: cabecera_factura }
    ]

    crear_actualizar_dependencias(dependencias, params, true) do |key_object, dependencia_data|
      case key_object
      when 'detalle_facturas'  then cabecera_factura.detalle_facturas  = dependencia_data
      when 'movimientos_viaje' then cabecera_factura.movimientos_viaje = dependencia_data
      end
    end
  end

  private_class_method def self.procesar_dgii(cabecera_factura, data_secuencias = nil)
    unless enviar_a_dgii?(cabecera_factura)
      dgii_creation_context[:increment_secuencia_comprobante] = true
      return Response.new
    end

    if enviar_a_dgii?(cabecera_factura)
      payload = DGII_MANAGER.snapshot(cabecera_factura)
      route, job = DgiiWorkerControl.reserve_creation_job!(cabecera_factura, payload)
      dgii_creation_context[:increment_secuencia_comprobante] = true
      dgii_creation_context[:dgii_send_job_id] = job.id
      dgii_creation_context[:dgii_route] = route
      return Response.new(nil, nil, { dgii_send_job_id: job.id, dgii_send_status: route == :direct ? 'sending' : 'queued' })
    end

    Response.new
  end

  private_class_method def self.reasignar_secuencia_dgii(cabecera_factura, data_secuencias)
    paquete = data_secuencias[:actual_paquete_comprobante]
    return false unless paquete && paquete[:id]
    return false unless SecuenciaComprobante.puede_avanzar_secuencia?(paquete)

    res = SecuenciaComprobante.aumentar_secuencia_comprobante(paquete[:id])
    return false unless res.status_valid

    # La reasignación puede cerrar el paquete actual y activar el siguiente.
    # Volver a consultar el paquete activo evita reutilizar el anterior y
    # conserva el marcador `is_paquete` usado al finalizar el documento.
    res_paquete = SecuenciaComprobante.get_paquete_rnc_by_estado(paquete[:tipo_factura_id], true)
    return false unless res_paquete.status_valid

    paquete = res_paquete.get_data
    data_secuencias[:actual_paquete_comprobante] = paquete
    comprobante = cabecera_factura.numero_comprobante.to_s
    cabecera_factura.numero_comprobante = comprobante.sub(/\d{10}\z/, format('%010d', paquete.secuencia))
    return false unless cabecera_factura.save!

    data_secuencias[:numero_comprobante] = cabecera_factura.numero_comprobante
    true
  end

  private_class_method def self.enviar_a_dgii?(cabecera_factura)
    return false unless dgii_microservice_enabled?

    es_compra = dgii_creation_context[:tipo_de_documento].descripcion == TiposFacturasDescripcion.compra

    dgii_creation_context[:is_electronica] && !es_compra && cabecera_factura.is_external == false
  end

  private_class_method def self.dgii_microservice_enabled?
    ActiveModel::Type::Boolean.new.cast(ENV.fetch('USE_DGII_MICROSERVICE', 'true'))
  end

  private_class_method def self.finalizar_cabecera_factura(cabecera_factura, data_secuencias)
    res_secuencias = CabeceraFactura.update_secuencias(data_secuencias)
    return res_secuencias unless res_secuencias&.status_valid || res_secuencias.nil?

    cabecera_factura.procesos_cabecera
  end

  private_class_method def self.success_create_response(cabecera_factura)
    res = Response.new
    res.set_data(cabecera_factura, { all: true, movimientos_viaje: true })
    res.add_msg("#{nombre_documento} creada correctamente.")
    res
  end

  private_class_method def self.contabilizar_compra_si_aplica!(factura)
    return [] unless system_has_contabilidad == true
    return [] unless factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase

    if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
      Inventario::RecepcionesCompra.new.contabilizar_factura!(factura)
      return ["Factura de compra ##{factura.id} contabilizada desde la recepción."]
    end

    mensajes = []
    credito = factura.condicion.to_s.downcase == 'crédito'
    contado_efectivo = compra_contado_efectivo?(factura)
    divisa_principal = factura.divisa
    unless divisa_principal&.estado
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La compra requiere una divisa activa para contabilizarse.']
    end

    evento_key = if divisa_principal.is_principal
      unless credito || factura.condicion.to_s.casecmp('Contado').zero?
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La compra debe ser a crédito o de contado.']
      end
      unless factura.tasa_aplicada.to_d == BigDecimal('1')
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La factura está en la moneda principal, pero su tasa histórica no es 1; no se puede contabilizar con seguridad.']
      end
      credito ? 'factura_compra' : (contado_efectivo ? 'factura_compra_contado_efectivo' : 'factura_compra_contado')
    elsif credito
      'factura_compra_credito_extranjera'
    else
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La compra extranjera de contado requiere evidencia de moneda y tasa por medio de pago.']
    end

    fecha = factura.fecha_equivalente&.to_date
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La factura de compra no tiene una fecha efectiva válida para contabilizar.'] unless fecha

    plantillas = PlantillaAsientoAutomatico.vigente(evento_key, fecha).limit(2).to_a
    if plantillas.empty?
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ["No hay una regla #{evento_key} publicada y vigente para la compra."]
    end
    if plantillas.length > 1
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ["Hay más de una versión publicada de #{evento_key} vigente para la fecha de la factura."]
    end

    tercero = factura.suplidor
    detalles = factura.detalle_facturas.includes(:articulo).to_a
    fuente_inventario_configurada = Inventario::FuenteAsientoInventarioCompra.rol_configurado?(plantillas.first)
    importes_por_detalle = fuente_inventario_configurada ?
      Inventario::FuenteAsientoInventarioCompra.importes_por_detalle!(factura: factura, detalles: detalles) : {}
    previsualizacion = Contabilidad::AsientosAutomaticos::Previsualizador.new.previsualizar(
      plantilla: plantillas.first,
      factura: factura,
      importes_por_detalle: importes_por_detalle
    )
    unless previsualizacion[:puede_contabilizar]
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, [previsualizacion[:bloqueo]]
    end

    propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
      plantilla: plantillas.first,
      fecha: fecha,
      evento_key: evento_key,
      origen_type: 'CabeceraFactura',
      origen_id: factura.id,
      revision: 1,
      importes: {
        total: factura.total_factura,
        itbis: factura.itbis,
        descuento_valor: factura.descuento
      },
      importes_por_detalle: importes_por_detalle,
      contexto: { tercero: tercero, entidad: tercero, detalles: detalles, pagos: factura.metodos_de_pago.order(:id).to_a,
        configuracion_costeo_compra: factura.inventario_costeo_configuracion_snapshot },
      conversion_factor: previsualizacion.fetch(:conversion).fetch(:moneda_funcional_factor)
    )
    asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
      propuesta: propuesta,
      usuario_creador_id: factura.user_id,
      comentario: "Factura de compra ##{factura.id}"
    )
    if fuente_inventario_configurada
      Inventario::FuenteAsientoInventarioCompra.registrar_lote!(
        factura: factura,
        plantilla: plantillas.first,
        asiento: asiento,
        detalles: detalles,
        importes_por_detalle: importes_por_detalle,
        configuracion: factura.inventario_costeo_configuracion_snapshot
      )
    end
    mensajes << "Asiento automático ##{asiento.id} creado para la factura de compra."
    mensajes
  end

  private_class_method def self.contabilizar_venta_si_aplica!(factura)
    return [] unless system_has_contabilidad == true
    return [] unless factura.tipo.to_s.downcase == 'venta'
    return [] if factura.is_adelantada? || factura.is_nota? || factura.pre_factura.present?

    evento_key = Contabilidad::AsientosAutomaticos::Previsualizador.new.evento_key_para!(factura)
    fecha = factura.fecha_equivalente&.to_date
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La factura de venta no tiene una fecha efectiva válida para contabilizar.'] unless fecha

    plantillas = PlantillaAsientoAutomatico.vigente(evento_key, fecha).limit(2).to_a
    if plantillas.empty?
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ["No hay una plantilla publicada y vigente para contabilizar #{evento_key}. Configure y publique la regla antes de registrar ventas normales."]
    end
    if plantillas.length > 1
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ["Hay más de una versión publicada y vigente de #{evento_key}."]
    end

    detalles = factura.detalle_facturas.includes(:articulo).order(:id).to_a
    pagos = factura.metodos_de_pago.order(:id).to_a
    venta_fx = Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura)
    importes_fx = Contabilidad::MonedaExtranjera::ImportesFacturaVenta.new
    importes_por_detalle = venta_fx ? importes_fx.importes_por_detalle(factura) : {}
    importes_documento = venta_fx ? importes_fx.importes_documento(factura) : nil
    previsualizacion = Contabilidad::AsientosAutomaticos::Previsualizador.new.previsualizar(
      plantilla: plantillas.first,
      factura: factura
    )
    unless previsualizacion[:puede_contabilizar]
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, [previsualizacion[:bloqueo]]
    end

    propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
      plantilla: plantillas.first,
      fecha: fecha,
      evento_key: evento_key,
      origen_type: 'CabeceraFactura',
      origen_id: factura.id,
      revision: 1,
      importes: {
        total: venta_fx ? importes_documento[:total] : factura.total_factura,
        itbis: venta_fx ? importes_documento[:itbis] : factura.itbis,
        descuento_valor: venta_fx ? importes_documento[:descuento_valor] : factura.descuento
      },
      importes_por_detalle: importes_por_detalle,
      contexto: {
        tercero: factura.cliente, entidad: factura.cliente, detalles: detalles, pagos: pagos,
        factura_fx: venta_fx ? factura : nil
      },
      conversion_factor: venta_fx ? BigDecimal('1') : previsualizacion.fetch(:conversion).fetch(:moneda_funcional_factor)
    )
    asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
      propuesta: propuesta,
      usuario_creador_id: factura.user_id,
      comentario: "Factura de venta ##{factura.id}"
    )
    ["Asiento automático ##{asiento.id} creado para la factura de venta."]
  end

  private_class_method def self.contabilizar_costo_venta_si_aplica!(factura)
    return [] unless system_has_contabilidad == true
    return [] unless factura.tipo.to_s.downcase == 'venta'
    return [] if factura.is_nota? || factura.pre_factura.present?
    return [] if factura.is_adelantada? && !Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(factura)

    fecha = factura.fecha_equivalente&.to_date
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La venta no tiene una fecha efectiva válida para contabilizar su costo.'] unless fecha
    detalles = factura.detalle_facturas.includes(:articulo).order(:id).to_a
    inventariables = detalles.select { |detalle| detalle.articulo && Inventario::MovimientoFisico.inventariable?(detalle.articulo) }
    return [] if inventariables.empty?

    importes_por_detalle = Inventario::SalidaValorizada.importes_por_detalle!(factura: factura)
    FaltanteInventarioValorizado.where(origen_type: 'CabeceraFactura', origen_id: factura.id,
      tipo: 'faltante', politica_snapshot: 'permitir_con_ultimo_costo').order(:id).each do |faltante|
      Inventario::UltimoCosto.provisional!(faltante: faltante, actor: factura.user)
    end
    total_costo = importes_por_detalle.values.sum { |importe| BigDecimal((importe[:valor_funcional] || importe['valor_funcional']).to_s) }
    return [] unless total_costo.positive?

    detalles_asignados = detalles.select { |detalle| detalle.asignaciones_despachos_independientes.exists? }
    detalles_asignados_ids = detalles_asignados.map(&:id)
    detalles_sin_cobertura_wac = FaltanteInventarioValorizado.where(
      origen_type: 'CabeceraFactura', origen_id: factura.id,
      tipo: 'faltante', cantidad_wac_cubierta_base: 0
    ).pluck(:origen_detalle_id)
    detalles_omitidos_ids = (detalles_asignados_ids + detalles_sin_cobertura_wac).uniq
    if detalles_asignados_ids.any?
      importes_por_detalle = importes_por_detalle.reject do |detalle_id, _importe|
        detalles_asignados_ids.include?(detalle_id.to_s)
      end
      return [] if importes_por_detalle.values.none? do |importe|
        BigDecimal((importe[:valor_funcional] || importe['valor_funcional']).to_s).positive?
      end
    end

    plantillas = PlantillaAsientoAutomatico.vigente('factura_venta_costo_ventas', fecha).limit(2).to_a
    if plantillas.empty?
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No hay una plantilla publicada y vigente para contabilizar el costo de ventas. Complete y publique factura_venta_costo_ventas.']
    end
    if plantillas.length > 1
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Hay más de una plantilla publicada y vigente para el costo de ventas.']
    end

    cliente = factura.cliente
    propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
      plantilla: plantillas.first,
      fecha: fecha,
      evento_key: 'factura_venta_costo_ventas',
      origen_type: 'CabeceraFactura',
      origen_id: factura.id,
      revision: 1,
      importes: {},
      importes_por_detalle: importes_por_detalle,
      contexto: { tercero: cliente, entidad: cliente, detalles: detalles },
      conversion_factor: BigDecimal('1'),
      detalles_omitidos_ids: detalles_omitidos_ids
    )
    asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
      propuesta: propuesta,
      usuario_creador_id: factura.user_id,
      comentario: "Costo de ventas de factura ##{factura.id}"
    )
    ["Asiento automático ##{asiento.id} creado para el costo de ventas de la factura."]
  end

  private_class_method def self.compra_contado_efectivo?(factura)
    return false unless factura.condicion.to_s.casecmp('Contado').zero?
    return false unless factura.divisa&.is_principal == true

    MetodoDePago.contado_en_efectivo_completo?(factura.metodos_de_pago.reload, factura.total_factura)
  end

  private_class_method def self.nombre_documento
    case dgii_creation_context[:tipo_de_factura].descripcion
    when TiposFacturasDescripcion.cotizacion then 'Cotización'
    when TiposFacturasDescripcion.pre_venta  then 'Pre-Venta'
    else 'Factura'
    end
  end

  private_class_method def self.set_error_response(res, msgs)
    msgs = [msgs] unless msgs.is_a?(Array)
    res.add_msgs(msgs)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  # ===================================================================================================================================================

  def make_identificador
    fecha = fecha_equivalente.is_a?(String) ? DateTime.parse(fecha_equivalente) : fecha_equivalente

    cliente_id_formatted     = ("%04d" % (cliente_id || 0)).reverse
    user_id_formatted        = "%04d" % user_id
    detalles_count_formatted = ("%04d" % detalle_facturas.length).reverse
    factura_id_formatted     = "#{id} ".reverse
    fecha_formatted          = "#{fecha.to_i} ".reverse

    "#{cliente_id_formatted}#{user_id_formatted}#{detalles_count_formatted}#{factura_id_formatted}#{fecha_formatted}"
  end


  # ===================================================================================================================================================

  def self.comprobar_serial(params)
    res = Response.new
    serial_split = params[:serial].split(' ')
    obj = {}

    if serial_split[0]
      first_part = serial_split[0]

      cliente_id = first_part[0,4].reverse.to_i
      obj[:cliente] = cliente_id > 0 ? ClienteSerializer.to_hash(Cliente.find_by_id(cliente_id), { nombre_completo: true }) : nil

      user_id = first_part[4,4].to_i
      obj[:user] = UserSerializer.to_hash(User.find_by_id(user_id), { nombre_completo: true })

      obj[:cantidad_de_detalles] = first_part[8,4].reverse.to_i
    end

    obj[:factura_id] = serial_split[1].reverse if serial_split[1]

    if serial_split[2]
      fecha = DateTime.parse(calculateDateUTC(Time.at(serial_split[2].reverse.to_i)))
      obj[:fecha_equivalente] = fecha.strftime("%d/%m/%Y %I:%M:%S")
    end

    res.set_data(obj)
    res
  end


  # ===================================================================================================================================================

  def self.find_secuencias(params)
    res = Response.new

    data_secuencias = {
      :actual_paquete_comprobante => nil,
      :actual_secuencia_entidad   => nil,
      :numero_factura             => nil,
      :numero_comprobante         => nil,
    }

    if params[:tipo] == 'venta' && dgii_creation_context[:tipo_de_factura].descripcion != TiposFacturasDescripcion.pre_venta

      res_actual_paquete                            = SecuenciaComprobante.get_paquete_rnc_by_estado(params[:tipo_factura_id], true)

      return res_actual_paquete unless res_actual_paquete.status_valid

      data_secuencias[:actual_paquete_comprobante]  = res_actual_paquete.get_data
      next_secuencia_comprobante                    = data_secuencias[:actual_paquete_comprobante][:secuencia]
    end

    entidad_secuencia_id                            = params[:FACTURA_DE].present? && !params[:FACTURA_DE].nil? ? params[:FACTURA_DE] : params[:tipo_factura_id]

    data_secuencias[:actual_secuencia_entidad]      = SecuenciaFactura.bloquear(entidad_secuencia_id)
    if data_secuencias[:actual_secuencia_entidad].nil?
      res.add_msg('No existe la secuencia para este tipo de documento; contacte a soporte.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    data_secuencias[:numero_factura]                = (data_secuencias[:actual_secuencia_entidad][:secuencia] || 0) + 1

    numero_comprobante                              = CabeceraFactura.format_comprobante(next_secuencia_comprobante, params)
    data_secuencias[:numero_comprobante]            = numero_comprobante


    res.set_data(data_secuencias)
    return res
  end

  # ===================================================================================================================================================

  def self.format_comprobante(next_secuencia_comprobante, params)
    if params[:tipo] == 'venta'
      return "%013d" % next_secuencia_comprobante if dgii_creation_context[:tipo_de_factura].key == TiposFacturasKey.factura_sin_comprobante

      serie_indicator   = dgii_creation_context[:is_electronica] ? 'E' : 'B'
      secuencial_length = dgii_creation_context[:is_electronica] ? '10' : '8'
      return "#{serie_indicator}#{dgii_creation_context[:tipo_de_factura].referencia}#{"%0#{secuencial_length}d" % next_secuencia_comprobante}"
    end

    return params[:numero_comprobante].upcase if params[:tipo] == TiposFacturasDescripcion.compra.downcase

    nil
  end

  # ===================================================================================================================================================

  def procesos_cabecera
    res               = Response.new

    unless self.estado
      return res
    end

    return res if system_has_contabilidad == true && self.class.dgii_creation_context[:conversion_informativa]

    unless self.pre_factura.nil?
      res = CabeceraFactura.payFactura(self.pre_factura, {'deposito' => self.total_factura}, true)
    end

    unless self.cotizacion.nil?
      res = CabeceraFactura.payFactura(self.cotizacion, {'deposito' => self.total_factura}, true)
    end

    return res
  end

  # ===================================================================================================================================================
  def self.update_secuencias(data_secuencias)
    return update_secuencia_compra(data_secuencias) if dgii_creation_context[:tipo_de_documento].descripcion == TiposFacturasDescripcion.compra

    update_secuencia_venta(data_secuencias)
  end

  private_class_method def self.update_secuencia_compra(data_secuencias)
    res = Response.new
    return res if data_secuencias[:actual_secuencia_entidad].update({ secuencia: data_secuencias[:numero_factura] })

    res.add_msg("Error actualizando la tabla de secuencia de Factura Compra")
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  private_class_method def self.update_secuencia_venta(data_secuencias)
    res = Response.new

    unless data_secuencias[:actual_secuencia_entidad].update({ secuencia: data_secuencias[:numero_factura] })
      res.add_msg("Error actualizando la tabla de secuencia de Factura Venta")
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    log_increment_secuencia_comprobante
    return res unless debe_aumentar_paquete_comprobante?(data_secuencias)

    res_aumento = SecuenciaComprobante.aumentar_secuencia_comprobante(data_secuencias[:actual_paquete_comprobante][:id])
    return res if res_aumento.status_valid

    res.add_msgs(res_aumento.get_msgs.to_a)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  private_class_method def self.debe_aumentar_paquete_comprobante?(data_secuencias)
    dgii_creation_context[:increment_secuencia_comprobante] &&
      !data_secuencias[:actual_paquete_comprobante].nil? &&
      data_secuencias[:actual_paquete_comprobante][:id].present?
  end

  private_class_method def self.log_increment_secuencia_comprobante
    puts " "
    puts " "
    puts " "
    puts "dgii_creation_context[:increment_secuencia_comprobante] >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>> ".red + " #{dgii_creation_context[:increment_secuencia_comprobante]}"
    puts " "
    puts " "
    puts " "
  end


  # ===================================================================================================================================================
  def self.calculateNextDay
    next_date = CalendarEvent.next_working_day_after(Date.current)
    Time.find_zone(CalendarEvent::TIMEZONE_DEFAULT).local(next_date.year, next_date.month, next_date.day, 8, 1)
  end

  # ===================================================================================================================================================
  def self.get_group_facturas_by_id(params)
    res                = Response.new()

    ids                = params[:ids].split(',').map(&:to_i)
    facturas           = CabeceraFactura.where(id: ids).includes(CabeceraFactura.models_includes)

    res.set_data(facturas, {all: true})

    return res
  end

  # ===================================================================================================================================================
  # def self.get_one_by_id(params)
  # end
  # ===================================================================================================================================================

  def self.get_facturas_by_params(params, paginate_options, parametros_opcionales)
    res                  = Response.new(paginate_options)

    campoNum           = params[:campo]
    valor_des          = params.has_key?(:valor) ? decrypt(params[:valor].gsub(/\b&^IC\b/, '\\')) : ''
    tipo_factura_id    = params[:tipo_factura_id]
    is_adelantada      = params[:is_adelantada] != '0' ? params[:is_adelantada].to_boolean : false
    tipo               = params[:tipo] ? params[:tipo] : 'venta'
    pagada             = params[:pagada] != '0' ? params[:pagada].to_boolean : '0'
    estado             = params[:estado] != '0' ? params[:estado].to_boolean : '0'
    serie              = params[:serie] ? params[:serie] : SerieFactura.all
    is_externa         = params[:is_externa].present? ? params[:is_externa].to_boolean : false
    is_externa         = false if exclude_external_for_use?(params[:use_for] || params['use_for'])


    campo              = FacturasParams.get_campo_by_param(campoNum)
    valor_des          = FacturasParams.parse_valor_by_param(campoNum, valor_des)
    limit_             = campo == FacturasParams.last_50 ? 50 : nil

    valor_where = FacturasParams.params_to_parse_int.my_includes_str(FacturasParams.enum[:"#{campo}"]) ? valor_des : "'#{valor_des}' "

    where_ = "cabecera_facturas.tipo = '#{tipo}' AND cabecera_facturas.es_apertura_auxiliar = FALSE "
    where_ += "AND cabecera_facturas.is_adelantada = #{is_adelantada} "                                               if is_adelantada
    where_ += 'AND (detalle_facturas.retirado < detalle_facturas.cantidad_en_unidades and articulos.estado = true) '  if is_adelantada
    where_ += "AND cabecera_facturas.#{campo} = #{valor_where} "                                                      unless campo == FacturasParams.last_50 || campo == FacturasParams.todas
    where_ += "AND cabecera_facturas.tipo_factura_id = #{tipo_factura_id} "                                           unless tipo_factura_id == "0"
    where_ += "AND cabecera_facturas.pagada = #{pagada} "                                                             if params[:pagada].present? && pagada != "0"
    where_ += "AND cabecera_facturas.estado = #{estado} "                                                             if params[:estado].present? && estado != "0"
    where_ += "AND cabecera_facturas.serie = '#{serie}' "                                                             if serie != SerieFactura.all
    where_ += "AND COALESCE(cabecera_facturas.is_external, false) = #{is_externa} "

    joins_ = 'inner join tipo_facturas on cabecera_facturas.tipo_factura_id = tipo_facturas.id inner join users on cabecera_facturas.user_id = users.id '
    joins_ += 'inner join detalle_facturas on cabecera_facturas.id = detalle_facturas.cabecera_factura_id ' if is_adelantada
    joins_ += 'inner join articulos on detalle_facturas.articulo_id = articulos.id'                         if is_adelantada

    facturas = CabeceraFactura.joins(joins_)
                             .where(where_)
                             .includes(CabeceraFactura.models_includes)
                             .order('cabecera_facturas.id DESC')
                             .group('cabecera_facturas.id')
                             .limit(limit_)

    if facturas.exists?
      res.set_data(facturas, {all: true, **parametros_opcionales})
    else
      cantidad_registros = CabeceraFactura.all.count

      documento =  tipo == TiposFacturasDescripcion.cotizacion  ? 'Cotizaciones' : tipo == TiposFacturasDescripcion.pre_venta ? 'Pre-Ventas' : 'Facturas'

      res.add_msg("No existen #{documento} con las especificaciones introducidas") if !is_adelantada && cantidad_registros != 0
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  def self.exclude_external_for_use?(use_for)
    %w[nota_credito nota_debito].include?(use_for.to_s)
  end

  # ===================================================================================================================================================
  def self.get_viajes_by_completar(params, paginate_options, parametros_opcionales)
    res                  = Response.new(paginate_options)

    palabra_a_buscar = params[:palabra_a_buscar].to_s
    factura_id = params[:factura_id].presence
    mostrar_completadas = ActiveModel::Type::Boolean.new.cast(params[:mostrar_completadas])
    condicion = params[:condicion].presence
    camion_id = params[:camion_id].presence
    chofer_id = params[:chofer_id].presence
    joins_ = 'left join clientes on clientes.id = cabecera_facturas.cliente_id'
    search_sql = "lower(concat_ws(' ', cabecera_facturas.numero_comprobante, cabecera_facturas.numero_factura, clientes.nombre, clientes.apellido)) like lower(?)"
    search_value = "%#{ActiveRecord::Base.sanitize_sql_like(palabra_a_buscar)}%"

    cabeceras = CabeceraFactura.joins(joins_).where(is_viaje: true, estado: true)
    unless mostrar_completadas || factura_id
      cabeceras = cabeceras.where('cabecera_facturas.fecha_completada IS NULL OR (cabecera_facturas.fecha_completada BETWEEN ? AND ?)', DateTime.now.beginning_of_day - 3.days, DateTime.now.end_of_day)
    end
    cabeceras = cabeceras.where(id: factura_id) if factura_id
    cabeceras = cabeceras.where(condicion: condicion) if condicion

    if camion_id || chofer_id
      cabeceras = cabeceras.joins(:movimientos_viaje)
      cabeceras = cabeceras.where(movimientos_viaje: { vehiculo_id: camion_id }) if camion_id
      cabeceras = cabeceras.where(movimientos_viaje: { user_id: chofer_id }) if chofer_id
    end

    cabeceras = cabeceras.where(search_sql, search_value) unless factura_id
    cabeceras = cabeceras.order('cabecera_facturas.id DESC').group('cabecera_facturas.id')

    total_registros, summary = get_viajes_by_completar_summary(cabeceras)
    res.set_summary(summary, total_registros)

    if total_registros > 0
      res.set_data(cabeceras, {all: true, **parametros_opcionales}, CabeceraFactura.models_includes)
      res.set_summary(summary, total_registros)
    else
      cantidad_registros = CabeceraFactura.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? 'No existen facturas registradas.' : 'No existen facturas con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  def self.get_viajes_by_completar_summary(cabeceras)
    relation = cabeceras.except(:select, :order, :group, :limit, :offset)
    row = relation.select(
      "COUNT(DISTINCT cabecera_facturas.id) AS total_registros",
      "COUNT(DISTINCT cabecera_facturas.id) FILTER (WHERE cabecera_facturas.fecha_completada IS NOT NULL) AS viajes_completados_count",
      "COUNT(DISTINCT cabecera_facturas.id) FILTER (WHERE cabecera_facturas.fecha_completada IS NULL AND EXISTS (SELECT 1 FROM detalle_recibos WHERE detalle_recibos.cabecera_factura_id = cabecera_facturas.id)) AS viajes_abonados_count",
      "COUNT(DISTINCT cabecera_facturas.id) FILTER (WHERE cabecera_facturas.fecha_completada IS NULL AND NOT EXISTS (SELECT 1 FROM detalle_recibos WHERE detalle_recibos.cabecera_factura_id = cabecera_facturas.id)) AS viajes_pendientes_count",
      "COUNT(DISTINCT cabecera_facturas.id) FILTER (WHERE cabecera_facturas.fecha_completada IS NULL) AS viajes_no_completados_count"
    ).take

    total_registros           = row.total_registros.to_i
    completados_count         = row.viajes_completados_count.to_i
    abonados_count            = row.viajes_abonados_count.to_i
    pendientes_count          = row.viajes_pendientes_count.to_i
    no_completados_count      = row.viajes_no_completados_count.to_i

    summary = {
      viajes_completados_count: completados_count,
      viajes_abonados_count: abonados_count,
      viajes_pendientes_count: pendientes_count,
      viajes_no_completados_count: no_completados_count,
      viajes_completados_percent: porcentaje_viajes(completados_count, total_registros),
      viajes_abonados_percent: porcentaje_viajes(abonados_count, total_registros),
      viajes_pendientes_percent: porcentaje_viajes(pendientes_count, total_registros)
    }

    [total_registros, summary]
  end

  def self.get_facturas_transferibles(params, paginate_options, parametros_opcionales)
    res = Response.new(paginate_options)
    exclude_id = params[:exclude_id].presence
    palabra_a_buscar = params[:palabra_a_buscar].to_s.strip
    search_value = "%#{ActiveRecord::Base.sanitize_sql_like(palabra_a_buscar)}%"
    total_buscado = palabra_a_buscar.delete(',').strip

    facturas = CabeceraFactura
      .left_joins(:cliente, :tipo_factura)
      .where(estado: true)
      .where('COALESCE(cabecera_facturas.is_viaje, false) = false')
      .where.not(numero_comprobante: nil)
      .where.not(cliente_id: nil)
      .where(clientes: { estado: true })
      .where(fecha_completada: nil)
      .where.not(id: exclude_id)

    if palabra_a_buscar.present?
      texto_busqueda = "lower(concat_ws(' ', cabecera_facturas.numero_comprobante, cabecera_facturas.numero_factura, cabecera_facturas.condicion, cabecera_facturas.total_factura::text, clientes.nombre, clientes.apellido, tipo_facturas.descripcion)) like lower(?)"
      if total_buscado.match?(/\A\d+(?:\.\d+)?\z/)
        facturas = facturas.where("#{texto_busqueda} OR cabecera_facturas.total_factura = ?", search_value, total_buscado.to_f)
      else
        facturas = facturas.where(texto_busqueda, search_value)
      end
    end

    facturas = facturas.order('cabecera_facturas.id DESC').limit(50)

    if facturas.exists?
      res.set_data(facturas, { all: true, **parametros_opcionales }, CabeceraFactura.models_includes_for(movimientos_viaje: false))
    else
      res.set_data([])
      res.add_msg('No existen facturas disponibles para transferir el viaje.')
      res.set_status(HTTP_STATUS_CODE[:ok])
    end

    res
  end

  def self.porcentaje_viajes(count, total_registros)
    return 0 if total_registros.to_i == 0

    ((count.to_f / total_registros.to_f) * 100).round(2)
  end

  # ===================================================================================================================================================
  def self.get_facturas_by_cliente_id_and_estado(params, paginate_options)
    res                          = Response.new(paginate_options)

    pagada = ActiveModel::Type::Boolean.new.cast(params[:pagada])
    credit_invoices = CabeceraFactura.where(
      cliente_id: params[:cliente_id],
      pagada: pagada,
      tipo: 'venta',
      condicion: 'Crédito',
      estado: true
    )
    cash_trips = CabeceraFactura.where(
      cliente_id: params[:cliente_id],
      is_viaje: true,
      condicion: 'Contado',
      estado: true
    ).where.not(balance: 0)
    facturas = credit_invoices.or(cash_trips).order('cabecera_facturas.id DESC')

    if facturas.exists?
      res.set_data(facturas, {all: true}, CabeceraFactura.models_includes)
    else
      res.add_msg('El cliente buscado no tiene facturas pendientes.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
    end

    return res
  end

  # ====================================================================================================

  def verificateFacturaHasPagos()
    res     = Response.new
    pagos   = DetalleRecibo.where({ cabecera_factura_id: self.id })

    res.set_data(pagos.length > 0 || self.balance < self.total_factura)
    return res
  end

  # ====================================================================================================

  def verificateFacturaHasNotas()
    res         = Response.new
    has_notas   = self.facturas_aplicadas.length > 0
    res.set_data(has_notas)
    return res
  end

  # ====================================================================================================

  def verificateCanUpdateViaje()
    res                = Response.new
    res_pagos          = self.verificateFacturaHasPagos
    ha_recibido_pagos  = res_pagos.get_data

    res.set_data({is_viaje: self.is_viaje, can_update: !ha_recibido_pagos})
    return res
  end

  def tiene_conduces_activos?
    detalle_ids = detalle_facturas.pluck(:id)
    return false if detalle_ids.empty?

    DetalleConduce.joins(:cabecera_conduce)
      .where(detalle_factura_id: detalle_ids, cabecera_conduces: { estado: true })
      .exists?
  end

  def tiene_conduces_relacionados?
    detalle_ids = detalle_facturas.pluck(:id)
    return false if detalle_ids.empty?

    DetalleConduce.where(detalle_factura_id: detalle_ids).exists?
  end

  def tiene_asignaciones_despachos_independientes?
    detalle_ids = detalle_facturas.pluck(:id)
    return false if detalle_ids.empty?

    AsignacionConduceFactura.where(detalle_factura_id: detalle_ids).exists?
  end

  def tiene_asiento_automatico_procesado?
    return false unless persisted?

    ContabilizacionAutomatica.where(origen_type: self.class.base_class.name, origen_id: id)
      .where.not(procesado_at: nil)
      .exists?
  end

    # ====================================================================================================
  def self.verificate_can_update_factura(id)
    res            = Response.new
    factura        = CabeceraFactura.lock.find_by_id(id)
    last_cuadre    = CuadreCaja.all.last

    if factura
      return set_error_response(res, 'La factura ya no está activa.') unless factura.estado
      return set_error_response(res, 'El documento de apertura es histórico y no se puede editar.') if factura.es_apertura_auxiliar?

      if factura.fiscal_document_locked?
        return set_error_response(res, 'La factura tiene un envío fiscal registrado. Use una nota para corregirla.')
      end

      msg_             = nil

      if factura.tiene_asiento_automatico_procesado?
        res.add_msg(MENSAJE_BLOQUEO_ASIENTO_PROCESADO)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      if factura.tiene_asignaciones_despachos_independientes?
        res.add_msg('La factura tiene despachos independientes asignados; no se puede editar hasta implementar una reversa y reproceso seguros.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      if factura.tipo.to_s.downcase == 'venta' && MovimientoInventarioValorizado.exists?(
        origen_type: 'CabeceraFactura', origen_id: factura.id, tipo: 'venta', direccion: 'salida'
      )
        res.add_msg('La factura tiene una salida de inventario valorizada con costo promedio móvil y no se puede editar hasta implementar un flujo seguro de reversa y reproceso.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      if factura.tiene_conduces_relacionados?
        mensaje = factura.tiene_conduces_activos? ?
          'La factura no se puede editar mientras tenga conduces activos. Anule primero los conduces relacionados.' :
          'La factura no se puede editar porque sus detalles conservan historial de conduces.'
        res.add_msg(mensaje)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      if last_cuadre.nil? || comparar_fecha(calculateDateUTC(factura[:fecha_equivalente]).to_s, calculateDateUTC(last_cuadre[:fecha_equivalente]).to_s, ">=")


        # ver si la factura tiene algun pago.
        res_pagos        = factura.verificateFacturaHasPagos
        has_pagos        = res_pagos.get_data
        msg_             = 'La factura no puede ser editada, por que ya ha recibido pagos anteriormente.' if has_pagos && !factura.is_contado

        # ver si la factura tiene alguna nota de credito.
        res_notas        = factura.verificateFacturaHasNotas
        has_notas        = res_notas.get_data
        msg_             = 'La factura no puede ser editada, por que ha sido modificada por una nota.' if has_notas

        if has_notas || (has_pagos && !factura.is_contado)
          res.add_msg(msg_)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

        return res unless res.status_valid

      else
        res_verificate   = factura.verificateCanUpdateViaje
        verificacion     = res_verificate.get_data

        msg_             = 'La factura no puede ser editada, por que no es del dia de hoy.'                           if !verificacion[:is_viaje] && !verificacion[:can_update]
        msg_             = 'La factura no puede ser editada, por que el viaje ya ha recibido un pago anteriormente.'  if verificacion[:is_viaje] && !verificacion[:can_update]

        res.set_status(HTTP_STATUS_CODE[:conflict]) if !verificacion[:can_update]
      end

      res.set_data({canUpdate: true}) unless msg_.nil?
      res.add_msg(msg_) unless msg_.nil?
    else
      res.add_msg('No se encuentra la factura a editar, Por favor comunicarse con el soporte de Novac System.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ====================================================================================================
  def self.updateFactura(params)
    res = Response.new
    bloqueo_asignaciones = bloquear_asignaciones_conduces_sin_integracion(params)
    return bloqueo_asignaciones if bloqueo_asignaciones

    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :cabecera_factura)
      fingerprint_payload = Inventario::Idempotency.payload_from(params, wrapper: :cabecera_factura)
        .merge('actor_id' => get_current_user[:id], 'record_id' => params[:id].to_i)
      fingerprint = Inventario::Idempotency.fingerprint(fingerprint_payload)

      CabeceraFactura.transaction do
        Inventario::Ledger.lock!
        if (request = Inventario::Idempotency.find_request!(
          entity_type: 'cabecera_factura', action: 'update', key: idempotency_key, fingerprint: fingerprint
        ))
          res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
          res.add_msg('Factura ya procesada; se devolvió la respuesta original.')
          next
        end

        res = update_factura_sin_idempotencia(params, idempotency_key: idempotency_key)
        unless res.status_valid
          raise ActiveRecord::Rollback
        end

        Inventario::Idempotency.store_request!(
          entity_type: 'cabecera_factura',
          action: 'update',
          key: idempotency_key,
          fingerprint: fingerprint,
          record_id: params[:id],
          actor_id: get_current_user[:id],
          response_payload: res.get_data
        )
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotUnique
      request = Inventario::IdempotencyRequest.find_by(entity_type: 'cabecera_factura', action: 'update', idempotency_key: idempotency_key)
      if request && request.request_fingerprint == fingerprint
        res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
        res.add_msg('Factura ya procesada; se devolvió la respuesta original.')
      else
        res.add_msg('La clave de idempotencia ya se utilizó con datos distintos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end
    res
  end

  def self.update_factura_sin_idempotencia(params, idempotency_key:)
    res                    = Response.new
    CabeceraFactura.transaction do
      Inventario::Ledger.lock!
      factura_actual = CabeceraFactura.find_by(id: params[:id])
      Cliente.lock.find_by(id: factura_actual.cliente_id) if factura_actual&.cliente_id
      factura_actual&.reload(lock: true)
      return set_error_response(res, 'Una conversión informativa conserva su historial; registre una nueva operación.') if
        factura_actual && Contabilidad::ConversionInformativa.protegido?(factura_actual.id)
      res_validado         = verificate_can_update_factura(params[:id])

      if res_validado.status_valid

        res_importes = validar_consistencia_importes(params)
        return res_importes unless res_importes.status_valid

        factura_nueva      = params

        factura_original   = CabeceraFactura.find_by_id(params[:id])
        error_fiscal = error_politica_itbis_fiscal(factura_original&.tipo, factura_original&.fecha_equivalente, params)
        return set_error_response(Response.new, error_fiscal) if error_fiscal
        mensaje_bloqueo_fx = Contabilidad::FeatureGateMonedaExtranjera.mensaje_bloqueo_venta(
          params: factura_nueva,
          factura_actual: factura_original
        )
        return set_error_response(Response.new, mensaje_bloqueo_fx) if mensaje_bloqueo_fx

        if factura_original&.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
           MovimientoInventarioValorizado.exists?(origen_type: 'CabeceraFactura', origen_id: factura_original.id)
          return set_error_response(
            Response.new,
            'La compra ya tiene movimientos valorizados y no se puede editar. Anule y vuelva a registrar la factura cuando exista un flujo seguro de reversa y reproceso.'
          )
        end
        if factura_original&.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
          configuracion = Inventario::CompraValorizada.bloquear_configuracion_para_transaccion!
          if factura_original.itbis_recuperable_compra_snapshot == Inventario::ItbisCompra::POR_LINEA ||
              configuracion&.itbis_recuperable == Inventario::ItbisCompra::POR_LINEA
            return set_error_response(res, 'Una compra con tratamiento de ITBIS por línea no se puede editar; registre una nota o reversa autorizada.')
          end
        end
        snapshot_divisa, error_divisa = snapshot_divisa_compra(params, factura_original)
        return set_error_response(Response.new, error_divisa) if error_divisa

        pagos, forma_pago, conservar_pagos, error_pagos = preparar_pagos_actualizacion(
          factura_original,
          factura_nueva,
          snapshot_divisa
        )
        return set_error_response(Response.new, error_pagos) if error_pagos

        if factura_original.condicion == 'Crédito'
          calculo_para_balancear_cliente  = factura_nueva['total_factura'] - factura_original.total_factura
          resultCliente                   = Cliente.calculate_balance_cliente(factura_original.cliente_id, calculo_para_balancear_cliente, "+")

          unless resultCliente.status_valid
            res.add_msg(resultCliente.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end
        end

        res_detalles = DetalleFactura.proceso_editar_detalles(
          factura_nueva,
          factura_original,
          idempotency_key: idempotency_key
        )

        if res_detalles.status_valid
          factura_original.total_factura   = factura_nueva['total_factura']
          factura_original.itbis           = factura_nueva['itbis']
          factura_original.descuento       = factura_nueva['descuento']
          factura_original.Bruto           = factura_nueva['Bruto']
          factura_original.pagada          = factura_nueva['pagada']
          factura_original.balance         = factura_nueva['balance']
          factura_original.devuelta        = factura_nueva['devuelta']
          factura_original.assign_attributes(snapshot_divisa)
          factura_original.forma_pago = forma_pago unless conservar_pagos

          if factura_original.save!
            MetodoDePago.reemplazar!(factura_original, pagos) if pagos
            factura_editada                = CabeceraFactura.find_by_id(params[:id])
            res.set_data(factura_editada, {all: true, movimientos_viaje: true})
            res.add_msg('Factura editada correctamente.')
          else
            res.add_msgs(factura_original.errors.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end

        else
          res.add_msgs(res_detalles.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

      else
        res.add_msgs(res_validado.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback if factura_original&.errors&.any? || !res.status_valid
    end

    return res
  end

  # =====================================================================================================================

  def self.update_movimientos_viaje(params)
    res = Response.new
    factura = CabeceraFactura.find_by_id(params[:id])

    unless factura
      res.add_msg('La factura no existe.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
      return res
    end

    unless factura.is_viaje && factura.movimientos_viaje.exists?
      res.add_msg('La factura no tiene un viaje asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if factura.fecha_completada.present? || factura.verificateFacturaHasPagos.get_data
      res.add_msg('No se pueden modificar los movimientos de un viaje que ya tiene pagos o está completado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    movimientos_param = Array(params[:movimientos_viaje]).map do |movimiento|
      {
        vehiculo_id: movimiento[:vehiculo_id].presence || movimiento['vehiculo_id'].presence,
        user_id: movimiento[:user_id].presence || movimiento['user_id'].presence || movimiento[:chofer_id].presence || movimiento['chofer_id'].presence,
      }
    end

    if movimientos_param.empty? || movimientos_param.any? { |movimiento| movimiento[:vehiculo_id].blank? || movimiento[:user_id].blank? }
      res.add_msg('Debe seleccionar al menos un camión y un chofer para cada camión.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    vehiculo_ids = movimientos_param.map { |movimiento| movimiento[:vehiculo_id].to_i }
    if vehiculo_ids.uniq.length != vehiculo_ids.length
      res.add_msg('No se puede asignar el mismo camión más de una vez.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    vehiculos = Vehiculo.where(id: vehiculo_ids, estado: true).index_by(&:id)
    if vehiculos.length != vehiculo_ids.length
      res.add_msg('Uno o más camiones no existen o están inactivos.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    chofer_ids = movimientos_param.map { |movimiento| movimiento[:user_id].to_i }.uniq
    chofer_ids_con_rol = User.joins(:roles).where(id: chofer_ids, estado: true, roles: { key: 'chofer' }).pluck(:id).uniq
    choferes = User.where(id: chofer_ids_con_rol, estado: true).index_by(&:id)
    if choferes.length != chofer_ids.length
      res.add_msg('Uno o más choferes no existen, están inactivos o no tienen el rol de chofer.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      CabeceraFactura.transaction do
        factura.with_lock do
          unless factura.is_viaje && factura.movimientos_viaje.exists?
            res.add_msg('La factura no tiene un viaje asignado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          if factura.fecha_completada.present? || factura.verificateFacturaHasPagos.get_data
            res.add_msg('No se pueden modificar los movimientos de un viaje que ya tiene pagos o está completado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          movimientos_actuales = factura.movimientos_viaje.to_a
          ids_vehiculos = (movimientos_actuales.map(&:vehiculo_id) + vehiculo_ids).compact.uniq.sort
          vehiculos_bloqueados = Vehiculo.where(id: ids_vehiculos).lock.load.index_by(&:id)
          unless vehiculos_bloqueados.values_at(*vehiculo_ids).compact.length == vehiculo_ids.length && vehiculos_bloqueados.values_at(*vehiculo_ids).all?(&:estado)
            res.add_msg('Uno o más camiones fueron desactivados y ya no pueden asignarse.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          choferes_validos = User.joins(:roles).where(id: chofer_ids, estado: true, roles: { key: 'chofer' }).pluck(:id).uniq
          unless choferes_validos.length == chofer_ids.length
            res.add_msg('Uno o más choferes fueron desactivados o perdieron el rol de chofer.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          movimientos_actuales.each(&:destroy!)
          movimientos_param.each do |movimiento|
            MovimientoViaje.create!(cabecera_factura: factura, vehiculo: vehiculos.fetch(movimiento[:vehiculo_id].to_i), user: choferes.fetch(movimiento[:user_id].to_i))
          end
        end
      end

      res.set_data(factura.reload, { all: true, movimientos_viaje: true })
      res.add_msg('Pedido actualizado correctamente.')
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue KeyError
      res.add_msg('No se pudo encontrar uno de los camiones o choferes seleccionados.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  def self.validar_fecha_viaje_minima(res, fecha_viaje, fecha_existente = nil)
    fecha_minima = [Time.zone.today, fecha_existente&.to_date].compact.max
    return true if fecha_viaje.present? && fecha_viaje.to_date >= fecha_minima

    res.add_msg("La fecha del viaje no puede ser anterior al #{fecha_minima.strftime('%d/%m/%Y')}.")
    res.set_status(HTTP_STATUS_CODE[:conflict])
    false
  end
  private_class_method :validar_fecha_viaje_minima

  # Asigna un viaje a una factura ya realizada sin ejecutar el flujo de edición
  # de facturas ni ninguna operación relacionada con DGII.
  def self.convertir_a_viaje(params)
    res = Response.new
    factura = CabeceraFactura.find_by_id(params[:id])

    unless factura
      res.add_msg('La factura no existe.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
      return res
    end

    return set_error_response(res, 'Un documento de apertura no se puede convertir a viaje.') if factura.es_apertura_auxiliar?

    unless factura.estado
      res.add_msg('Solo se pueden convertir facturas activas.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    unless factura.numero_comprobante.present?
      res.add_msg('Solo se pueden convertir facturas ya realizadas.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if factura.is_viaje || factura.movimientos_viaje.exists?
      res.add_msg('La factura ya tiene un viaje asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    cliente_id = params[:cliente_id].presence
    cliente_a_asignar = nil

    if factura.cliente_id.blank?
      if cliente_id.blank?
        res.add_msg('Debe asignar un cliente antes de convertir la factura en viaje.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      cliente_a_asignar = Cliente.where(id: cliente_id, estado: true).first
      unless cliente_a_asignar
        res.add_msg('El cliente seleccionado no existe o está inactivo.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    elsif cliente_id.present? && factura.cliente_id.to_i != cliente_id.to_i
      res.add_msg('La factura ya tiene un cliente asignado diferente.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    fecha_viaje = params[:fecha_viaje].presence
    movimientos_param = params[:movimientos_viaje].presence

    if movimientos_param.blank? && params[:vehiculo_id].present?
      movimientos_param = [{ vehiculo_id: params[:vehiculo_id], user_id: params[:chofer_id].presence || params[:user_id] }]
    end

    if fecha_viaje.blank?
      res.add_msg('La fecha del viaje es obligatoria.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      fecha_viaje = Time.zone.parse(fecha_viaje.to_s)
    rescue ArgumentError, TypeError
      fecha_viaje = nil
    end

    if fecha_viaje.nil?
      res.add_msg('La fecha del viaje no es válida.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    return res unless validar_fecha_viaje_minima(res, fecha_viaje)

    movimientos = Array(movimientos_param).map do |movimiento|
      {
        vehiculo_id: movimiento[:vehiculo_id].presence || movimiento['vehiculo_id'].presence,
        user_id: movimiento[:user_id].presence || movimiento['user_id'].presence || movimiento[:chofer_id].presence || movimiento['chofer_id'].presence,
      }
    end

    if movimientos.empty? || movimientos.any? { |movimiento| movimiento[:vehiculo_id].blank? || movimiento[:user_id].blank? }
      res.add_msg('Debe seleccionar al menos un camión y un chofer para cada camión.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    vehiculo_ids = movimientos.map { |movimiento| movimiento[:vehiculo_id].to_i }
    if vehiculo_ids.uniq.length != vehiculo_ids.length
      res.add_msg('No se puede asignar el mismo camión más de una vez.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    vehiculos = Vehiculo.where(id: vehiculo_ids, estado: true).index_by(&:id)
    if vehiculos.length != vehiculo_ids.length
      res.add_msg('Uno o más camiones no existen o están inactivos.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    chofer_ids = movimientos.map { |movimiento| movimiento[:user_id].to_i }.uniq
    chofer_ids_con_rol = User.joins(:roles).where(id: chofer_ids, estado: true, roles: { key: 'chofer' }).pluck(:id).uniq
    choferes = User.where(id: chofer_ids_con_rol, estado: true).index_by(&:id)
    if choferes.length != chofer_ids.length
      res.add_msg('Uno o más choferes no existen, están inactivos o no tienen el rol de chofer.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      CabeceraFactura.transaction do
        factura.with_lock do
          if !factura.estado || !factura.numero_comprobante.present?
            res.add_msg('Solo se pueden convertir facturas activas y ya realizadas.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          if factura.is_viaje || factura.movimientos_viaje.exists?
            res.add_msg('La factura ya tiene un viaje asignado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          if cliente_a_asignar && factura.cliente_id.present? && factura.cliente_id.to_i != cliente_a_asignar.id.to_i
            res.add_msg('La factura ya tiene un cliente asignado diferente.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          factura.cliente_id = cliente_a_asignar.id if cliente_a_asignar
          factura.update!(is_viaje: true, fecha_viaje: fecha_viaje)

          vehiculos_bloqueados = Vehiculo.where(id: vehiculo_ids.sort).lock.index_by(&:id)
          unless vehiculos_bloqueados.length == vehiculo_ids.length && vehiculos_bloqueados.values.all?(&:estado)
            res.add_msg('Uno o más camiones fueron desactivados y ya no pueden asignarse.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          choferes_validos = User.joins(:roles).where(id: chofer_ids, estado: true, roles: { key: 'chofer' }).pluck(:id).uniq
          unless choferes_validos.length == chofer_ids.length
            res.add_msg('Uno o más choferes fueron desactivados o perdieron el rol de chofer.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          movimientos.each do |movimiento|
            MovimientoViaje.create!(
              cabecera_factura: factura,
              vehiculo: vehiculos_bloqueados.fetch(movimiento[:vehiculo_id].to_i),
              user: choferes.fetch(movimiento[:user_id].to_i),
            )
          end
        end

        res.set_data(factura, { all: true, movimientos_viaje: true })
        res.add_msg('Viaje asignado correctamente.') if res.status_valid
        raise ActiveRecord::Rollback unless res.status_valid
      end
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue ActiveRecord::RecordNotFound
      res.add_msg('No se pudo encontrar una de las entidades seleccionadas.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

  def self.desasignar_viaje(params)
    res = Response.new
    factura = CabeceraFactura.find_by_id(params[:id])

    unless factura
      res.add_msg('La factura no existe.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
      return res
    end

    unless factura.is_viaje && factura.movimientos_viaje.exists?
      res.add_msg('La factura no tiene un viaje asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if factura.fecha_completada.present?
      res.add_msg('No se puede desasignar un viaje que ya está completado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      CabeceraFactura.transaction do
        factura.with_lock do
          unless factura.is_viaje && factura.movimientos_viaje.exists?
            res.add_msg('La factura no tiene un viaje asignado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          if factura.fecha_completada.present?
            res.add_msg('No se puede desasignar un viaje que ya está completado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          movimientos = factura.movimientos_viaje.includes(:vehiculo).to_a
          ids_vehiculos = movimientos.map(&:vehiculo_id).compact.uniq.sort
          Vehiculo.where(id: ids_vehiculos).lock.load
          movimientos.each(&:destroy!)

          factura.update!(is_viaje: false, fecha_viaje: nil)
        end
      end

      res.set_data(factura, { all: true, movimientos_viaje: true })
      res.add_msg('Viaje desasignado correctamente.')
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

  def self.editar_fecha_viaje(params)
    res = Response.new
    factura = CabeceraFactura.find_by_id(params[:id])

    unless factura
      res.add_msg('La factura no existe.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
      return res
    end

    unless factura.is_viaje && factura.movimientos_viaje.exists?
      res.add_msg('La factura no tiene un viaje asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if factura.fecha_completada.present? || factura.verificateFacturaHasPagos.get_data
      res.add_msg('No se puede modificar la fecha de un viaje que ya tiene pagos o está completado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    fecha_viaje = params[:fecha_viaje].presence
    begin
      fecha_viaje = Time.zone.parse(fecha_viaje.to_s) if fecha_viaje.present?
    rescue ArgumentError, TypeError
      fecha_viaje = nil
    end

    if fecha_viaje.nil?
      res.add_msg('La fecha del viaje es obligatoria y debe ser válida.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    begin
      CabeceraFactura.transaction do
        factura.with_lock do
          unless factura.is_viaje && factura.movimientos_viaje.exists?
            res.add_msg('La factura no tiene un viaje asignado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          if factura.fecha_completada.present? || factura.verificateFacturaHasPagos.get_data
            res.add_msg('No se puede modificar la fecha de un viaje que ya tiene pagos o está completado.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          unless validar_fecha_viaje_minima(res, fecha_viaje, factura.fecha_viaje)
            raise ActiveRecord::Rollback
          end

          factura.update!(fecha_viaje: fecha_viaje)
        end
      end

      if res.status_valid
        res.set_data(factura.reload, { all: true, movimientos_viaje: true })
        res.add_msg('Fecha del viaje actualizada correctamente.')
      end
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

  def self.transferir_viaje(params)
    res = Response.new
    factura_origen = CabeceraFactura.find_by_id(params[:id])
    factura_destino_id = params[:factura_destino_id].presence || params[:target_id].presence
    factura_destino = CabeceraFactura.find_by_id(factura_destino_id)

    unless factura_origen
      res.add_msg('La factura origen no existe.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
      return res
    end

    unless factura_destino
      res.add_msg('La factura destino no existe.')
      res.set_status(HTTP_STATUS_CODE[:not_found])
      return res
    end

    if factura_origen.id == factura_destino.id
      res.add_msg('La factura destino debe ser diferente a la factura origen.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    unless factura_origen.is_viaje && factura_origen.movimientos_viaje.exists?
      res.add_msg('La factura origen no tiene un viaje asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if factura_origen.fecha_completada.present?
      res.add_msg('No se puede transferir un viaje que ya está completado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    unless factura_destino.estado && factura_destino.numero_comprobante.present? && factura_destino.fecha_completada.blank? && !factura_destino.is_viaje && !factura_destino.movimientos_viaje.exists?
      res.add_msg('La factura destino debe estar activa, realizada, pendiente y no tener un viaje asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    unless factura_destino.cliente_id.present?
      res.add_msg('La factura destino debe tener un cliente asignado.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if factura_destino.verificateFacturaHasPagos.get_data
      res.add_msg('La factura destino ya tiene pagos y no puede recibir el viaje.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    editar_datos_viaje = params[:fecha_viaje].present? || params[:movimientos_viaje].present?
    fecha_viaje = factura_origen.fecha_viaje
    movimientos_nuevos = nil

    if editar_datos_viaje
      if params[:fecha_viaje].present?
        begin
          fecha_viaje = Time.zone.parse(params[:fecha_viaje].to_s)
        rescue ArgumentError, TypeError
          fecha_viaje = nil
        end

        if fecha_viaje.nil?
          res.add_msg('La fecha del viaje no es válida.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      end

      if params[:movimientos_viaje].present?
        movimientos_nuevos = Array(params[:movimientos_viaje]).map do |movimiento|
          {
            vehiculo_id: movimiento[:vehiculo_id].presence || movimiento['vehiculo_id'].presence,
            user_id: movimiento[:user_id].presence || movimiento['user_id'].presence || movimiento[:chofer_id].presence || movimiento['chofer_id'].presence,
          }
        end

        if movimientos_nuevos.empty? || movimientos_nuevos.any? { |movimiento| movimiento[:vehiculo_id].blank? || movimiento[:user_id].blank? }
          res.add_msg('Debe seleccionar al menos un camión y un chofer para cada camión.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end

        vehiculo_ids = movimientos_nuevos.map { |movimiento| movimiento[:vehiculo_id].to_i }
        if vehiculo_ids.uniq.length != vehiculo_ids.length
          res.add_msg('No se puede asignar el mismo camión más de una vez.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end

        vehiculos = Vehiculo.where(id: vehiculo_ids, estado: true).index_by(&:id)
        if vehiculos.length != vehiculo_ids.length
          res.add_msg('Uno o más camiones no existen o están inactivos.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end

        chofer_ids = movimientos_nuevos.map { |movimiento| movimiento[:user_id].to_i }.uniq
        chofer_ids_con_rol = User.joins(:roles).where(id: chofer_ids, estado: true, roles: { key: 'chofer' }).pluck(:id).uniq
        choferes = User.where(id: chofer_ids_con_rol, estado: true).index_by(&:id)
        if choferes.length != chofer_ids.length
          res.add_msg('Uno o más choferes no existen, están inactivos o no tienen el rol de chofer.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      end
    end

    begin
      CabeceraFactura.transaction do
        facturas_bloqueadas = CabeceraFactura.where(id: [factura_origen.id, factura_destino.id].sort).lock.to_a.index_by(&:id)
        origen = facturas_bloqueadas.fetch(factura_origen.id)
        destino = facturas_bloqueadas.fetch(factura_destino.id)

        unless origen.is_viaje && origen.movimientos_viaje.exists?
          res.add_msg('La factura origen no tiene un viaje asignado.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        if origen.fecha_completada.present?
          res.add_msg('No se puede transferir un viaje que ya está completado.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        cliente_destino_activo = destino.cliente_id.present? && Cliente.where(id: destino.cliente_id, estado: true).exists?
        unless destino.estado && destino.numero_comprobante.present? && destino.fecha_completada.blank? && !destino.is_viaje && !destino.movimientos_viaje.exists? && cliente_destino_activo && !destino.verificateFacturaHasPagos.get_data
          res.add_msg('La factura destino debe estar activa, realizada, pendiente, tener cliente y no tener un viaje asignado ni pagos.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end

        unless validar_fecha_viaje_minima(res, fecha_viaje, origen.fecha_viaje)
          raise ActiveRecord::Rollback
        end

        movimientos = origen.movimientos_viaje.to_a

        if movimientos_nuevos
          vehiculos_anterior_ids = movimientos.map(&:vehiculo_id).compact.map(&:to_i)
          vehiculos_nuevos_ids = movimientos_nuevos.map { |movimiento| movimiento[:vehiculo_id].to_i }
          vehiculos_bloqueados = Vehiculo.where(id: (vehiculos_anterior_ids + vehiculos_nuevos_ids).uniq.sort).lock.index_by(&:id)
          unless vehiculos_nuevos_ids.all? { |id| vehiculos_bloqueados[id]&.estado }
            res.add_msg('Uno o más camiones fueron desactivados y ya no pueden asignarse.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          chofer_ids_nuevos = movimientos_nuevos.map { |movimiento| movimiento[:user_id].to_i }.uniq
          choferes_validos = User.joins(:roles).where(id: chofer_ids_nuevos, estado: true, roles: { key: 'chofer' }).pluck(:id).uniq
          unless choferes_validos.length == chofer_ids_nuevos.length
            res.add_msg('Uno o más choferes fueron desactivados o perdieron el rol de chofer.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            raise ActiveRecord::Rollback
          end

          movimientos.each(&:destroy!)

          movimientos_nuevos.each do |movimiento|
            vehiculo = vehiculos_bloqueados.fetch(movimiento[:vehiculo_id].to_i)
            chofer = choferes.fetch(movimiento[:user_id].to_i)
            MovimientoViaje.create!(cabecera_factura: destino, vehiculo: vehiculo, user: chofer)
          end
        else
          movimientos.each { |movimiento| movimiento.update!(cabecera_factura: destino) }
        end

        origen.update!(is_viaje: false, fecha_viaje: nil)
        destino.update!(is_viaje: true, fecha_viaje: fecha_viaje)
      end

      res.set_data(factura_destino.reload, { all: true, movimientos_viaje: true })
      res.add_msg('Viaje transferido correctamente.')
    rescue ActiveRecord::RecordInvalid => error
      res.add_msgs(error.record.errors.full_messages)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue KeyError
      res.add_msg('No se pudo encontrar una de las facturas durante la transferencia.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

  # ====================================================================================================
  def disponible_para_recibo?
    return false unless estado
    return false if dgii_fiscal_status == 'rejected'

    # A replacement still depends on DGII and may restore its original invoice.
    !document_reference_as_referenced || !dgii_send_job ||
      %w[accepted accepted_conditional].include?(dgii_fiscal_status)
  end

  def self.payFactura(factura_id, recibo, is_pago_total = false, for_receipt: false)
    res               = Response.new
    CabeceraFactura.transaction do
      factura_a_pagar = CabeceraFactura.lock.find_by(id: factura_id)
      if Contabilidad::ConversionInformativa.origen_protegido?(factura_id)
        res.add_msg('El documento informativo ya fue convertido y no admite pagos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end
      if ReemplazoFiscalElectronico.where(factura_origen_id: factura_id, estado: 'pendiente').exists? ||
          ReemplazoFiscalElectronico.exists?(factura_fiscal_id: factura_id)
        res.add_msg('La factura tiene un reemplazo pendiente o es un espejo fiscal sin saldo propio.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end
      if factura_a_pagar.nil? || (for_receipt && !factura_a_pagar.disponible_para_recibo?)
        res.add_msg('La factura ya no está disponible para recibir pagos.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end
      if factura_a_pagar.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
        res.add_msg('Esta factura requiere un pago contable con CxP histórica desde recepción.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        raise ActiveRecord::Rollback
      end
      if factura_a_pagar.es_apertura_auxiliar?
        monto = BigDecimal(recibo['deposito'].to_s).round(6)
        newBalance = factura_a_pagar.balance.to_d.round(6) - monto
        unless monto.positive? && newBalance >= 0
          res.add_msg('El cobro supera el saldo de apertura o no es válido.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          raise ActiveRecord::Rollback
        end
        is_pago_total = newBalance.zero?
      else
        deposito = DetalleRecibo.monto_decimal(recibo['deposito']) || BigDecimal('0')
        balance_actual = BigDecimal((factura_a_pagar.balance || 0).to_s)
        newBalance = (balance_actual - deposito).round(2)
        is_pago_total = is_pago_total ? is_pago_total : newBalance < 1 || deposito == balance_actual
      end

      factura_a_pagar.balance             = factura_a_pagar.es_apertura_auxiliar? ? newBalance : (newBalance >= 1 ? newBalance : 0)
      factura_a_pagar.pagada              = true           if is_pago_total
      factura_a_pagar.fecha_completada    = DateTime.now   if is_pago_total

      if factura_a_pagar.es_apertura_auxiliar?
        factura_a_pagar.actualizar_saldo_apertura_auxiliar!(balance: [newBalance, 0].max, pagada: !!is_pago_total,
          fecha_completada: is_pago_total ? DateTime.now : nil)
      elsif !factura_a_pagar.save!
        res.add_msgs(factura_a_pagar.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback if !factura_a_pagar.errors.empty? || !res.status_valid
    end

    return res
  end


  # =====================================================================================================================
  def self.delete_documento_idempotente(params)
    res = Response.new
    begin
      idempotency_key = Inventario::Idempotency.key_from(params)
      id_values = params[:id].presence || params[:ids].presence
      ids = id_values.to_s.split(',').map(&:strip).reject(&:blank?)
      raise Inventario::Idempotency::Error, 'Debe enviar una sola factura por solicitud.' unless ids.length == 1 && ids.first.match?(/\A\d+\z/)
      factura_id = ids.first.to_i
      fingerprint = Inventario::Idempotency.fingerprint(
        Inventario::Idempotency.payload_from(params).merge('actor_id' => get_current_user[:id], 'record_id' => factura_id)
      )

      CabeceraFactura.transaction do
        Inventario::Ledger.lock!
        if (request = Inventario::Idempotency.find_request!(
          entity_type: 'cabecera_factura', action: 'cancel', key: idempotency_key, fingerprint: fingerprint
        ))
          res = Response.new(nil, HTTP_STATUS_CODE[:ok], request.response_payload)
          res.add_msg('Solicitud ya procesada; se devolvió la respuesta original.')
          next
        end

        factura = CabeceraFactura.lock.find_by(id: factura_id)
        raise Inventario::CompraValorizada::Error, 'No se encontró la factura solicitada.' unless factura
        raise Inventario::CompraValorizada::Error, 'Esta acción idempotente solo está habilitada para facturas de compra.' unless factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
        if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
          raise Inventario::CompraValorizada::Error, 'La factura proviene de recepción. Use la reversa contable específica.'
        end

        if MovimientoInventarioValorizado.exists?(origen_type: 'CabeceraFactura', origen_id: factura.id)
          key_token = Digest::SHA256.hexdigest(idempotency_key)[0, 24]
          Inventario::CompraValorizada.anular!(
            factura: factura,
            fecha_efectiva: Date.current,
            request_key: key_token
          )
          response_data = { success: [factura.as_json], error: [] }.with_indifferent_access
        else
          legacy_response = delete_documentos({ ids: factura.id.to_s, tipo: 'delete' })
          legacy_data = legacy_response.get_data || {}
          if legacy_data[:error].present? || legacy_data['error'].present?
            messages = Array(legacy_data[:error] || legacy_data['error']).flat_map do |documento|
              documento.respond_to?(:errors) ? documento.errors.full_messages : []
            end
            raise Inventario::CompraValorizada::Error, messages.join(' ').presence || 'No se pudo eliminar la factura de compra.'
          end
          response_data = {
            success: Array(legacy_data[:success] || legacy_data['success']).map { |documento| documento.respond_to?(:as_json) ? documento.as_json : documento },
            error: []
          }.with_indifferent_access
        end

        res.set_data(response_data)
        Inventario::Idempotency.store_request!(
          entity_type: 'cabecera_factura',
          action: 'cancel',
          key: idempotency_key,
          fingerprint: fingerprint,
          record_id: factura_id,
          actor_id: get_current_user[:id],
          response_payload: res.get_data
        )
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Inventario::CompraValorizada::Error => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.set_data({ success: [], error: [{ id: params[:id] || params[:ids], errors: [error.message] }] })
    rescue ActiveRecord::RecordNotUnique
      res.add_msg('La clave de idempotencia ya fue utilizada; reintente con la misma solicitud.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.set_data({ success: [], error: [{ id: params[:id] || params[:ids], errors: res.get_msgs }] })
    rescue ActiveRecord::RecordInvalid => error
      message = error.record.errors.full_messages.to_sentence.presence || 'No se pudo completar la anulación de la factura.'
      res.add_msg(message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.set_data({ success: [], error: [{ id: params[:id] || params[:ids], errors: [message] }] })
    end
    res
  end

  # =====================================================================================================================
  def self.delete_documentos(params)
    res = Response.new
    action = params[:tipo].to_s
    unless %w[anular delete].include?(action)
      return set_error_response(res, 'Tipo de anulación no válido.')
    end

    ids = params[:ids].to_s.split(',').map(&:to_i).reject(&:zero?).uniq
    result = { success: [], error: [] }

    CabeceraFactura.where(id: ids).find_each do |documento|
      error_messages = []
      success = false

      CabeceraFactura.transaction do
        Inventario::Ledger.lock!
        Cliente.lock.find_by(id: documento.cliente_id) if documento.cliente_id
        documento.reload(lock: true)

        pending_job = documento.dgii_send_job
        fiscal_reference = action == 'delete' &&
          (documento.document_reference_as_origin.present? || documento.document_reference_as_referenced.present?)
        pending_notes = documento.facturas_aplicadas.joins(:nota)
          .where(notas: { dgii_send_status: DgiiSendJob::BLOCKING_STATUSES }).exists?
        action_allowed = case action
        when 'anular'
          documento.tipo == 'pre_venta'
        when 'delete'
          %w[compra cotizacion].include?(documento.tipo.to_s.downcase)
        else
          false
        end

        if Contabilidad::ConversionInformativa.protegido?(documento.id)
          error_messages << 'El documento conserva una conversión informativa y no se puede eliminar ni anular.'
        elsif !documento.estado
          error_messages << 'El documento ya está anulado.'
        elsif documento.es_apertura_auxiliar?
          error_messages << 'Los documentos de apertura no se anulan ni eliminan; revierta su liquidación cuando corresponda.'
        elsif !action_allowed
          error_messages << 'La acción no está permitida para este tipo de documento.'
        elsif fiscal_reference || pending_notes ||
            (pending_job && (DgiiSendJob::BLOCKING_STATUSES.include?(pending_job.status) || action == 'delete'))
          error_messages << 'El documento tiene una operación o referencia DGII pendiente y no se puede anular ni eliminar.'
        elsif documento.tiene_asiento_automatico_procesado?
          error_messages << MENSAJE_BLOQUEO_ASIENTO_PROCESADO
        elsif documento.tiene_asignaciones_despachos_independientes?
          error_messages << 'La factura conserva asignaciones de despachos independientes; no se puede anular ni eliminar sin una reversa contable y física segura.'
        elsif %w[anular delete].include?(action) && documento.tipo.to_s.downcase == 'venta'
          error_messages << 'Las facturas de venta solo se pueden anular mediante una nota de crédito por el valor total de la factura.'
        elsif action == 'delete' && !documento.estado
          error_messages << 'No se puede borrar físicamente un documento anulado; conserve el historial de inventario y su reversa.'
        elsif documento.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
            MovimientoInventarioValorizado.exists?(origen_type: 'CabeceraFactura', origen_id: documento.id)
          error_messages << 'La compra tiene movimientos valorizados. Use POST /cabecera_facturas/custom/delete con idempotency_key para solicitar una anulación compensatoria.'
        elsif documento.tiene_conduces_activos? || (action == 'delete' && documento.tiene_conduces_relacionados?)
          error_messages << 'La factura tiene conduces relacionados; anule primero los conduces activos y conserve su historial.'
        else
          if ((documento.tipo != TiposFacturasDescripcion.cotizacion &&
               documento.tipo != TiposFacturasDescripcion.compra.downcase && documento.condicion == 'Crédito') || documento.is_viaje)
            balance = Cliente.calculate_balance_cliente(documento.cliente_id, documento.total_factura, '-')
            error_messages.concat(balance.get_msgs.to_a) unless balance.status_valid
          end

          if error_messages.empty? && documento.tipo != TiposFacturasDescripcion.cotizacion
            preserve_details = action == 'anular' && documento.tiene_conduces_relacionados?
            details = DetalleFactura.proceso_borrar_detalles(documento, preservar_detalles: preserve_details)
            error_messages.concat(details.get_msgs.to_a) unless details.status_valid
          end

          if error_messages.empty?
            if action == 'anular'
              if documento.is_viaje
                documento.movimientos_viaje.to_a.each(&:destroy!)
                documento.is_viaje = false
                documento.fecha_viaje = nil
              end
              documento.update!(estado: false)
            else
              documento.destroy!
            end
            success = true
          else
            raise ActiveRecord::Rollback
          end
        end
        raise ActiveRecord::Rollback unless success
      end

      if success
        result[:success] << documento
      else
        error_messages.each { |message| documento.errors.add(:base, message) }
        result[:error] << documento
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed => error
      documento.errors.add(:base, error.message)
      result[:error] << documento
    end

    res.set_data(result)
    res
  end

  # ---------------------------------------------------------------------------------------------------------------------
  def procesos_delete(data)

  end

  # =====================================================================================================================

  def get_total_modificado_por_notas(tipo, excluding_nota_id: nil, absolute: false)
    aplicaciones_en_notas = FacturaAplicada.where(cabecera_factura_id: self.id)
      .joins(:nota).where(notas: { estado: true })
    aplicaciones_en_notas = aplicaciones_en_notas.where.not(notas: { id: excluding_nota_id }) if excluding_nota_id.present?
    total_modificado = BigDecimal('0')

    aplicaciones_en_notas.each do | fact_aplicada |
      tipo_nota = fact_aplicada.tipo_nota

      if tipo_nota == tipo
        importe = BigDecimal(fact_aplicada.total.to_s)
        total_modificado += absolute ? importe.abs : importe
      end

    end

    return total_modificado
  end

  # =====================================================================================================================
  # Debe llamarse dentro de una transacción: re-lee el balance bajo lock (FOR UPDATE) y rechaza capital > balance.
  def self.calculateNextBalanceFactura(id, monto_recibido)
    res = Response.new

    factura = CabeceraFactura.lock.find_by(id: id)
    unless factura&.disponible_para_recibo?
      return set_error_response(res, 'La factura ya no está disponible para recibir pagos.')
    end

    deposito = DetalleRecibo.monto_decimal(monto_recibido)
    return set_error_response(res, 'El depósito del recibo debe ser un número válido.') if deposito.nil?
    return set_error_response(res, 'El depósito del recibo no puede ser negativo.') if deposito.negative?

    balance = BigDecimal((factura.balance || 0).to_s)
    if deposito > balance
      return set_error_response(res, "El depósito (#{format('%.2f', deposito)}) es mayor que el balance pendiente de la factura (#{format('%.2f', balance)}).")
    end

    res.set_data({ :balance => (balance - deposito).round(2).to_f, :balance_anterior => factura.balance, :devolucion => 0, :factura => factura })

    return res
  end

  # =====================================================================================================================
  # balance (+|-) |monto| en BigDecimal exacto; half-up a 2 decimales solo al final. Sin Float ni eval.
  def self.aplicar_monto_a_balance(balance, monto, operador)
    actual = BigDecimal((balance || 0).to_s)
    delta  = BigDecimal((monto || 0).to_s).abs
    (operador == '-' ? actual - delta : actual + delta).round(2, BigDecimal::ROUND_HALF_UP).to_f
  end

  def self.agregar_nota_a_cabecera_factura(factura_aplicada, nota)
    res                 = Response.new
    factura             = CabeceraFactura.find_by_id(factura_aplicada[:cabecera_factura_id])
    return set_error_response(res, 'El documento de apertura no admite notas de factura.') if factura&.es_apertura_auxiliar?
    dias_de_creada      = (DateTime.now - Date.parse(factura.fecha_equivalente.to_s)).to_i
    operador            = nota.tipo_nota == TiposNotas.credito ? '-' : '+'

    factura.balance      = aplicar_monto_a_balance(factura.balance, factura_aplicada[:total], operador) if !factura.is_contado || ( factura.is_viaje && !factura.pagada )
    if factura.tipo.to_s.downcase == 'venta'
      if nota.tipo_nota == TiposNotas.credito
        unless nota.serie == SerieFactura.electronica
          factura.estado = self.estado_venta_tras_creditos(factura, nota)
        end
      end
    else
      total_en_favor_factura = factura.total_factura.to_d + factura.get_total_modificado_por_notas(TiposNotas.debito).to_d
      total_en_favor_factura -= factura.itbis.to_d if dias_de_creada >= 30
      total_en_contra_factura = factura.get_total_modificado_por_notas(TiposNotas.credito).to_d
      factura.estado = false if (total_en_favor_factura - total_en_contra_factura) < 1
    end
    factura.tiene_nota   = true

    unless factura.save!
      res.add_msgs(factura.errors.to_a)
      res.add_msg('Error agregando nota a la factura')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  def self.estado_venta_tras_creditos(factura, nota)
    creditos_previos = factura.get_total_modificado_por_notas(
      TiposNotas.credito,
      excluding_nota_id: nota.id,
      absolute: true
    )
    creditos_nota_actual = nota.facturas_aplicadas.where(cabecera_factura_id: factura.id)
      .pluck(:total).sum { |total| BigDecimal(total.to_s).abs }
    centavos_monto_factura(creditos_previos + creditos_nota_actual) < centavos_monto_factura(factura.total_factura)
  end

  private_class_method def self.centavos_monto_factura(value)
    amount = BigDecimal(value.to_s)
    raise ArgumentError, 'El total a comparar debe ser un importe decimal finito.' unless amount.finite?

    (amount * 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
  rescue ArgumentError, TypeError, FloatDomainError
    raise ArgumentError, 'El total a comparar no es un importe decimal válido.'
  end

  # =====================================================================================================================
  def retirar_nota_a_cabecera_factura(factura_aplicada)
    res               = Response.new
    operador          = factura_aplicada.tipo_nota == TiposNotas.credito ? '+' : '-'

    self.balance      = CabeceraFactura.aplicar_monto_a_balance(self.balance, factura_aplicada[:total], operador) if !self.is_contado || (self.is_viaje && !self.pagada)
    self.estado       = true
    self.tiene_nota   = self.facturas_aplicadas.any? { |factura_ap| factura_ap.id != factura_aplicada.id && factura_ap.nota.estado }

    unless self.save!
      res.add_msgs(self.errors.to_a)
      res.add_msg('Error removiendo nota de la factura')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end


    factura_aplicada.detalles_facturas_notas.each do | detalle_nota |


      result_revert_detalle = detalle_nota.procesos_remover_detalles_facturas_notas

      return result_revert_detalle unless result_revert_detalle.status_valid
    end

    return res
  end

  # =====================================================================================================================

  def equivalent_serie
    self.serie == SerieFactura.normal ? SerieFactura.electronica : SerieFactura.normal
  end

  # =====================================================================================================================

  def equivalent_tipo_factura
    key              = self.tipo_factura.key
    TipoFactura.find_by(:serie => SerieFactura.electronica, :key => key)
  end

  # =====================================================================================================================

  def self.encf_remplace(current_factura)
    return Response.new(nil, HTTP_STATUS_CODE[:conflict], nil, ['El documento de apertura no admite reemplazo fiscal.']) if current_factura.es_apertura_auxiliar?
    return Response.new(nil, HTTP_STATUS_CODE[:bad_request], nil, ['Solo se pueden reemplazar facturas de venta']) if current_factura.tipo != 'venta'
    return Response.new(nil, HTTP_STATUS_CODE[:conflict], nil, ['El reemplazo electrónico requiere una política aprobada de reconocimiento y reversa fiscal.']) if system_has_contabilidad == true

    res = Response.new
    DgiiServiceStatusPoller.refresh_snapshot if dgii_microservice_enabled?
    dgii_creation_context.clear

    CabeceraFactura.transaction do
      ActiveRecord::Base.connection.execute('SELECT pg_advisory_xact_lock(874310237)')
      current_factura.reload(lock: true)
      if current_factura.tiene_asiento_automatico_procesado? || current_factura.es_apertura_auxiliar?
        res = set_error_response(res, 'La factura tiene historial contable. Corríjala mediante una nota de crédito autorizada; no se puede reemplazar su comprobante.')
        raise ActiveRecord::Rollback
      end
      unless current_factura.estado && current_factura.serie == SerieFactura.normal &&
          !current_factura.is_external && !current_factura.is_ncf_modificado
        res = set_error_response(res, 'Solo se pueden reemplazar facturas normales, activas y sin un reemplazo vigente.')
        raise ActiveRecord::Rollback
      end

      if current_factura.detalle_recibos.exists? || current_factura.facturas_aplicadas.joins(:nota).where(notas: { estado: true }).exists?
        res = set_error_response(res, 'La factura tiene recibos o notas aplicadas. No se puede reemplazar su comprobante desde esta opción.')
        raise ActiveRecord::Rollback
      end

      setup_encf_remplace_vars(current_factura)
      unless dgii_creation_context[:tipo_de_documento] && dgii_creation_context[:tipo_de_factura]
        res = set_error_response(res, 'No se encontró un tipo de factura electrónica equivalente.')
        raise ActiveRecord::Rollback
      end
      res = ejecutar_encf_remplace(current_factura, current_factura.tipo_factura.descripcion)
      raise ActiveRecord::Rollback unless res.status_valid
    end

    if res.status_valid && (job_id = dgii_creation_context[:dgii_send_job_id])
      DgiiSendWorker.process_direct_initial_job!(job_id) if dgii_creation_context[:dgii_route] == :direct
      replacement = DgiiSendJob.find(job_id).document
      res.set_data(replacement, { all: true, movimientos_viaje: true, dgii_send_job_id: true, dgii_print_mode: true })
    end
    res
  ensure
    dgii_creation_context.clear
  end

  def self.setup_replacement_context_for_accounting!(factura)
    dgii_creation_context.clear
    setup_encf_remplace_vars(factura)
  end

  private_class_method def self.setup_encf_remplace_vars(current_factura)
    dgii_creation_context[:is_electronica]                  = true
    dgii_creation_context[:tipo_de_factura]                 = current_factura.equivalent_tipo_factura
    dgii_creation_context[:increment_secuencia_comprobante] = false

    key_target       = current_factura.is_contado ? TiposFacturasKey.venta_contado : TiposFacturasKey.venta_credito
    dgii_creation_context[:tipo_de_documento] = TipoFactura.find_by(key: key_target, serie: SerieFactura.electronica)
  end

  private_class_method def self.ejecutar_encf_remplace(current_factura, tipo_factura_descripcion_origin)
    res = Response.new

    # Obtener secuencias
    params_for_secuencias = {
      tipo:            current_factura.tipo,
      tipo_factura_id: dgii_creation_context[:tipo_de_factura].id,
      serie:           SerieFactura.electronica,
      FACTURA_DE:      dgii_creation_context[:tipo_de_documento].id
    }

    res_secuencias = CabeceraFactura.find_secuencias(params_for_secuencias)
    return res_secuencias unless res_secuencias.status_valid

    data_secuencias = res_secuencias.get_data

    # Crear nueva factura
    nueva_factura = build_factura_remplazo(current_factura, data_secuencias, params_for_secuencias)
    return set_error_response(res, nueva_factura.errors.to_a) unless nueva_factura.errors.empty?

    # Guardar nueva factura
    nueva_factura.estado = true
    return set_error_response(res, nueva_factura.errors.to_a) unless nueva_factura.save!

    # Desactivar factura original
    current_factura.estado          = false
    current_factura.is_ncf_modificado = true
    return set_error_response(res, current_factura.errors.to_a) unless current_factura.save!

    # The immutable payload must already include the original NCF reference.
    res_reference = DocumentReference.create_reference(current_factura, nueva_factura)
    return set_error_response(res, res_reference.get_msgs.to_a) unless res_reference.status_valid
    nueva_factura.reload

    pagos = current_factura.metodos_de_pago.map { |pago| { forma_pago: pago.forma_pago, monto: pago.monto } }
    MetodoDePago.reemplazar!(nueva_factura, pagos) if pagos.any?

    res_dgii = procesar_dgii(nueva_factura, data_secuencias)
    return set_error_response(res, res_dgii.get_msgs.to_a) unless res_dgii.status_valid

    if !dgii_creation_context[:dgii_send_job_id]
      current_factura.movimientos_viaje.find_each { |movimiento| movimiento.update!(cabecera_factura: nueva_factura) }
    end

    # Actualizar secuencias
    res_update_secuencias = CabeceraFactura.update_secuencias(data_secuencias)
    return set_error_response(res, res_update_secuencias.get_msgs.to_a) unless res_update_secuencias.status_valid

    # Respuesta exitosa
    res.set_data(nueva_factura, { all: true, movimientos_viaje: true })
    if dgii_creation_context[:dgii_send_job_id]
      res.add_msg('El reemplazo quedó registrado para validación de DGII.')
    else
      res.add_msg("#{tipo_factura_descripcion_origin} reemplazada correctamente.")
    end
    res
  end

  private_class_method def self.build_factura_remplazo(current_factura, data_secuencias, params_for_secuencias)
    nueva_factura = CabeceraFactura.new
    nueva_factura.assign_attributes(current_factura.attributes.except('id', 'identificador', 'created_at', 'updated_at'))

    # Asignar nuevos valores
    nueva_factura.serie              = SerieFactura.electronica
    nueva_factura.tipo_factura_id    = dgii_creation_context[:tipo_de_factura].id
    nueva_factura.numero_comprobante = data_secuencias[:numero_comprobante]
    nueva_factura.numero_factura     = data_secuencias[:numero_factura]
    nueva_factura.fecha_valida       = current_factura.fecha_valida.present? ? data_secuencias[:actual_paquete_comprobante]&.fecha_valida : nil

    # Duplicar dependencias
    nueva_factura.detalle_facturas  = duplicar_detalles(current_factura.detalle_facturas)

    nueva_factura.otras_validaciones(params_for_secuencias, dgii_creation_context[:tipo_de_factura])
    nueva_factura
  end

  private_class_method def self.duplicar_detalles(detalles)
    detalles.map do |detalle|
      nuevo = DetalleFactura.new
      nuevo.assign_attributes(detalle.attributes.except('id', 'cabecera_factura_id', 'created_at', 'updated_at'))
      nuevo
    end
  end

  # =====================================================================================================================
  def ncf_modificado
    return nil if self.document_reference_as_referenced.nil? || !self.document_reference_as_referenced.present?

    self.document_reference_as_referenced.document_origin.numero_comprobante
  end
  # =====================================================================================================================
end
