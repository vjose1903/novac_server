require 'test_helper'
require 'minitest/mock'

class CuentasCobrarFxTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    uid = SecureRandom.uuid
    @actor = User.create!(
      uid: uid, provider: 'email', email: "cxc-fx-#{uid}@example.test", usuario: "cxc-fx-#{uid}",
      nombre: 'CxC', apellido: 'FX', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    monedas_funcionales = Divisa.where(estado: true, is_principal: true).limit(2).to_a
    raise 'El fixture CxC FX requiere como máximo una moneda funcional activa previa.' if monedas_funcionales.length > 1
    @moneda_funcional = monedas_funcionales.first || insert_test_row(Divisa,
      nombre: "DOP CxC #{uid}", simbolo: 'RD$', code: "DOP#{uid.first(6).upcase}",
      estado: true, is_principal: true, current_tasa: 1)
    @divisa = insert_test_row(Divisa,
      nombre: "USD CxC #{uid}", simbolo: 'US$', code: "USD#{uid.first(6).upcase}", estado: true,
      is_principal: false)
    @cliente = insert_test_row(Cliente,
      nombre: "Cliente CxC FX #{uid.first(6)}", apellido: 'Test', telefono: '0000000000',
      direccion: 'Dirección de prueba', sexo: 'i', limite_credito: 30, maximo_credito: 100_000,
      vendedor_id: @actor.id, estado: true, balance: 0)
    @period = insert_test_row(PeriodoFiscal,
      fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true)
    insert_test_row(DetallePeriodoFiscal,
      periodo_fiscal_id: @period.id, enero: true, febrero: true, marzo: true, abril: true,
      mayo: true, junio: true, julio: true, agosto: true, septiembre: true,
      octubre: true, noviembre: true, diciembre: true)
    @tipo_venta = tipo_factura!(TiposFacturasKey.venta_credito, TiposFacturasDescripcion.venta_credito)
    @tipo_recibo = tipo_factura!(TiposFacturasKey.recibo_ingreso, TiposFacturasDescripcion.recibo_ingreso)
    preparar_paquete_ncf_venta!
    @article_type = insert_test_row(TipoArticulo,
      descripcion: "Servicio CxC FX #{uid.first(6)}", tipo: TipoArticuloType.servicio)
    @article = insert_test_row(Articulo,
      tipo_articulo_id: @article_type.id, nombre: "Servicio CxC FX #{uid.first(6)}", estado: true,
      existencia: 0, costo_principal: 0, precio_principal: 100, medida: 'Unidad', vendido_en: 'Unidad')
    preparar_cuentas_y_politica!
    preparar_plantillas!
  end

  test 'gate off bloquea venta y recibo FX sin persistencia parcial' do
    gates = Contabilidad::FeatureGateMonedaExtranjera
    skip 'Uno o más gates de venta/recibo/subledger CxC FX están habilitados en este entorno.' if
      gates::VENTAS_FX_HABILITADAS || gates::PARTIDAS_CXC_FACTURAS_FX_HABILITADAS ||
      gates::RECIBOS_FX_HABILITADOS || gates::PARTIDAS_CXC_COBROS_FX_HABILITADAS

    request_key = SecureRandom.uuid
    facturas_antes = CabeceraFactura.count
    postings_venta_antes = ContabilizacionAutomatica.where(evento_key: 'factura_venta_credito').count
    partidas_venta_antes = PartidaCuentaCobrarDivisa.where(evento: 'factura').count
    venta_response = with_actor do
      CabeceraFactura.create_factura(venta_params(request_key), true)
    end
    refute venta_response.status_valid
    assert_equal facturas_antes, CabeceraFactura.count
    assert_not Inventario::IdempotencyRequest.exists?(entity_type: 'cabecera_factura', action: 'create', idempotency_key: request_key)
    assert_equal postings_venta_antes, ContabilizacionAutomatica.where(evento_key: 'factura_venta_credito').count
    assert_equal partidas_venta_antes, PartidaCuentaCobrarDivisa.where(evento: 'factura').count

    invoice = insert_test_row(CabeceraFactura,
      tipo_factura_id: @tipo_venta.id, user_id: @actor.id, cliente_id: @cliente.id,
      numero_factura: 970_000 + rand(10_000), numero_comprobante: "GATE-CXC-#{SecureRandom.hex(4)}",
      condicion: 'Crédito', estado: true, tipo: 'venta', divisa_id: @divisa.id,
      fecha_equivalente: Time.zone.parse('2026-12-10 12:00:00'), total_factura: 100, balance: 100,
      created_at: Time.current, updated_at: Time.current)
    recibos_antes = RecibosIngreso.count
    partidas_antes = PartidaCuentaCobrarDivisa.count
    postings_recibo_antes = ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    response = with_actor do
      with_open_period do
        RecibosIngreso.create_update_recibo(recibo_params(invoice, importe: 20), true)
      end
    end
    refute response.status_valid
    assert_equal recibos_antes, RecibosIngreso.count
    assert_equal partidas_antes, PartidaCuentaCobrarDivisa.count
    assert_equal postings_recibo_antes, ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('0'), @cliente.reload.balance.to_d
  end

  test 'el resolver de tasa FX consulta el modelo global de configuracion' do
    snapshot = Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.resolver!(
      divisa: @divisa, fecha: Date.new(2026, 12, 10), tasa_manual: '58'
    )

    assert_equal @fx_configuration.id, snapshot[:configuracion_moneda_extranjera_id]
    assert_equal @fx_configuration.version, snapshot[:configuracion_moneda_extranjera_version]
  end

  test 'venta FX a crédito, cobro y reversa mantienen CxC GL, subledger y saldo de cliente' do
    gates = Contabilidad::FeatureGateMonedaExtranjera
    skip 'El piloto requiere gates de venta FX y recibo/subledger CxC habilitados por QA.' unless
      gates::VENTAS_FX_HABILITADAS && gates::PARTIDAS_CXC_FACTURAS_FX_HABILITADAS &&
      gates::RECIBOS_FX_HABILITADOS && gates::PARTIDAS_CXC_COBROS_FX_HABILITADAS

    verificar_snapshot_tasa_venta_fixture!
    params = venta_params(SecureRandom.uuid)
    venta, replay = with_actor do
      with_open_period do
        [CabeceraFactura.create_factura(params, true), CabeceraFactura.create_factura(params, true)]
      end
    end
    assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
    assert replay.status_valid, replay.get_msgs.to_a.join(' | ')
    request = Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create',
      idempotency_key: params[:idempotency_key])
    invoice = CabeceraFactura.find(request.record_id)
    detail = invoice.detalle_facturas.sole
    assert_equal BigDecimal('100'), invoice.total_divisa_decimal
    assert_equal BigDecimal('5800'), invoice.total_funcional_decimal
    assert_equal BigDecimal('100'), detail.total_divisa_decimal
    assert_equal BigDecimal('5800'), detail.total_funcional_decimal
    source_line = DetalleAsientoContable.joins(cabeza_asiento_contable: :contabilizacion_automatica)
      .find_by!(contabilizaciones_automaticas: { evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: invoice.id, estado: 'procesada' }, rol_contable: 'cuenta_por_cobrar')
    source = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'factura')
    assert_equal BigDecimal('5800'), source_line.valor_debito.to_d
    assert_equal BigDecimal('0'), source_line.valor_credito.to_d
    assert_equal source_line.id, source.detalle_asiento_contable_id
    assert_equal BigDecimal('100'), source.importe_divisa
    assert_equal BigDecimal('5800'), source.importe_funcional
    assert_equal ['Cliente', @cliente.id], [source_line.tercero_type, source_line.tercero_id]
    assert_equal ['Cliente', @cliente.id], [source_line.entidad_type, source_line.entidad_id]
    assert_equal 'tasa_documento', source_line.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal BigDecimal('100'), source_line.evidencia_moneda_detalle_asiento.importe_divisa
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('5800'), saldo_gl_cxc_neto(invoice)
    assert_equal 1, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id, evento: 'factura').count
    assert_equal 1, ContabilizacionAutomatica.where(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
      origen_id: invoice.id, estado: 'procesada').count

    validacion_cxc = RecibosIngreso.send(:bloquear_facturas_recibo!,
      [{ cabecera_factura_id: invoice.id }], @cliente.id)
    assert validacion_cxc.status_valid, validacion_cxc.get_msgs.to_a.join(' | ')

    receipt_params = recibo_params(invoice, importe: 40)
    recibos_antes = RecibosIngreso.count
    partidas_antes = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    aplicaciones_antes = AplicacionReciboDivisa.count
    tenders_antes = TenderReciboDivisa.count
    distribuciones_antes = DistribucionTenderAplicacionDivisa.count
    postings_recibo_antes = ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    respuesta_fallida = nil
    balance_fallido = Response.new
    balance_fallido.add_msg('Fallo de prueba al ajustar el cliente.')
    balance_fallido.set_status(HTTP_STATUS_CODE[:conflict])
    with_actor do
      with_open_period do
        Cliente.stub(:calculate_balance_cliente, ->(*) { balance_fallido }) do
          respuesta_fallida = RecibosIngreso.create_update_recibo(receipt_params, true)
        end
      end
    end
    refute respuesta_fallida.status_valid
    assert_equal recibos_antes, RecibosIngreso.count
    assert_equal partidas_antes, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    assert_equal aplicaciones_antes, AplicacionReciboDivisa.count
    assert_equal tenders_antes, TenderReciboDivisa.count
    assert_equal distribuciones_antes, DistribucionTenderAplicacionDivisa.count
    assert_equal postings_recibo_antes, ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d

    response = with_actor do
      with_open_period { RecibosIngreso.create_update_recibo(receipt_params, true) }
    end
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    receipt = RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
    cobro = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'cobro', origen_id: receipt.id)
    application = AplicacionReciboDivisa.find_by!(recibos_ingreso_id: receipt.id)
    tender = TenderReciboDivisa.find_by!(recibos_ingreso_id: receipt.id)
    distribution = DistribucionTenderAplicacionDivisa.find_by!(recibos_ingreso_id: receipt.id)
    posting = ContabilizacionAutomatica.find_by!(evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso',
      origen_id: receipt.id, estado: 'procesada').cabeza_asiento_contable
    line_cxc = posting.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
    line_bank = posting.detalles_asientos_contables.find_by!(rol_contable: 'banco_recibo_fx')
    line_gain = posting.detalles_asientos_contables.find_by!(rol_contable: 'ganancia_realizada')
    assert_equal BigDecimal('40'), cobro.importe_divisa
    assert_equal BigDecimal('2320'), cobro.importe_funcional
    assert_equal BigDecimal('2320'), application.importe_funcional_liberado
    assert_equal BigDecimal('2400'), tender.importe_funcional
    assert_equal BigDecimal('40'), distribution.importe_tender_divisa
    assert_equal BigDecimal('2320'), line_cxc.valor_credito.to_d
    assert_equal source_line.cuenta_contable_auxiliar_id, line_cxc.cuenta_contable_auxiliar_id
    assert_equal ['Cliente', @cliente.id], [line_cxc.tercero_type, line_cxc.tercero_id]
    assert_equal ['Cliente', @cliente.id], [line_cxc.entidad_type, line_cxc.entidad_id]
    assert_equal BigDecimal('2400'), line_bank.valor_debito.to_d
    assert_equal ['CuentaBancaria', tender.cuenta_bancaria_id], [line_bank.entidad_type, line_bank.entidad_id]
    assert_equal BigDecimal('80'), line_gain.valor_credito.to_d
    assert_equal 'valor_en_libros', line_cxc.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal BigDecimal('40'), line_cxc.evidencia_moneda_detalle_asiento.importe_divisa
    assert_equal 'recibo_fx', line_bank.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal BigDecimal('60'), line_bank.evidencia_moneda_detalle_asiento.tasa_aplicada
    assert_equal BigDecimal('60'), invoice.reload.balance.to_d
    assert_nil invoice.pagada
    assert_equal BigDecimal('3480'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('60'), saldo_cxc_divisa(invoice)
    assert_equal BigDecimal('3480'), saldo_cxc_funcional(invoice)
    assert_equal BigDecimal('3480'), saldo_gl_cxc_neto(invoice)

    detalle_fx = receipt.detalle_recibos.sole
    detalle_attrs_before_reversa = detalle_fx.attributes.except('is_ultimo', 'updated_at')
    aplicacion_attrs_before_reversa = application.attributes
    tender_attrs_before_reversa = tender.attributes
    assert_not receipt.update(total: receipt.total.to_d + 1)
    assert_equal BigDecimal('40'), receipt.reload.total.to_d
    assert_not tender.update(tasa_aplicada: BigDecimal('61'))
    assert_equal tender_attrs_before_reversa, tender.reload.attributes
    assert_not detalle_fx.update(deposito: BigDecimal('41'))
    detalle_fx.reload
    assert_equal BigDecimal('40'), detalle_fx.deposito.to_d

    reversal_args = { recibo_id: receipt.id, tipo: 'by_id', fecha_efectiva: '2026-12-11',
      motivo: 'Reversa FX piloto', request_key: SecureRandom.uuid, actor: @actor }
    reversal, replay_reversal = with_actor do
      with_open_period do
        writer = Contabilidad::AsientosAutomaticos::ReversorRecibo.new
        [writer.revertir!(**reversal_args), writer.revertir!(**reversal_args)]
      end
    end
    assert_equal reversal.id, replay_reversal.id
    reversal_entry = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'reversa',
      origen_type: 'ReversionReciboIngreso', origen_id: reversal.id)
    reversal_line = reversal.cabeza_asiento_reverso.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
    reversal_bank_line = reversal.cabeza_asiento_reverso.detalles_asientos_contables.find_by!(rol_contable: 'banco_recibo_fx')
    assert_equal BigDecimal('40'), reversal_entry.importe_divisa
    assert_equal BigDecimal('2320'), reversal_entry.importe_funcional
    assert_equal BigDecimal('2320'), reversal_line.valor_debito.to_d
    assert_equal source_line.cuenta_contable_auxiliar_id, reversal_line.cuenta_contable_auxiliar_id
    assert_equal ['ReversionReciboIngreso', reversal.id], [reversal_line.origen_type, reversal_line.origen_id]
    assert_equal ['ReversionReciboIngreso', reversal.id], [reversal_bank_line.origen_type, reversal_bank_line.origen_id]
    assert_equal false, receipt.reload.estado
    assert_not receipt.update(estado: true)
    assert_equal false, receipt.reload.estado
    detalle_fx.reload
    assert_equal false, detalle_fx.is_ultimo
    assert_equal detalle_attrs_before_reversa, detalle_fx.attributes.except('is_ultimo', 'updated_at')
    assert_equal aplicacion_attrs_before_reversa, application.reload.attributes
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('100'), saldo_cxc_divisa(invoice)
    assert_equal BigDecimal('5800'), saldo_cxc_funcional(invoice)
    assert_equal BigDecimal('5800'), saldo_gl_cxc_neto(invoice)
    assert_equal 1, ReversionReciboIngreso.where(recibos_ingreso_id: receipt.id).count
    assert_equal 1, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id, evento: 'reversa').count
  end

  test 'la reversa admite pagada nil con saldo parcial y detecta drift a pagada true' do
    factura = Struct.new(:id, :balance, :pagada).new(77, BigDecimal('60'), nil)
    detalle = Struct.new(:cabecera_factura, :balance_factura, :balance_anterior_factura)
      .new(factura, BigDecimal('60'), BigDecimal('100'))
    reversor = Contabilidad::AsientosAutomaticos::ReversorRecibo.new

    reversor.send(:validar_balance_facturas!, [detalle])

    factura.pagada = true
    error = assert_raises(Contabilidad::AsientosAutomaticos::ReversorRecibo::Error) do
      reversor.send(:validar_balance_facturas!, [detalle])
    end
    assert_includes error.message, 'estado de la factura 77 cambió'
  end

  private

  def preparar_cuentas_y_politica!
    asset_group = insert_test_row(GrupoCuenta,
      descripcion: 'Activos CxC FX test', grupo: 1, origen: 'D', tipo: 'R', estado: true)
    asset_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Control activos CxC FX', codigo: "CACX-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'D', tipo: 'R', is_control: true, estado: true)
    cxc_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Auxiliar CxC FX', codigo: "AACX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: asset_control.id)
    @cxc_config = insert_test_row(ConfiguracionEntidadCuenta,
      entidad: 'cliente', key: 'cobrar', descripcion: 'CxC FX test', cuenta_contable_id: asset_control.id,
      has_individual: true, has_comun: false)
    insert_test_row(EntidadCuentaContable,
      configuracion_entidad_cuenta_id: @cxc_config.id, origen_entidad_type: 'Cliente', origen_entidad_id: @cliente.id,
      tipo_agrupacion_contable: 'individual', cuenta_contable_id: cxc_account.id, key: 'cobrar', is_comun: false)

    nominal_group = insert_test_row(GrupoCuenta,
      descripcion: 'Nominales CxC FX test', grupo: 4, origen: 'C', tipo: TipoGrupo.nominal, estado: true)
    nominal_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Control nominal CxC FX', codigo: "NCCX-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'C', tipo: TipoGrupo.nominal, is_control: true, estado: true)
    @sales_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Ingreso venta FX', codigo: "VCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    gain = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Ganancia realizada CxC FX', codigo: "GCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    loss = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Pérdida realizada CxC FX', codigo: "PCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    bank_accounting = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Banco CxC FX', codigo: "BCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: asset_control.id)
    bank = insert_test_row(Banco, nombre: "Banco CxC FX #{SecureRandom.hex(3)}", estado: true)
    bank_type = insert_test_row(TipoCuentaBancaria, descripcion: 'Banco FX', estado: true)
    @bank_account = insert_test_row(CuentaBancaria,
      banco_id: bank.id, tipo_cuenta_bancaria_id: bank_type.id, divisa_id: @divisa.id,
      cuenta_contable_id: bank_accounting.id, numero_cuenta: "CXC-#{SecureRandom.hex(4)}",
      descripcion: 'Banco sintético CxC FX', estado: true)

    @fx_configuration = insert_test_row(ConfiguracionMonedaExtranjera,
      version: 930_000 + rand(6_000), vigente_desde: Date.new(2026, 1, 1), motivo: 'Fixture integración CxC FX',
      user_creacion_id: @actor.id, publicada_at: Time.current)
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: @fx_configuration.id, evento_key: 'factura_venta', fuente_tasa: 'captura_manual')
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: @fx_configuration.id, evento_key: 'recibo_ingreso',
      fuente_tasa: 'captura_manual', cuenta_ganancia_realizada_id: gain.id, cuenta_perdida_realizada_id: loss.id)
  end

  def preparar_plantillas!
    create_template!('factura_venta_credito', [
      { orden: 1, concepto: 'CxC cliente', lado: 'debito', importe_key: 'total', ambito: 'documento',
        selector_tipo: 'entidad_configurada', selector_entidad: 'cliente', selector_key: 'cobrar',
        configuracion_entidad_cuenta_id: @cxc_config.id, omitir_si_cero: false },
      { orden: 2, concepto: 'Ingreso de ventas', lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle',
        selector_tipo: 'cuenta_fija', selector_key: 'ventas', cuenta_contable_id: @sales_account.id, omitir_si_cero: false }
    ]).validar_completa!
    create_template!('recibo_ingreso', [
      { orden: 1, concepto: 'Aplicación local', lado: 'credito', importe_key: 'deposito', ambito: 'aplicacion',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: true },
      { orden: 2, concepto: 'Mora', lado: 'credito', importe_key: 'mora', ambito: 'aplicacion',
        selector_tipo: 'cuenta_fija', selector_key: 'mora', cuenta_contable_id: @sales_account.id, omitir_si_cero: true },
      { orden: 3, concepto: 'CxC en libros', lado: 'credito', importe_key: 'valor_funcional_cxc_liberado', ambito: 'aplicacion',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar_fx', omitir_si_cero: true },
      { orden: 4, concepto: 'Banco FX', lado: 'debito', importe_key: 'valor_funcional_recibido', ambito: 'pago',
        selector_tipo: 'cuenta_bancaria', selector_key: 'banco_recibo_fx', omitir_si_cero: true },
      { orden: 5, concepto: 'Ganancia realizada', lado: 'credito', importe_key: 'ganancia_perdida_realizada',
        ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'ganancia_realizada', omitir_si_cero: true },
      { orden: 6, concepto: 'Pérdida realizada', lado: 'debito', importe_key: 'ganancia_perdida_realizada',
        ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'perdida_realizada', omitir_si_cero: true }
    ]).validar_completa!
  end

  def venta_params(request_key)
    ActionController::Parameters.new({
      idempotency_key: request_key, FACTURA_DE: @tipo_venta.id, tipo_factura_id: @tipo_venta.id,
      numero_comprobante: "TEST-VENTA-CXC-FX-#{SecureRandom.hex(3)}", tipo: 'venta', condicion: 'Crédito',
      fecha_equivalente: '2026-12-10', cliente_id: @cliente.id, divisa_id: @divisa.id, tasa_manual: '58',
      total_factura: '100', itbis: '0', descuento: '0', Bruto: '100', balance: '100',
      detalle_facturas: [{ articulo_id: @article.id, codigo: @article.codigo || 'SERV-CXC-FX', unidad: 'Unidad',
        cantidad: '1', cantidad_en_unidades: '1', total: '100', precio: '100', costo: '0',
        itbis: '0', descuento_valor: '0' }]
    })
  end

  def recibo_params(invoice, importe:)
    ActionController::Parameters.new({
      tipo_factura_id: @tipo_recibo.id, fecha_equivalente: '2026-12-11', cliente_id: @cliente.id,
      total: importe, bruto: importe, mora: 0, devuelta: 0, balance_cliente: @cliente.balance,
      estado: true, metodos_de_pago: [{ forma_pago: 'Transferencia', monto: importe,
        divisa_id: @divisa.id, tasa_aplicada: '60', cuenta_bancaria_id: @bank_account.id }],
      # El FE calcula depósito/mora con Big.js y envía ambos como number mediante toNumber().
      detalle_recibos: [{ cabecera_factura_id: invoice.id, deposito: importe, mora: 0, pago_total: false }]
    })
  end

  def tipo_factura!(key, description)
    tipo = TipoFacturaManagement.get_by_key(key)
    tipo ||= insert_test_row(TipoFactura, descripcion: description, key: key)
    insert_test_row(SecuenciaFactura, tipo_factura_id: tipo.id, secuencia: 0) unless
      SecuenciaFactura.exists?(tipo_factura_id: tipo.id)
    tipo
  end

  def preparar_paquete_ncf_venta!
    referencia = '02'
    @tipo_venta.update!(referencia: referencia) unless @tipo_venta.referencia.to_s == referencia
    referencia = @tipo_venta.reload.referencia.to_s
    raise 'El fixture no pudo obtener una referencia NCF sintética válida para Venta Credito.' unless referencia.match?(/\A\d{2}\z/)

    desde = rand(90_000_000..98_000_000)
    while SecuenciaComprobante.where(tipo_factura_id: @tipo_venta.id)
        .where('hasta >= ? AND desde <= ?', desde, desde + 10).exists?
      desde = rand(90_000_000..98_000_000)
    end
    params = ActionController::Parameters.new({
      action: 'create', tipo_factura_id: @tipo_venta.id, secuencia: desde,
      referencia: referencia, desde: desde, hasta: desde + 10,
      fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31),
      estado: true, usado: false
    })
    response = SecuenciaComprobante.create_update_ncf(params, true)
    raise response.get_msgs.to_a.join(' | ') unless response.status_valid
  end

  def verificar_snapshot_tasa_venta_fixture!
    fecha = Date.new(2026, 12, 10)
    assert_instance_of Date, fecha
    assert_equal 1, Divisa.where(estado: true, is_principal: true).count

    snapshot = Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.resolver!(
      divisa: @divisa, fecha: fecha, tasa_manual: '58'
    )

    assert_equal @divisa.id, snapshot[:divisa_id]
    assert_nil snapshot[:tasa_cambio_id]
    assert_equal BigDecimal('58'), snapshot[:tasa_aplicada]
    assert_equal fecha, snapshot[:tasa_fecha_aplicada]
    assert_equal 'captura_manual', snapshot[:fuente_tasa_fx]
    assert_equal @moneda_funcional.id, snapshot[:divisa_funcional_id]
    assert_equal @fx_configuration.id, snapshot[:configuracion_moneda_extranjera_id]
    assert_equal @fx_configuration.version, snapshot[:configuracion_moneda_extranjera_version]
  end

  def create_template!(key, lines)
    template = insert_test_row(PlantillaAsientoAutomatico,
      key: key, nombre: "Fixture #{key} CxC FX", version: 1, vigente_desde: Date.new(2026, 1, 1),
      estado: true, publicada_at: Time.current)
    lines.each do |line|
      insert_test_row(LineaPlantillaAsientoAutomatico,
        plantilla_asiento_automatico_id: template.id, selector_entidad: nil,
        cuenta_contable_id: nil, configuracion_entidad_cuenta_id: nil, **line)
    end
    template.reload
  end

  def insert_test_row(model, attributes)
    now = Time.current
    model.insert_all!([attributes.merge(created_at: now, updated_at: now)])
    primary_key = model.primary_key
    attributes.key?(primary_key.to_sym) ? model.find_by!(primary_key => attributes.fetch(primary_key.to_sym)) : model.order(primary_key).last
  end

  def with_actor
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    Thread.current[:current_user] = @actor
    Thread.current[:has_contabilidad] = true
    yield
  ensure
    Thread.current[:current_user] = previous_user
    Thread.current[:has_contabilidad] = previous_accounting
  end

  def with_open_period(&block)
    PeriodoFiscal.stub(:with_open_period_for!, ->(_date) { @period }, &block)
  end

  def saldo_cxc_divisa(invoice)
    PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).sum do |partida|
      (partida.lado == 'debito' ? 1 : -1) * partida.importe_divisa.to_d
    end
  end

  def saldo_cxc_funcional(invoice)
    PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).sum do |partida|
      (partida.lado == 'debito' ? 1 : -1) * partida.importe_funcional.to_d
    end
  end

  def saldo_gl_cxc_neto(invoice)
    DetalleAsientoContable.where(rol_contable: 'cuenta_por_cobrar', tercero_type: 'Cliente',
      tercero_id: invoice.cliente_id, cuenta_contable_auxiliar_id: source_account_id(invoice))
      .sum { |linea| linea.valor_debito.to_d - linea.valor_credito.to_d }
  end

  def source_account_id(invoice)
    PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'factura').detalle_asiento_contable.cuenta_contable_auxiliar_id
  end
end
