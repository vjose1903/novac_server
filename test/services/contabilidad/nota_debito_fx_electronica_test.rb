require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class NotaDebitoFxElectronicaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  setup do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    @env = ENV.to_h.slice('NOVAC_NOTAS_DEBITO_FX_ELECTRONICAS_HABILITADAS', 'NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA',
      'USE_DGII_MICROSERVICE', 'DGII_ENV')
    ENV['NOVAC_NOTAS_DEBITO_FX_ELECTRONICAS_HABILITADAS'] = 'true'
    ENV['NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'
    ENV['DGII_ENV'] = '1'
    %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @fx = Divisa.find(qa_insert(Divisa, nombre: 'USD QA', simbolo: 'US$', code: 'USD', estado: true, is_principal: false))
    cfg = qa_insert(ConfiguracionMonedaExtranjera, version: 1, vigente_desde: Date.new(2026, 1, 1), motivo: 'QA',
      user_creacion_id: @actor.id, publicada_at: Time.current)
    qa_insert(PoliticaMonedaExtranjera, configuracion_moneda_extranjera_id: cfg, evento_key: 'factura_venta', fuente_tasa: 'captura_manual')
    Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: { vigente_desde: '2026-12-01',
      reconocimiento: 'al_aceptar_dgii', fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', motivo: 'QA' },
      actor: @actor, alcance: 'fx')
    @tipo = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Crédito QA', referencia: '31', serie: 'electronica')
    @op = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Crédito QA', referencia: '02', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @op, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @tipo, secuencia: 9000000000, referencia: '31', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    @nota_tipo = qa_insert(TipoFactura, key: 'nota_de_debito', descripcion: 'Nota débito QA', referencia: '33', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @nota_tipo, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @nota_tipo, secuencia: 9000000000, referencia: '33', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    qa_template('nota_debito_venta', %w[ingreso_ventas cuenta_por_cobrar].map.with_index do |rol, i|
      { lado: i.zero? ? 'credito' : 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: rol }
    end)
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.configurar!(atributos: { vigente_desde: '2026-12-01',
      reconocimiento: 'al_aceptar_dgii', fecha_contable: 'fecha_documento', inventario: 'sin_movimiento',
      tasa: 'historica_factura', representacion_fiscal: 'una_unidad_ajuste', evidencia_autorizacion_fiscal: 'QA-REF',
      motivo: 'QA' }, actor: @actor, alcance: 'debito_fx')
    DgiiWorkerControl.pause!('QA aislada')
  end

  teardown do
    qa_teardown if defined?(@previous_accounting)
    if @env
      %w[NOVAC_NOTAS_DEBITO_FX_ELECTRONICAS_HABILITADAS NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA USE_DGII_MICROSERVICE DGII_ENV].each { |k| ENV[k] = @env[k] }
    end
    %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    travel_back
  end

  def preparar_nota
    venta = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @op, tipo_factura_id: @tipo,
      tipo: 'venta', serie: 'electronica', condicion: 'Crédito', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id,
      divisa_id: @fx.id, tasa_manual: '58', total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, calcular_itbis: false, descuento_valor: 0 }])
    DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) do
          r = CabeceraFactura.create_factura(venta, true)
          assert r.status_valid, r.get_msgs.to_a.join(' | ')
          factura = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura',
            action: 'create', idempotency_key: venta[:idempotency_key]).record_id)
          factura.dgii_send_job.update!(status: 'accepted', stage: 'resolved', fiscal_status: 'accepted',
            sequence_status: 'used', resolved_at: Time.current, track_ids: [])
          factura.update_columns(dgii_fiscal_status: 'accepted', dgii_send_status: 'accepted', dgii_sequence_status: 'used')
          Contabilidad::ReconocimientoVentaElectronica.reconciliar!(ReconocimientoVentaElectronica.find_by!(cabecera_factura: factura).id)
          factura.reload
          detalle = factura.detalle_facturas.sole
          params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
            tipo_factura_id: @nota_tipo, serie: 'electronica', fecha_equivalente: '2026-12-10', bruto: 25, itbis: 0, total: 25,
            facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 25, detalles_facturas_notas: [{
              articulo_id: @article.id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad', cantidad: 0,
              cantidad_origin: 0, cantidad_en_unidades: 0, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0,
              precio: 25, precio_real: 25, costo: 0, total: 25 }] }])
          result = Nota.create_nota(params)
          assert_match(/quedó reservada/, result.get_msgs.to_a.join(' | '))
          request = Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: params[:idempotency_key])
          return factura, Nota.find(request.record_id), params
        end
      end
    end
  end

  test 'aceptación aplica débito FX una sola vez a tasa histórica' do
    factura, nota, params = preparar_nota
    nota.dgii_send_job.update!(status: 'accepted', stage: 'resolved', fiscal_status: 'accepted', sequence_status: 'used',
      resolved_at: Time.current, track_ids: [])
    nota.update_columns(dgii_fiscal_status: 'accepted', dgii_send_status: 'accepted', dgii_sequence_status: 'used')
    servicio = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal
    r = servicio.reconciliar!(nota.id)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    assert_equal [125, 25, 1450], [factura.reload.balance.to_i,
      PartidaCuentaCobrarDivisa.find_by!(origen_type: 'Nota', origen_id: nota.id, evento: 'nota_debito').importe_divisa.to_i,
      PartidaCuentaCobrarDivisa.find_by!(origen_type: 'Nota', origen_id: nota.id, evento: 'nota_debito').importe_funcional.to_i]
    assert Nota.create_nota(params).status_valid
    assert_equal 1, ContabilizacionAutomatica.where(evento_key: 'nota_debito_venta', origen_type: 'Nota', origen_id: nota.id).count
    fiscal = Contabilidad::Fiscal::NotaVentaFx.new.validar!(nota)
    assert_equal ['1.0', '58.0', '1450.0'], %i[cantidad tasa total_dop].map { |k| fiscal[k] }
    assert_equal 0, nota.facturas_aplicadas.first.detalles_facturas_notas.first.cantidad_en_unidades.to_d
    gl = qa_gl('nota_debito_venta', nota)
    assert_equal [1450, 1450], [gl.sum(:valor_debito_decimal).to_i, gl.sum(:valor_credito_decimal).to_i]
    assert_raises(Inventario::Idempotency::Conflict) { Nota.send(:validate_nota_cancellation_scope!, nota) }
  end

  test 'rechazo y aceptación condicional conservan saldos sin duplicar efectos' do
    factura, nota, = preparar_nota
    nota.dgii_send_job.update!(status: 'rejected', stage: 'resolved', fiscal_status: 'rejected', sequence_status: 'used',
      resolved_at: Time.current, track_ids: [])
    nota.update_columns(dgii_fiscal_status: 'rejected', dgii_send_status: 'rejected', dgii_sequence_status: 'used')
    Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.reconciliar!(nota.id)
    assert_equal [100, false, 'rechazado'], [factura.reload.balance.to_i, nota.reload.estado?,
      ReservaNotaCreditoElectronicaLocal.find_by!(nota: nota).estado]
    assert_not PartidaCuentaCobrarDivisa.exists?(origen_type: 'Nota', origen_id: nota.id)

    factura, nota, = preparar_nota
    nota.dgii_send_job.update!(status: 'accepted_conditional', stage: 'resolved', fiscal_status: 'accepted_conditional',
      sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    nota.update_columns(dgii_fiscal_status: 'accepted_conditional', dgii_send_status: 'accepted_conditional', dgii_sequence_status: 'used')
    servicio = Contabilidad::ReconocimientoNotaCreditoElectronicaLocal
    servicio.reconciliar!(nota.id)
    reserva = ReservaNotaCreditoElectronicaLocal.find_by!(nota: nota)
    clave = SecureRandom.uuid
    a = servicio.reconsultar!(id: reserva.id, clave: clave, motivo: 'QA', actor: @actor)
    b = servicio.reconsultar!(id: reserva.id, clave: clave, motivo: 'QA', actor: @actor)
    assert_equal a.id, b.id
    assert_equal [100, false, 'pendiente'], [factura.reload.balance.to_i, nota.reload.estado?, reserva.reload.estado]
    assert_not PartidaCuentaCobrarDivisa.exists?(origen_type: 'Nota', origen_id: nota.id)
  end
end
