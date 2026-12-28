require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class VentaContadoElectronicaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  def setup
    skip 'Requiere base aislada' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    @env = ENV.to_h.slice('NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA', 'USE_DGII_MICROSERVICE', 'DGII_ENV')
    ENV['NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'
    ENV['DGII_ENV'] = '1'
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @tipo = qa_insert(TipoFactura, key: 'factura_de_consumo', descripcion: 'Consumo QA', referencia: '32', serie: 'electronica')
    @op = qa_insert(TipoFactura, key: 'venta_contado', descripcion: 'Contado QA', referencia: '02', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @op, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @tipo, secuencia: 9000000000, referencia: '32', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    @transferencia = qa_account(@asset, 'D', 'R', 'TRANSF')
    @tarjeta = qa_account(@asset, 'D', 'R', 'TARJETA')
    qa_template('factura_venta_contado', [
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Efectivo', cuenta_contable_id: @cxc, omitir_si_cero: true },
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Transferencia', cuenta_contable_id: @transferencia, omitir_si_cero: true },
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Tarjeta', cuenta_contable_id: @tarjeta, omitir_si_cero: true },
      { lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'ventas', cuenta_contable_id: @ventas }
    ])
    Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
      fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', pago: 'al_aceptar_dgii', motivo: 'QA' }, actor: @actor, alcance: 'contado')
    DgiiWorkerControl.pause!('QA aislada')
  end

  def teardown
    qa_teardown if defined?(@previous_accounting)
    %w[NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA USE_DGII_MICROSERVICE DGII_ENV].each { |k| ENV[k] = @env[k] } if @env
    travel_back
  end

  def payload
    ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @op, tipo_factura_id: @tipo,
      tipo: 'venta', serie: 'electronica', condicion: 'Contado', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id,
      divisa_id: @local.id, total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 0,
      metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 100 }],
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

  test 'aceptación contabiliza contado una vez sin generar CxC' do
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
    assert_equal ['aplicado', true, 0, 1], [rec.reload.estado, f.reload.estado?, @cliente.reload.balance.to_i,
      ContabilizacionAutomatica.where(origen_type: 'CabeceraFactura', origen_id: f.id, evento_key: 'factura_venta_contado', estado: 'procesada').count]
    assert crear(p).status_valid
  end

  def terminal!(f, status)
    f.dgii_send_job.update!(status: status, stage: 'resolved', fiscal_status: status, sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    f.update_columns(dgii_fiscal_status: status, dgii_send_status: status, dgii_sequence_status: 'used')
  end
  def factura_for(p)
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
  end

  test 'efectivo y tarjeta requieren política propia y liquidan solo el importe de tarjeta' do
    svc=Contabilidad::ReconocimientoVentaElectronica
    key='NOVAC_VENTA_CONTADO_EFECTIVO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA'
    previous=ENV[key]
    p=payload; p[:metodos_de_pago]=[{forma_pago:'Efectivo',monto:40},{forma_pago:'Tarjeta',monto:60}]
    ENV[key]='false'
    refute crear(p).status_valid
    ENV[key]='true'
    refute crear(p).status_valid
    svc.configurar!(atributos:{vigente_desde:'2026-12-01',reconocimiento:'al_aceptar_dgii',
      fecha_contable:'fecha_documento',inventario:'al_aceptar_dgii',pago:'al_aceptar_dgii',motivo:'QA medios'},
      actor:@actor,alcance:'contado_efectivo_tarjeta_local')
    r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f=factura_for(p); rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    terminal!(f,'accepted_conditional'); svc.reconciliar!(rec.id)
    assert_equal 'pendiente',rec.reload.estado
    terminal!(f,'accepted'); 2.times { svc.reconciliar!(rec.id) }
    assert_equal 'aplicado',rec.reload.estado
    lineas=qa_gl('factura_venta_contado',f)
    assert_equal 40,lineas.where(cuenta_contable_auxiliar_id:@cxc).sum(:valor_debito_decimal).to_i
    assert_equal 60,lineas.where(rol_contable:'medio_pago_tarjeta').sum(:valor_debito_decimal).to_i
    banco_cuenta=qa_account(@asset,'D','R','BANCO')
    banco=qa_insert(Banco,nombre:"Banco #{@token}",estado:true)
    tipo=qa_insert(TipoCuentaBancaria,descripcion:'Banco QA',estado:true)
    cuenta=qa_insert(CuentaBancaria,banco_id:banco,tipo_cuenta_bancaria_id:tipo,divisa_id:@local.id,
      cuenta_contable_id:banco_cuenta,numero_cuenta:"QA#{@token}",descripcion:'QA',estado:true)
    gasto=qa_account(qa_insert(GrupoCuenta,descripcion:'Gasto QA',grupo:6,origen:'D',tipo:'N',estado:true),'D','N','COM')
    qa_template('liquidacion_tarjeta',[
      {lado:'debito',importe_key:'neto_tarjeta',ambito:'documento',selector_tipo:'cuenta_bancaria',selector_key:'banco_liquidacion_tarjeta'},
      {lado:'debito',importe_key:'comision_tarjeta',ambito:'documento',selector_tipo:'cuenta_fija',selector_key:'comision_liquidacion_tarjeta',cuenta_contable_id:gasto,omitir_si_cero:true},
      {lado:'credito',importe_key:'bruto_tarjeta',ambito:'documento',selector_tipo:'cuenta_origen',selector_key:'cuenta_tarjeta_origen'}])
    params={origen_type:'CabeceraFactura',origen_id:f.id,cuenta_bancaria_id:cuenta,fecha_efectiva:'2026-12-10',
      bruto:60,comision:3,neto:57,evidencia:'QA',request_key:SecureRandom.uuid}
    liquidador=Contabilidad::LiquidacionesTarjetas.new
    assert_raises(Contabilidad::LiquidacionesTarjetas::Error) { liquidador.crear!(params.merge(bruto:100,neto:97),actor:@actor) }
    l=liquidador.crear!(params,actor:@actor)
    assert_equal l.id,liquidador.crear!(params,actor:@actor).id
    assert_equal 60,qa_gl('liquidacion_tarjeta',l).sum(:valor_credito_decimal).to_i
    reversa=liquidador.revertir!(liquidacion_id:l.id,params:{fecha_efectiva:'2026-12-10',motivo:'QA',
      evidencia:'QA',request_key:SecureRandom.uuid},actor:@actor)
    assert_equal 60,qa_gl('reversa_liquidacion_tarjeta',reversa).sum(:valor_debito_decimal).to_i
  ensure
    ENV[key]=previous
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
  test 'rechaza pago mixto y descuadrado antes de reservar' do
    [[{forma_pago:'Tarjeta',monto:100}], [{forma_pago:'Efectivo',monto:99}], [{forma_pago:'Efectivo',monto:100,cuenta_bancaria_id:1}]].each do |payments|
      p=payload; p[:metodos_de_pago]=payments
      r=crear(p)
      refute r.status_valid
      assert_nil Inventario::IdempotencyRequest.find_by(idempotency_key: p[:idempotency_key])
    end
  end

  test 'tarjeta local requiere política propia y conserva el puente para liquidación' do
    servicio = Contabilidad::ReconocimientoVentaElectronica
    p = payload
    p[:metodos_de_pago] = [{ forma_pago: 'Tarjeta', monto: 100 }]
    anterior = ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA']
    begin
      ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA'] = 'false'
      refute crear(p).status_valid
      ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
      refute crear(p).status_valid
      servicio.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
        fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', pago: 'al_aceptar_dgii', motivo: 'QA tarjeta' },
        actor: @actor, alcance: 'contado_tarjeta_local')
      r = crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
      f = factura_for(p)
      rec = ReconocimientoVentaElectronica.find_by!(cabecera_factura: f)
      terminal!(f, 'accepted')
      2.times { servicio.reconciliar!(rec.id) }
      assert_equal 'aplicado', rec.reload.estado
      linea = qa_gl('factura_venta_contado', f).find_by!(rol_contable: 'medio_pago_tarjeta')
      assert_equal [@tarjeta, 100], [linea.cuenta_contable_auxiliar_id, linea.valor_debito.to_i]
      assert_equal 0, @cliente.reload.balance.to_i
    ensure
      ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA'] = anterior
    end
  end

  test 'contado mixto local requiere gate y política y contabiliza cada medio una sola vez' do
    servicio = Contabilidad::ReconocimientoVentaElectronica
    pagos = [{ forma_pago: 'Efectivo', monto: 40 }, { forma_pago: 'Transferencia', monto: 60 }]
    p = payload
    p[:metodos_de_pago] = pagos
    anterior = ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']
    begin
      ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA'] = 'false'
      refute crear(p).status_valid
      ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
      refute crear(p).status_valid # No se hereda la política de efectivo.
      servicio.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
        fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', pago: 'al_aceptar_dgii', motivo: 'QA mixto' },
        actor: @actor, alcance: 'contado_mixto_local')
      r = crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
      f = factura_for(p)
      rec = ReconocimientoVentaElectronica.find_by!(cabecera_factura: f)
      terminal!(f, 'accepted')
      2.times { servicio.reconciliar!(rec.id) }
      assert_equal 'aplicado', rec.reload.estado
      lineas = qa_gl('factura_venta_contado', f)
      assert_equal 60, lineas.where(cuenta_contable_auxiliar_id: @transferencia).sum(:valor_debito_decimal).to_i
      assert_equal 100, lineas.sum(:valor_debito_decimal).to_i
      assert_equal 0, @cliente.reload.balance.to_i
    ensure
      ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA'] = anterior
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
    assert_equal 0, @cliente.reload.balance.to_i
  end
  test 'mixto rechaza descuadre y datos bancarios y conserva pendiente condicional' do
    svc = Contabilidad::ReconocimientoVentaElectronica
    previous = ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']
    ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    svc.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
      fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', pago: 'al_aceptar_dgii', motivo: 'QA mixto' },
      actor: @actor, alcance: 'contado_mixto_local')
    [[{forma_pago:'Efectivo',monto:40},{forma_pago:'Transferencia',monto:59}],
     [{forma_pago:'Efectivo',monto:40},{forma_pago:'Transferencia',monto:60,cuenta_bancaria_id:1}],
     [{forma_pago:'Efectivo',monto:40},{forma_pago:'Tarjeta',monto:60}]].each do |payments|
      p=payload; p[:metodos_de_pago]=payments
      refute crear(p).status_valid
      assert_nil Inventario::IdempotencyRequest.find_by(idempotency_key: p[:idempotency_key])
    end
    p=payload; p[:metodos_de_pago]=[{forma_pago:'Efectivo',monto:40},{forma_pago:'Transferencia',monto:60}]
    r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f=factura_for(p); rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    terminal!(f,'accepted_conditional'); 2.times { svc.reconciliar!(rec.id) }
    assert_equal 'pendiente', rec.reload.estado
    assert_equal 0, ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id).count
    terminal!(f,'accepted'); svc.reconciliar!(rec.id)
    assert_equal 'aplicado', rec.reload.estado
    assert_equal 1, ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id,evento_key:'factura_venta_contado').count
  ensure
    ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']=previous
  end

  test 'mutacion del pago pendiente bloquea reconocimiento mixto' do
    svc = Contabilidad::ReconocimientoVentaElectronica
    previous = ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']
    ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    svc.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
      fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', pago: 'al_aceptar_dgii', motivo: 'QA mixto' },
      actor: @actor, alcance: 'contado_mixto_local')
    p=payload; p[:metodos_de_pago]=[{forma_pago:'Efectivo',monto:40},{forma_pago:'Transferencia',monto:60}]
    r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f=factura_for(p); rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    f.metodos_de_pago.find_by!(forma_pago:'Transferencia').update_column(:monto,59)
    terminal!(f,'accepted')
    assert_raises(Contabilidad::ReconocimientoVentaElectronica::Error) { svc.reconciliar!(rec.id) }
    assert_equal 'pendiente', rec.reload.estado
    assert_equal 0, ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id).count
  ensure
    ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']=previous
  end

  test 'mixto rechazo no contabiliza y cuenta inactiva bloquea' do
    svc=Contabilidad::ReconocimientoVentaElectronica
    previous=ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']
    ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']='true'
    svc.configurar!(atributos:{vigente_desde:'2026-12-01',reconocimiento:'al_aceptar_dgii',
      fecha_contable:'fecha_documento',inventario:'al_aceptar_dgii',pago:'al_aceptar_dgii',motivo:'QA mixto'},actor:@actor,alcance:'contado_mixto_local')
    p=payload; p[:metodos_de_pago]=[{forma_pago:'Efectivo',monto:40},{forma_pago:'Transferencia',monto:60}]
    r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f=factura_for(p); rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    terminal!(f,'rejected'); 2.times { svc.reconciliar!(rec.id) }
    assert_equal 'rechazado',rec.reload.estado
    assert_equal 0,ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id).count
    CuentaContable.find(@transferencia).update_column(:estado,false)
    q=payload; q[:metodos_de_pago]=p[:metodos_de_pago]
    refute crear(q).status_valid
    assert_nil Inventario::IdempotencyRequest.find_by(idempotency_key:q[:idempotency_key])
  ensure
    ENV['NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA']=previous
  end

  test 'tarjeta aceptada liquida con puente historico y revierte sin duplicar' do
    svc=Contabilidad::ReconocimientoVentaElectronica
    previous=ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA']
    ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA']='true'
    svc.configurar!(atributos:{vigente_desde:'2026-12-01',reconocimiento:'al_aceptar_dgii',
      fecha_contable:'fecha_documento',inventario:'al_aceptar_dgii',pago:'al_aceptar_dgii',motivo:'QA tarjeta'},actor:@actor,alcance:'contado_tarjeta_local')
    p=payload; p[:metodos_de_pago]=[{forma_pago:'Tarjeta',monto:100}]
    r=crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f=factura_for(p); rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    terminal!(f,'accepted'); 2.times { svc.reconciliar!(rec.id) }
    assert_equal 'aplicado',rec.reload.estado
    banco_cuenta=qa_account(@asset,'D','R','BANCO')
    banco=qa_insert(Banco,nombre:"Banco #{@token}",estado:true)
    tipo=qa_insert(TipoCuentaBancaria,descripcion:'Banco QA',estado:true)
    cuenta=qa_insert(CuentaBancaria,banco_id:banco,tipo_cuenta_bancaria_id:tipo,divisa_id:@local.id,
      cuenta_contable_id:banco_cuenta,numero_cuenta:"QA#{@token}",descripcion:'QA',estado:true)
    gasto=qa_account(qa_insert(GrupoCuenta,descripcion:'Gasto QA',grupo:6,origen:'D',tipo:'N',estado:true),'D','N','COM')
    qa_template('liquidacion_tarjeta',[
      {lado:'debito',importe_key:'neto_tarjeta',ambito:'documento',selector_tipo:'cuenta_bancaria',selector_key:'banco_liquidacion_tarjeta'},
      {lado:'debito',importe_key:'comision_tarjeta',ambito:'documento',selector_tipo:'cuenta_fija',selector_key:'comision_liquidacion_tarjeta',cuenta_contable_id:gasto,omitir_si_cero:true},
      {lado:'credito',importe_key:'bruto_tarjeta',ambito:'documento',selector_tipo:'cuenta_origen',selector_key:'cuenta_tarjeta_origen'}])
    liquidador=Contabilidad::LiquidacionesTarjetas.new
    params={origen_type:'CabeceraFactura',origen_id:f.id,cuenta_bancaria_id:cuenta,fecha_efectiva:'2026-12-10',
      bruto:100,comision:3,neto:97,evidencia:'QA',request_key:SecureRandom.uuid}
    l=liquidador.crear!(params,actor:@actor)
    assert_equal l.id,liquidador.crear!(params,actor:@actor).id
    gl=qa_gl('liquidacion_tarjeta',l)
    assert_equal [97,3,100], [gl.find_by!(rol_contable:'banco_liquidacion_tarjeta').valor_debito.to_i,
      gl.find_by!(rol_contable:'comision_liquidacion_tarjeta').valor_debito.to_i,
      gl.find_by!(rol_contable:'cuenta_tarjeta_origen').valor_credito.to_i]
    assert_equal @tarjeta,gl.find_by!(rol_contable:'cuenta_tarjeta_origen').cuenta_contable_auxiliar_id
    assert_raises(Contabilidad::LiquidacionesTarjetas::Error) { liquidador.crear!(params.merge(request_key:SecureRandom.uuid),actor:@actor) }
    rev={fecha_efectiva:'2026-12-10',motivo:'QA',evidencia:'QA',request_key:SecureRandom.uuid}
    reversa=liquidador.revertir!(liquidacion_id:l.id,params:rev,actor:@actor)
    assert_equal reversa.id,liquidador.revertir!(liquidacion_id:l.id,params:rev,actor:@actor).id
  ensure
    ENV['NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA']=previous
  end

end
