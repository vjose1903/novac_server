require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class VentaConducesDiferidosElectronicaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  def setup
    skip 'Requiere base aislada' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 18, 12)
    @inventario_gate = ENV['NOVAC_TEST_AL_FACTURAR_CONDUCE_INDEPENDIENTE']
    ENV['NOVAC_TEST_AL_FACTURAR_CONDUCE_INDEPENDIENTE'] = '1'
    @gate = ENV['NOVAC_VENTA_CONDUCES_DIFERIDOS_ELECTRONICA_CONTABLE_HABILITADA']
    @dgii = ENV['USE_DGII_MICROSERVICE']; @dgii_env = ENV['DGII_ENV']
    ENV['NOVAC_VENTA_CONDUCES_DIFERIDOS_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'; ENV['DGII_ENV'] = '1'
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    preparar_conduce
    @tipo_e = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Fiscal QA', referencia: '31', serie: 'electronica')
    @op_e = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Crédito QA', referencia: '02', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @op_e, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @tipo_e, secuencia: 9000000000, referencia: '31', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: { vigente_desde: '2026-12-01', reconocimiento: 'al_aceptar_dgii',
      fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', motivo: 'QA' }, actor: @actor, alcance: 'conduces_diferidos')
    DgiiWorkerControl.pause!('QA aislada')
  end

  def teardown
    qa_teardown if defined?(@previous_accounting)
    ENV['NOVAC_TEST_AL_FACTURAR_CONDUCE_INDEPENDIENTE'] = @inventario_gate
    ENV['NOVAC_VENTA_CONDUCES_DIFERIDOS_ELECTRONICA_CONTABLE_HABILITADA'] = @gate
    ENV['USE_DGII_MICROSERVICE'] = @dgii; ENV['DGII_ENV'] = @dgii_env
    travel_back
  end

  def preparar_conduce
    @tipo = TipoFactura.find_by!(key: 'venta_credito').id
    tipo = qa_insert(TipoArticulo, descripcion: 'Bien QA', tipo: TipoArticuloType.venta_normal)
    @articulo = Articulo.find(qa_insert(Articulo, tipo_articulo_id: tipo, nombre: "Bien #{@token}",
      codigo: "B#{@token}", estado: true, existencia: 0, costo_principal: 10, precio_principal: 20, medida: 'Unidad'))
    @costo = qa_account(qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true), 'D', 'N', 'COSTO')
    @inventario = qa_account(@asset, 'D', 'R', 'INV')
    @transitoria = qa_account(@asset, 'D', 'R', 'TRANS')
    @cfg_inv = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: 'inventario', descripcion: 'Inventario',
      cuenta_contable_id: CuentaContable.find(@inventario).cuenta_control_id, has_individual: true, has_comun: false)
    @cfg_costo = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: 'costo_ventas', descripcion: 'Costo',
      cuenta_contable_id: CuentaContable.find(@costo).cuenta_control_id, has_individual: true, has_comun: false)
    { 'inventario' => [@inventario, @cfg_inv], 'costo_ventas' => [@costo, @cfg_costo] }.each do |key, (account, cfg)|
      qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Articulo',
        origen_entidad_id: @articulo.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: account, key: key, is_comun: false)
    end
    @costeo = ConfiguracionInventarioCosteo.create!(singleton_key: 'principal', revision: 1,
      itbis_recuperable: 'separar_credito_fiscal', cargos_indirectos: 'registrar_como_gasto',
      devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
      evento_salida_factura_adelantada: 'al_facturar', cogs_conduce_independiente: 'al_facturar')
    @opening = Inventario::Apertura.new
    apertura = @opening.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: 'opening', detalles: [{
      articulo_id: @articulo.id, cantidad_base: '10', costo_unitario_funcional: '10', existencia_snapshot: '0',
      articulo_updated_at_snapshot: @articulo.updated_at.iso8601(6) }] }, actor: @actor)
    @opening.aprobar!(apertura: apertura, request_key: 'opening-approve', actor: @actor)
    qa_insert(TipoFactura, key: 'conduce', descripcion: 'Conduce QA', referencia: '09', serie: 'normal').tap do |id|
      qa_insert(SecuenciaFactura, tipo_factura_id: id, secuencia: 0)
    end
    qa_template('conduce_independiente_costo_diferido', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'mercancia_entregada_no_facturada', cuenta_contable_id: @transitoria },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: @cfg_inv }
    ])
    qa_template('factura_venta_costo_conduce_independiente', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'documento', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'costo_ventas', configuracion_entidad_cuenta_id: @cfg_costo },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'documento', selector_tipo: 'cuenta_origen',
        selector_key: 'mercancia_entregada_no_facturada' }
    ])
  end

  def payload(id)
    ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @op_e, tipo_factura_id: @tipo_e,
      tipo: 'venta', serie: 'electronica', condicion: 'Crédito', fecha_equivalente: Date.current.to_s, cliente_id: @cliente.id,
      divisa_id: @local.id, total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @articulo.id, codigo: @articulo.codigo, unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 10, itbis: 0, descuento_valor: 0, asignaciones_conduces: [{ detalle_conduce_id: id, cantidad_base: 1 }] }])
  end

  def crear(p)
    DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) { CabeceraFactura.create_factura(p, true) }
      end
    end
  end

  test 'aceptación conserva salida y costo del conduce' do
    r = despachar('despacho'); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    d = CabeceraConduce.order(:id).last.detalle_conduces.sole
    p = payload(d.id); r = crear(p); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    f = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
    rec = ReconocimientoVentaElectronica.find_by!(cabecera_factura: f)
    assert_equal [8, false, 0], [@articulo.reload.existencia.to_i, f.estado?, @cliente.reload.balance.to_i]
    f.dgii_send_job.update!(status: 'accepted', stage: 'resolved', fiscal_status: 'accepted', sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    f.update_columns(dgii_fiscal_status: 'accepted', dgii_send_status: 'accepted', dgii_sequence_status: 'used')
    2.times { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id) }
    assert_equal ['aplicado', 8, 100], [rec.reload.estado, @articulo.reload.existencia.to_i, @cliente.reload.balance.to_i]
    asignacion = AsignacionConduceFactura.find_by!(detalle_factura_id: f.detalle_facturas.sole.id)
    assert_equal 'al_facturar_diferido', asignacion.modo_cogs
    gl = qa_gl('factura_venta_costo_conduce_independiente', asignacion)
    assert_equal [10, 10], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)]
    assert_equal @transitoria, gl.find_by!(rol_contable: 'mercancia_entregada_no_facturada').cuenta_contable_auxiliar_id
    assert_equal 80, SaldoInventarioValorizado.find(@articulo.id).valor_funcional
  end

  def despachar(key)
    CabeceraConduce.create_update_conduce({ idempotency_key: key, cliente_id: @cliente.id,
      fecha_equivalente: Date.current.to_s, detalle_conduces: [{ articulo_id: @articulo.id, cantidad: 2,
        cantidad_en_unidades: 2, unidad: 'Unidad' }] }.with_indifferent_access)
  end

  test 'rechazo libera asignación y condicional la conserva sin duplicar salida' do
    r=despachar('despacho-neg'); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    d=CabeceraConduce.order(:id).last.detalle_conduces.sole
    p=payload(d.id); r=crear(p); assert r.status_valid,r.get_msgs.to_a.join(' | ')
    f=CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p[:idempotency_key]).record_id)
    rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    %w[accepted_conditional rejected].each do |status|
      f.dgii_send_job.update!(status:status,stage:'resolved',fiscal_status:status,sequence_status:'used',resolved_at:Time.current,track_ids:[])
      f.update_columns(dgii_fiscal_status:status,dgii_send_status:status,dgii_sequence_status:'used')
      2.times { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id) }
      assert_equal [8,0,false], [@articulo.reload.existencia.to_i,@cliente.reload.balance.to_i,f.reload.estado?]
      assert_equal(status=='rejected' ? 'rechazado' : 'pendiente', rec.reload.estado)
    end
    assert_equal 0, ContabilizacionAutomatica.where(origen_type:'CabeceraFactura',origen_id:f.id,estado:'procesada').count
  end

  test 'no permite sobreasignar un despacho reservado y libera al rechazar' do
    r=despachar('despacho-reserva'); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    d=CabeceraConduce.order(:id).last.detalle_conduces.sole
    p=payload(d.id); r=crear(p); assert r.status_valid,r.get_msgs.to_a.join(' | ')
    f=CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p[:idempotency_key]).record_id)
    p2=payload(d.id); p2[:detalle_facturas][0][:cantidad]=2; p2[:detalle_facturas][0][:cantidad_en_unidades]=2
    p2[:detalle_facturas][0][:asignaciones_conduces][0][:cantidad_base]=2
    p2[:total_factura]=200; p2[:Bruto]=200; p2[:balance]=200; p2[:detalle_facturas][0][:total]=200
    r2=crear(p2); refute r2.status_valid, 'No debe duplicar cantidad asignada'
    rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
    f.dgii_send_job.update!(status:'rejected',stage:'resolved',fiscal_status:'rejected',sequence_status:'used',resolved_at:Time.current,track_ids:[])
    f.update_columns(dgii_fiscal_status:'rejected',dgii_send_status:'rejected',dgii_sequence_status:'used')
    Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id)
    assert_equal 'rechazado', rec.reload.estado
    r3=crear(p2); assert r3.status_valid, r3.get_msgs.to_a.join(' | ')
    assert_equal 8, @articulo.reload.existencia.to_i
    f3=CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p2[:idempotency_key]).record_id)
    a3=AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas:{cabecera_factura_id:f3.id}).sole
    assert_equal [20,20], [a3.valor_wac_asignado.to_i,a3.valor_funcional_reclasificacion.to_i]
  end
  test 'dos parciales aceptados consumen exactamente el diferido sin repetir WAC' do
    r=despachar('despacho-parcial'); assert r.status_valid, r.get_msgs.to_a.join(' | ')
    d=CabeceraConduce.order(:id).last.detalle_conduces.sole
    facturas=2.times.map do
      p=payload(d.id); r=crear(p); assert r.status_valid,r.get_msgs.to_a.join(' | ')
      CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type:'cabecera_factura',action:'create',idempotency_key:p[:idempotency_key]).record_id)
    end
    facturas.reverse_each do |f|
      f.dgii_send_job.update!(status:'accepted',stage:'resolved',fiscal_status:'accepted',sequence_status:'used',resolved_at:Time.current,track_ids:[])
      f.update_columns(dgii_fiscal_status:'accepted',dgii_send_status:'accepted',dgii_sequence_status:'used')
      rec=ReconocimientoVentaElectronica.find_by!(cabecera_factura:f)
      2.times { Contabilidad::ReconocimientoVentaElectronica.reconciliar!(rec.id) }
      assert_equal 'aplicado',rec.reload.estado
    end
    asignaciones=AsignacionConduceFactura.where(detalle_conduce_id:d.id)
    assert_equal [20,20], [asignaciones.sum(:valor_wac_asignado).to_i, asignaciones.sum(:valor_funcional_reclasificacion).to_i]
    assert_equal [8,80,200], [@articulo.reload.existencia.to_i,SaldoInventarioValorizado.find(@articulo.id).valor_funcional.to_i,@cliente.reload.balance.to_i]
    assert_equal 2,ContabilizacionAutomatica.where(origen_type:'AsignacionConduceFactura',origen_id:asignaciones.ids,evento_key:'factura_venta_costo_conduce_independiente',estado:'procesada').count
  end
end
