require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class ReconocimientoVentaElectronicaTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  include ActiveSupport::Testing::TimeHelpers
  include ContabilidadQaCircuitos
  def setup
    skip 'Requiere una base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026,12,10,12)
    @env = ENV.to_h.slice('NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA','USE_DGII_MICROSERVICE','DGII_ENV')
    ENV['NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA']='true'
    ENV['USE_DGII_MICROSERVICE']='true'
    ENV['DGII_ENV']='1'
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @tipo_e = qa_insert(TipoFactura,key:'factura_de_credito_fiscal',descripcion:'Fiscal QA',referencia:'31',serie:'electronica')
    @op_e = qa_insert(TipoFactura,key:'venta_credito',descripcion:'Venta crédito QA',referencia:'02',serie:'electronica')
    qa_insert(SecuenciaFactura,tipo_factura_id:@op_e,secuencia:0)
    qa_insert(SecuenciaComprobante,tipo_factura_id:@tipo_e,secuencia:9000000000,referencia:'31',desde:9000000000,hasta:9000000010,fecha_compra:Date.new(2026,1,1),fecha_valida:Date.new(2027,12,31),estado:true,usado:false)
    @config = Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos:{vigente_desde:'2026-12-01',reconocimiento:'al_aceptar_dgii',fecha_contable:'fecha_documento',inventario:'al_aceptar_dgii',motivo:'QA'},actor:@actor)
    DgiiWorkerControl.pause!('QA aislada')
  end
  def teardown
    qa_teardown if defined?(@previous_accounting)
    %w[NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA USE_DGII_MICROSERVICE DGII_ENV].each { |k| ENV[k]=@env[k] } if @env
    travel_back
  end
  def payload
    ActionController::Parameters.new(idempotency_key:SecureRandom.uuid, FACTURA_DE:@op_e,tipo_factura_id:@tipo_e,
      tipo:'venta',serie:'electronica',condicion:'Crédito',fecha_equivalente:'2026-12-10',cliente_id:@cliente.id,
      divisa_id:@local.id,total_factura:100,itbis:0,descuento:0,Bruto:100,balance:100,
      detalle_facturas:[{articulo_id:@article.id,codigo:'QA',unidad:'Unidad',cantidad:1,cantidad_en_unidades:1,total:100,precio:100,costo:0,itbis:0,descuento_valor:0}])
  end
  def crear(p)
    DgiiServiceStatusPoller.stub(:refresh_snapshot,nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!,nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!,nil) { CabeceraFactura.create_factura(p,true) }
      end
    end
  end
  def terminal!(f,status)
    j=f.dgii_send_job
    j.update!(status:status,stage:'resolved',fiscal_status:status,sequence_status:'used',resolved_at:Time.current,track_ids:[])
    f.update_columns(dgii_fiscal_status:status,dgii_send_status:status,dgii_sequence_status:'used')
  end
  def test_accepted
    p=payload
    r=crear(p)
    assert r.status_valid,r.get_msgs.to_a.join(' | ')
    f=CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p[:idempotency_key]).record_id)
    rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    assert_equal ['pendiente',false,0,0],[rec.estado,f.estado?,@cliente.reload.balance.to_i,ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id).count]
    terminal!(f,'accepted')
    DgiiSendWorker.instance_variable_set(:@last_credit_note_reconciliation_at, nil)
    DgiiSendWorker.reconcile_credit_notes_if_due!
    Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id)
    assert_equal ['aplicado',true,100,1],[rec.reload.estado,f.reload.estado?,@cliente.reload.balance.to_i,ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id,estado:'procesada').count]
    assert crear(p).status_valid
    assert_equal 1,ReconocimientoVentaElectronica.where(cabecera_factura:f).count
  end
  def test_stock_reservation_and_worker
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
    p = payload
    r = crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
    assert_equal [5, 1], [@article.reload.existencia.to_i, Contabilidad::ReconocimientoVentaElectronica.reservado(@article.id).to_i]
    p2 = payload
    r2 = crear(p2); assert r2.status_valid, r2.get_msgs.to_a.join(' | ')
    f2 = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p2[:idempotency_key]).record_id)
    refute_equal f.numero_comprobante, f2.numero_comprobante
    assert_equal 2, Contabilidad::ReconocimientoVentaElectronica.reservado(@article.id).to_i
    terminal!(f2, 'rejected')
    too_many = payload
    too_many[:detalle_facturas][0][:cantidad] = 5
    too_many[:detalle_facturas][0][:cantidad_en_unidades] = 5
    rejected = crear(too_many)
    refute rejected.status_valid, 'No debe reservar más que la existencia disponible'
    assert_raises(Inventario::LedgerValorizado::Error) { Contabilidad::ReconocimientoVentaElectronica.validar_fecha_inventario!(@article.id, Date.current + 1.day) }
    terminal!(f,'accepted')
    DgiiSendWorker.instance_variable_set(:@last_credit_note_reconciliation_at, nil)
    DgiiSendWorker.reconcile_credit_notes_if_due!
    assert_equal [4, 40, 0], [@article.reload.existencia.to_i, SaldoInventarioValorizado.find(@article.id).valor_funcional.to_i,
      Contabilidad::ReconocimientoVentaElectronica.reservado(@article.id).to_i]
    assert_equal [10, 10], [qa_gl('factura_venta_costo_ventas',f).sum(:valor_debito_decimal).to_i, qa_gl('factura_venta_costo_ventas',f).sum(:valor_credito_decimal).to_i]
  end
  def test_rejected
    p=payload
    r=crear(p); assert r.status_valid,r.get_msgs.to_a.join(' | ')
    f=CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p[:idempotency_key]).record_id)
    rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    terminal!(f,'rejected')
    2.times { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id) }
    assert_equal ['rechazado',false,0,0],[rec.reload.estado,f.reload.estado?,@cliente.reload.balance.to_i,ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id).count]
  end
  def test_conditional
    p=payload
    r=crear(p); assert r.status_valid,r.get_msgs.to_a.join(' | ')
    f=CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p[:idempotency_key]).record_id)
    rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    terminal!(f,'accepted_conditional')
    Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id)
    assert_equal ['pendiente',false,0],[rec.reload.estado,f.reload.estado?,@cliente.reload.balance.to_i]
    key=SecureRandom.uuid
    a=Contabilidad::ReconocimientoVentaElectronica.reconsultar!(id:rec.id,clave:key,motivo:'QA',actor:@actor)
    b=Contabilidad::ReconocimientoVentaElectronica.reconsultar!(id:rec.id,clave:key,motivo:'QA',actor:@actor)
    assert_equal a.id,b.id
    assert_equal ['unknown','reconcile'],[f.dgii_send_job.reload.status,f.dgii_send_job.stage]
    assert_raises(Contabilidad::ReconocimientoVentaElectronica::Error) { Contabilidad::ReconocimientoVentaElectronica.reconsultar!(id:rec.id,clave:key,motivo:'otro',actor:@actor) }
  end
end
