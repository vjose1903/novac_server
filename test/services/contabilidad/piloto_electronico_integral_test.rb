require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

# Piloto sintético: un mismo mayor, inventario y tercero para los circuitos electrónicos.
# Requiere NOVAC_QA_PILOTO_ELECTRONICO=true y NOVAC_VENTAS_FX_HABILITADAS=true antes de cargar Rails.
class PilotoElectronicoIntegralTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  GATES = %w[NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA
    NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA NOVAC_NOTAS_ELECTRONICAS_LOCALES_HABILITADAS
    NOVAC_NOTAS_DEBITO_ELECTRONICAS_LOCALES_HABILITADAS NOVAC_NOTAS_DEBITO_FX_ELECTRONICAS_HABILITADAS
    NOVAC_REEMPLAZO_FISCAL_ELECTRONICO_HABILITADO NOVAC_CONVERSION_INFORMATIVA_ELECTRONICA_HABILITADA
    USE_DGII_MICROSERVICE DGII_ENV].freeze

  def setup
    skip 'Requiere base aislada' unless ENV['NOVAC_QA_PILOTO'] == 'true' && ENV['NOVAC_QA_PILOTO_ELECTRONICO'] == 'true'
    @env = GATES.to_h { |key| [key, ENV[key]] }
    GATES.each { |key| ENV[key] = 'true' }
    ENV['DGII_ENV'] = '1'
    travel_to Time.zone.local(2026, 12, 10, 12)
    clear_tipos_notas
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    DgiiWorkerControl.pause!('QA aislada')
    preparar_inventario
    preparar_tipos
    preparar_politicas
  end

  def teardown
    qa_teardown if defined?(@previous_accounting)
    @env&.each { |k, v| ENV[k] = v }
    clear_tipos_notas
    travel_back
  end

  def clear_tipos_notas
    %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
  end

  def preparar_inventario
    tipo = qa_insert(TipoArticulo, descripcion: 'Inventariable piloto', tipo: TipoArticuloType.venta_normal)
    @article.update_columns(tipo_articulo_id: tipo, existencia: 0, costo_principal: 10, precio_principal: 100)
    gasto = qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true)
    inventario = qa_account(@asset, 'D', 'R', 'INV')
    costo = qa_account(gasto, 'D', 'N', 'COGS')
    cfgs = { 'inventario' => inventario, 'costo_ventas' => costo }.to_h do |key, cuenta|
      cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: key, descripcion: key,
        cuenta_contable_id: CuentaContable.find(cuenta).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
      qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Articulo',
        origen_entidad_id: @article.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta, key: key, is_comun: false)
      [key, cfg]
    end
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
      orden_regularizacion_faltantes: 'mas_antiguo_primero', tratamiento_faltantes_cierre: 'arrastrar_faltantes_abiertos',
      evento_salida_factura_adelantada: 'al_facturar')
    qa_template('factura_venta_costo_ventas', %w[costo_ventas inventario].map.with_index do |key, i|
      { lado: i.zero? ? 'debito' : 'credito', importe_key: 'valor_funcional', ambito: 'detalle',
        selector_tipo: 'entidad_configurada', selector_entidad: 'articulo', selector_key: key, configuracion_entidad_cuenta_id: cfgs[key] }
    end)
    apertura = Inventario::Apertura.new
    a = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: 'opening', detalles: [{
      articulo_id: @article.id, cantidad_base: '10', costo_unitario_funcional: '10', existencia_snapshot: '0',
      articulo_updated_at_snapshot: @article.reload.updated_at.iso8601(6) }] }, actor: @actor)
    apertura.aprobar!(apertura: a, request_key: 'approve', actor: @actor)
  end

  def preparar_tipos
    @tipos = {}
    { credito: ['factura_de_credito_fiscal', '31'], contado: ['factura_de_consumo', '32'],
      credito_nota: ['nota_de_credito', '34'], debito_nota: ['nota_de_debito', '33'] }.each do |key, (name, ref)|
      id = qa_insert(TipoFactura, key: name, descripcion: name, referencia: ref, serie: 'electronica')
      qa_insert(SecuenciaFactura, tipo_factura_id: id, secuencia: 0)
      qa_insert(SecuenciaComprobante, tipo_factura_id: id, secuencia: 9000000000, referencia: ref, desde: 9000000000,
        hasta: 9000000010, fecha_compra: Date.new(2026,1,1), fecha_valida: Date.new(2027,12,31), estado: true, usado: false)
      @tipos[key] = id
    end
    @op_credito = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Crédito QA', referencia: '02', serie: 'electronica')
    @op_contado = qa_insert(TipoFactura, key: 'venta_contado', descripcion: 'Contado QA', referencia: '02', serie: 'electronica')
    [@op_credito, @op_contado].each { |id| qa_insert(SecuenciaFactura, tipo_factura_id: id, secuencia: 0) }
  end

  def preparar_politicas
    attrs = { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii', fecha_contable: 'fecha_documento',
      inventario: 'al_aceptar_dgii', motivo: 'Piloto sintético' }
    %w[credito contado fx].each do |alcance|
      a = attrs.dup
      a[:pago] = 'al_aceptar_dgii' if alcance == 'contado'
      Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: a, actor: @actor, alcance: alcance)
    end
    %w[credito debito].each do |alcance|
      a = attrs.merge(inventario: alcance == 'credito' ? 'al_aceptar_dgii' : 'sin_movimiento')
      Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.configurar!(atributos: a, actor: @actor, alcance: alcance)
    end
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.configurar!(atributos: attrs.merge(
      inventario: 'sin_movimiento', tasa: 'historica_factura', representacion_fiscal: 'una_unidad_ajuste',
      evidencia_autorizacion_fiscal: 'QA-REF'), actor: @actor, alcance: 'debito_fx')
    Contabilidad::ReemplazoFiscalElectronico.configurar!(atributos: { vigente_desde: '2026-12-01',
      tratamiento: 'solo_identidad_fiscal', motivo: 'Piloto sintético' }, actor: @actor)
    Contabilidad::ConversionInformativa.configurar!(atributos: { vigente_desde: '2026-12-01',
      tratamiento: 'conservar_origen_sin_efectos', motivo: 'Piloto sintético' }, actor: @actor)
    qa_template('factura_venta_contado', [
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Efectivo', cuenta_contable_id: @cxc, omitir_si_cero: true },
      { lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'ventas', cuenta_contable_id: @ventas }
    ])
    { 'nota_credito_venta' => %w[debito credito], 'nota_debito_venta' => %w[credito debito] }.each do |key, sides|
      qa_template(key, %w[ingreso_ventas cuenta_por_cobrar].map.with_index do |rol, i|
        { lado: sides[i], importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: rol }
      end)
    end
    @fx = Divisa.find(qa_insert(Divisa, nombre: 'USD QA', simbolo: 'US$', code: 'USD', estado: true, is_principal: false))
    cfg = qa_insert(ConfiguracionMonedaExtranjera, version: 1, vigente_desde: Date.new(2026,1,1), motivo: 'QA',
      user_creacion_id: @actor.id, publicada_at: Time.current)
    qa_insert(PoliticaMonedaExtranjera, configuracion_moneda_extranjera_id: cfg, evento_key: 'factura_venta', fuente_tasa: 'captura_manual')
  end

  def crear_venta(tipo, origen: nil)
    contado = tipo == :contado
    fx = tipo == :fx
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: contado ? @op_contado : @op_credito,
      tipo_factura_id: contado ? @tipos[:contado] : @tipos[:credito], tipo: 'venta', serie: 'electronica',
      condicion: contado ? 'Contado' : 'Crédito', fecha_equivalente: Date.current.to_s, cliente_id: @cliente.id,
      divisa_id: fx ? @fx.id : @local.id, tasa_manual: fx ? '58' : nil, cotizacion: origen, total_factura: 100, itbis: 0, descuento: 0,
      Bruto: 100, balance: contado ? 0 : 100, metodos_de_pago: contado ? [{ forma_pago: 'Efectivo', monto: 100 }] : [],
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, calcular_itbis: false, descuento_valor: 0 }])
    DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) do
          r = CabeceraFactura.create_factura(p, true)
          assert r.status_valid, r.get_msgs.to_a.join(' | ')
        end
      end
    end
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create',
      idempotency_key: p[:idempotency_key]).record_id)
  end

  def terminal!(doc, status)
    doc.dgii_send_job.update!(status: status, stage: 'resolved', fiscal_status: status, sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    doc.update_columns(dgii_fiscal_status: status, dgii_send_status: status, dgii_sequence_status: 'used')
  end

  def crear_nota(factura, tipo)
    detalle = factura.detalle_facturas.sole
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @tipos[tipo], serie: 'electronica', fecha_equivalente: Date.current.to_s, bruto: 25, itbis: 0, total: 25,
      facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 25, detalles_facturas_notas: [{
        articulo_id: @article.id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad', cantidad: 0,
        cantidad_origin: factura.divisa&.is_principal? ? 1 : 0, cantidad_en_unidades: 0, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0,
        precio: 25, precio_real: 25, costo: 0, total: 25 }] }])
    DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
      DgiiSendWorker.stub(:process_direct_initial_job!, nil) do
        r = Nota.create_nota(p)
        refute r.status_valid
        assert_match(/quedó reservada/, r.get_msgs.to_a.join(' | '))
      end
    end
    Nota.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
  end

  test 'ventas y notas electrónicas comparten mayor y WAC sin duplicación' do
    credito = crear_venta(:credito)
    contado = crear_venta(:contado)
    fx = crear_venta(:fx)
    assert_equal [10, 0], [@article.reload.existencia.to_i, @cliente.reload.balance.to_i]
    [credito, contado, fx].each { |f| terminal!(f, 'accepted') }
    2.times do
      [credito, contado, fx].each { |f| Contabilidad::ReconocimientoVentaElectronica.reconciliar!(ReconocimientoVentaElectronica.find_by!(cabecera_factura: f).id) }
    end
    assert_equal [7, 70, 5900], [@article.reload.existencia.to_i, SaldoInventarioValorizado.find(@article.id).valor_funcional.to_i, @cliente.reload.balance.to_i]
    assert_equal [100, 5800], [PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: fx.id, evento: 'factura').importe_divisa.to_i,
      PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: fx.id, evento: 'factura').importe_funcional.to_i]
    [credito, contado, fx].each do |f|
      gl = qa_gl('factura_venta_costo_ventas', f)
      assert_equal [10, 10], [gl.sum(:valor_debito_decimal).to_i, gl.sum(:valor_credito_decimal).to_i]
    end
    [[:credito_nota, 'nota_credito_venta', 5875], [:debito_nota, 'nota_debito_venta', 5900]].each do |tipo, evento, saldo|
      nota = crear_nota(credito, tipo)
      assert_equal true, Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.para_facturas?([credito.id])
      terminal!(nota, 'accepted')
      r = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
      assert r.status_valid, r.get_msgs.to_a.join(' | ')
      Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
      gl = qa_gl(evento, nota)
      assert_equal [25, 25], [gl.sum(:valor_debito_decimal).to_i, gl.sum(:valor_credito_decimal).to_i]
      assert_equal saldo, @cliente.reload.balance.to_i
    end
    assert_equal [7, 70], [@article.reload.existencia.to_i, SaldoInventarioValorizado.find(@article.id).valor_funcional.to_i]
    nota_fx = crear_nota(fx, :debito_nota)
    terminal!(nota_fx, 'accepted')
    r = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota_fx.id)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota_fx.id)
    partida = PartidaCuentaCobrarDivisa.find_by!(origen_type: 'Nota', origen_id: nota_fx.id, evento: 'nota_debito')
    assert_equal [25, 1450, 7350], [partida.importe_divisa.to_i, partida.importe_funcional.to_i, @cliente.reload.balance.to_i]
    assert_equal [7, 70], [@article.reload.existencia.to_i, SaldoInventarioValorizado.find(@article.id).valor_funcional.to_i]

    verificar_reemplazo_y_conversion!
  end

  def verificar_reemplazo_y_conversion!
    fiscal = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Fiscal local QA', referencia: '01', serie: 'normal')
    qa_insert(SecuenciaComprobante, tipo_factura_id: fiscal, secuencia: 90_000_000, referencia: '01',
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @tipo, tipo_factura_id: fiscal,
      tipo: 'venta', serie: 'normal', condicion: 'Crédito', fecha_equivalente: Date.current.to_s, cliente_id: @cliente.id,
      divisa_id: @local.id, total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1,
        cantidad_en_unidades: 1, total: 100, precio: 100, costo: 0, itbis: 0, calcular_itbis: false, descuento_valor: 0 }])
    result = CabeceraFactura.create_factura(p, true)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    factura = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura',
      action: 'create', idempotency_key: p[:idempotency_key]).record_id)
    stock = @article.reload.existencia.to_i
    saldo = @cliente.reload.balance.to_i
    servicio = Contabilidad::ReemplazoFiscalElectronico
    clave = SecureRandom.uuid
    reemplazo = DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) do
          servicio.crear!(factura_id: factura.id, clave: clave, motivo: 'Piloto sintético', actor: @actor)
        end
      end
    end
    terminal!(reemplazo.factura_fiscal, 'accepted')
    2.times { servicio.reconciliar!(reemplazo.id) }
    assert_equal ['aplicado', stock, saldo], [reemplazo.reload.estado, @article.reload.existencia.to_i, @cliente.reload.balance.to_i]
    assert_equal reemplazo.factura_fiscal.numero_comprobante, servicio.ncf_vigente(factura)
    assert_not ContabilizacionAutomatica.exists?(origen_type: 'CabeceraFactura', origen_id: reemplazo.factura_fiscal_id)

    tipo = qa_insert(TipoFactura, key: 'cotizacion', descripcion: 'Cotización QA', referencia: '00', serie: 'normal')
    origen = CabeceraFactura.create!(tipo: 'cotizacion', tipo_factura_id: tipo, serie: 'normal', estado: true,
      cliente_id: @cliente.id, user_id: @actor.id, divisa_id: @local.id, fecha_equivalente: Date.current,
      total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 0)
    qa_insert(DetalleFactura, cabecera_factura_id: origen.id, articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad',
      cantidad: 1, cantidad_en_unidades: 1, total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0)
    anterior = origen.reload.attributes
    destino = crear_venta(:credito, origen: origen.id)
    assert_not ConversionInformativa.exists?(origen_id: origen.id)
    terminal!(destino, 'accepted')
    2.times { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(ReconocimientoVentaElectronica.find_by!(cabecera_factura: destino).id) }
    assert_equal anterior, origen.reload.attributes
    assert_equal 1, ConversionInformativa.where(origen_id: origen.id).count
    assert_equal [stock - 1, saldo + 100], [@article.reload.existencia.to_i, @cliente.reload.balance.to_i]
  end
end
