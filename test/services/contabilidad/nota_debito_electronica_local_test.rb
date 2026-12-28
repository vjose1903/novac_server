require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class NotaDebitoElectronicaLocalTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  setup do
    skip 'Requiere una base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    @gate = ENV['NOVAC_NOTAS_DEBITO_ELECTRONICAS_LOCALES_HABILITADAS']
    @dgii = ENV['USE_DGII_MICROSERVICE']
    @dgii_env = ENV['DGII_ENV']
    ENV['NOVAC_NOTAS_DEBITO_ELECTRONICAS_LOCALES_HABILITADAS'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'
    ENV['DGII_ENV'] = '1'
    %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @tipo_nota = qa_insert(TipoFactura, key: 'nota_de_debito', descripcion: 'Nota crédito QA', referencia: '33', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @tipo_nota, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @tipo_nota, secuencia: 9000000000, referencia: '33',
      desde: 9000000000, hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    qa_template('nota_debito_venta', %w[ingreso_ventas cuenta_por_cobrar].map.with_index do |rol, i|
      { lado: i.zero? ? 'credito' : 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: rol }
    end)
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.configurar!(atributos: { vigente_desde: '2026-12-01',
      reconocimiento: 'al_aceptar_dgii', fecha_contable: 'fecha_documento', inventario: 'sin_movimiento', motivo: 'QA' }, actor: @actor, alcance: 'debito')
    DgiiWorkerControl.pause!('QA aislada')
  end

  teardown do
    qa_teardown if defined?(@previous_accounting)
    ENV['NOVAC_NOTAS_DEBITO_ELECTRONICAS_LOCALES_HABILITADAS'] = @gate
    ENV['USE_DGII_MICROSERVICE'] = @dgii
    ENV['DGII_ENV'] = @dgii_env
    %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    travel_back
  end

  def preparar
    factura = qa_venta
    detalle = factura.detalle_facturas.sole
    params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @tipo_nota, serie: 'electronica', fecha_equivalente: '2026-12-10', bruto: 25, itbis: 0, total: 25,
      facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 25, detalles_facturas_notas: [{
        articulo_id: @article.id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad', cantidad: 0,
        cantidad_origin: 0, cantidad_en_unidades: 0, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0, precio: 25, precio_real: 25, costo: 0, total: 25 }] }])
    DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
      DgiiSendWorker.stub(:process_direct_initial_job!, nil) do
        result = Nota.create_nota(params)
        refute result.status_valid
        assert_match(/quedó reservada/, result.get_msgs.to_a.join(' | '))
      end
    end
    request = Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: params[:idempotency_key])
    [factura, Nota.find(request.record_id), params]
  end

  def terminal!(nota, estado)
    nota.dgii_send_job.update!(status: estado, stage: 'resolved', fiscal_status: estado, sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    nota.update_columns(dgii_fiscal_status: estado, dgii_send_status: estado, dgii_sequence_status: 'used')
  end

  test 'aceptación aplica una vez y bloquea el saldo mientras está pendiente' do
    factura, nota, params = preparar
    reserva = ReservaNotaCreditoElectronicaLocal.find_by!(nota: nota)
    assert_equal [100, false, true], [factura.reload.balance.to_i, nota.estado?, Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.para_facturas?([factura.id])]
    terminal!(nota, 'accepted')
    r = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    assert_equal [125, true, 'aplicado'], [factura.reload.balance.to_i, nota.reload.estado?, reserva.reload.estado]
    assert_equal [25, 25], [qa_gl('nota_debito_venta', nota).sum(:valor_debito_decimal).to_i, qa_gl('nota_debito_venta', nota).sum(:valor_credito_decimal).to_i]
    assert Nota.create_nota(params).status_valid
  end

  test 'rechazo no modifica saldo ni contabiliza' do
    factura, nota, = preparar
    terminal!(nota, 'rejected')
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
    assert_equal [100, false, 'rechazado'], [factura.reload.balance.to_i, nota.reload.estado?, ReservaNotaCreditoElectronicaLocal.find_by!(nota: nota).estado]
    assert_not ContabilizacionAutomatica.exists?(origen_type: 'Nota', origen_id: nota.id, estado: 'procesada')
  end

  test 'aceptación condicional conserva reserva y reconsulta idempotente' do
    factura, nota, = preparar
    terminal!(nota, 'accepted_conditional')
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
    reserva = ReservaNotaCreditoElectronicaLocal.find_by!(nota: nota)
    clave = SecureRandom.uuid
    servicio = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal
    a = servicio.reconsultar!(id: reserva.id, clave: clave, motivo: 'QA', actor: @actor)
    b = servicio.reconsultar!(id: reserva.id, clave: clave, motivo: 'QA', actor: @actor)
    assert_equal a.id, b.id
    assert_equal [100, false, 'unknown', 'reconcile'], [factura.reload.balance.to_i, nota.reload.estado?, nota.dgii_send_job.reload.status, nota.dgii_send_job.stage]
    assert_raises(Contabilidad::ReconocimientoNotaCreditoElectronicaLocal::Error) { servicio.reconsultar!(id: reserva.id, clave: clave, motivo: 'Otro', actor: @actor) }
  end
  test 'reserva de débito bloquea recibo de cobro hasta rechazo' do
    factura, nota, = preparar
    detalles=[{cabecera_factura_id: factura.id, deposito: 10}]
    r=RecibosIngreso.send(:bloquear_facturas_recibo!, detalles, @cliente.id)
    refute r.status_valid
    assert_match(/nota electrónica local pendiente/,r.get_msgs.to_a.join(' '))
    terminal!(nota,'rejected')
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
    r=RecibosIngreso.send(:bloquear_facturas_recibo!, detalles, @cliente.id)
    assert r.status_valid, r.get_msgs.to_a.join(' ')
    assert_equal 100,factura.reload.balance.to_i
  end
end
