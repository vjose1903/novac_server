require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class VentaFxElectronicaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  def setup
    skip 'Requiere base aislada' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    @env = ENV.to_h.slice('NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA', 'USE_DGII_MICROSERVICE', 'DGII_ENV')
    ENV['NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'
    ENV['DGII_ENV'] = '1'
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @tipo = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Crédito fiscal QA', referencia: '31', serie: 'electronica')
    @op = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Crédito QA', referencia: '02', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @op, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @tipo, secuencia: 9000000000, referencia: '31', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    @fx = Divisa.find(qa_insert(Divisa, nombre: 'USD QA', simbolo: 'US$', code: 'USD', estado: true, is_principal: false))
    cfg = qa_insert(ConfiguracionMonedaExtranjera, version: 1, vigente_desde: Date.new(2026, 1, 1), motivo: 'QA', user_creacion_id: @actor.id, publicada_at: Time.current)
    qa_insert(PoliticaMonedaExtranjera, configuracion_moneda_extranjera_id: cfg, evento_key: 'factura_venta', fuente_tasa: 'captura_manual')
    Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
      fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', motivo: 'QA' }, actor: @actor, alcance: 'fx')
    DgiiWorkerControl.pause!('QA aislada')
  end

  def teardown
    qa_teardown if defined?(@previous_accounting)
    %w[NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA USE_DGII_MICROSERVICE DGII_ENV].each { |k| ENV[k] = @env[k] } if @env
    travel_back
  end

  def payload
    ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @op, tipo_factura_id: @tipo,
      tipo: 'venta', serie: 'electronica', condicion: 'Crédito', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id,
      divisa_id: @fx.id, tasa_manual: '58', total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0 }])
  end

  def crear(p)
    DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) { CabeceraFactura.create_factura(p, true) }
      end
    end
  end

  test 'aceptación contabiliza FX una vez con CxC histórica' do
    p = payload
    r = crear(p)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
    rec = ReconocimientoVentaElectronica.find_by!(cabecera_factura: f)
    assert_equal ['pendiente', false, 0], [rec.estado, f.estado?, @cliente.reload.balance.to_i]
    f.dgii_send_job.update!(status: 'accepted', stage: 'resolved', fiscal_status: 'accepted', sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    f.update_columns(dgii_fiscal_status: 'accepted', dgii_send_status: 'accepted', dgii_sequence_status: 'used')
    Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id)
    Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id)
    assert_equal ['aplicado', true, 5800, 1], [rec.reload.estado, f.reload.estado?, @cliente.reload.balance.to_i,
      ContabilizacionAutomatica.where(origen_type: 'CabeceraFactura', origen_id: f.id, evento_key: 'factura_venta_credito', estado: 'procesada').count]
    assert_equal [100, 5800], [PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: f.id, evento: 'factura').importe_divisa.to_i, PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: f.id, evento: 'factura').importe_funcional.to_i]
    assert crear(p).status_valid
  end

  def terminal!(f, status)
    f.dgii_send_job.update!(status: status, stage: 'resolved', fiscal_status: status, sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    f.update_columns(dgii_fiscal_status: status, dgii_send_status: status, dgii_sequence_status: 'used')
  end
  def factura_for(p)
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
  end
  test 'rechazo y condicional no contabilizan ni generan saldo' do
    %w[rejected accepted_conditional].each do |status|
      p = payload
      r = crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
      f = factura_for(p)
      rec = ReconocimientoVentaElectronica.find_by!(cabecera_factura: f)
      terminal!(f, status)
      2.times { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id) }
      assert_equal(status == 'rejected' ? 'rechazado' : 'pendiente', rec.reload.estado)
      assert_equal [false, 0, 0], [f.reload.estado?, @cliente.reload.balance.to_i, ContabilizacionAutomatica.where(origen_type: 'CabeceraFactura', origen_id: f.id).count]
    end
  end
  test 'reserva y consume WAC solo al aceptar' do
    tipo = qa_insert(TipoArticulo, descripcion: 'Inventariable QA', tipo: TipoArticuloType.venta_normal)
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
    a = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: 'apertura', detalles: [{
      articulo_id: @article.id, cantidad_base: '5', costo_unitario_funcional: '10', existencia_snapshot: '0',
      articulo_updated_at_snapshot: @article.reload.updated_at.iso8601(6) }] }, actor: @actor)
    apertura.aprobar!(apertura: a, request_key: 'aprobar', actor: @actor)

    p=payload; r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f=factura_for(p)
    assert_equal [5,1], [@article.reload.existencia.to_i, Contabilidad::ReconocimientoVentaElectronica.reservado(@article.id).to_i]
    terminal!(f,'accepted')
    DgiiSendWorker.instance_variable_set(:@last_credit_note_reconciliation_at,nil)
    DgiiSendWorker.reconcile_credit_notes_if_due!
    assert_equal [4,40,0], [@article.reload.existencia.to_i, SaldoInventarioValorizado.find(@article.id).valor_funcional.to_i, Contabilidad::ReconocimientoVentaElectronica.reservado(@article.id).to_i]
    assert_equal [10,10], [qa_gl('factura_venta_costo_ventas',f).sum(:valor_debito_decimal).to_i,qa_gl('factura_venta_costo_ventas',f).sum(:valor_credito_decimal).to_i]
    assert_equal 5800, @cliente.reload.balance.to_i
  end
  test 'alterar tasa o moneda impide reconocer y conserva saldo pendiente' do
    %w[tasa_aplicada divisa_codigo_snapshot].each do |field|
      p=payload; r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
      f=factura_for(p); rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura: f)
      terminal!(f, 'accepted')
      f.update_columns(field => (field == 'tasa_aplicada' ? '59' : 'EUR'))
      assert_raises(Contabilidad::ReconocimientoVentaElectronica::Error) { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id) }
      assert_equal ['pendiente', false, 0, 0], [rec.reload.estado, f.reload.estado?, @cliente.reload.balance.to_i,
        ContabilizacionAutomatica.where(origen_type: 'CabeceraFactura', origen_id: f.id).count]
    end
  end
end
