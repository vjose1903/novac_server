require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class ConversionInformativaElectronicaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  setup do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    @env = ENV.to_h.slice('NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA', 'NOVAC_CONVERSION_INFORMATIVA_ELECTRONICA_HABILITADA', 'USE_DGII_MICROSERVICE', 'DGII_ENV')
    ENV['NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA'] = 'true'
    ENV['NOVAC_CONVERSION_INFORMATIVA_ELECTRONICA_HABILITADA'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'
    ENV['DGII_ENV'] = '1'
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @tipo_e = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Fiscal QA', referencia: '31', serie: 'electronica')
    @op_e = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Venta crédito QA', referencia: '02', serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @op_e, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @tipo_e, secuencia: 9000000000, referencia: '31', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    Contabilidad::ReconocimientoVentaElectronica.configurar!(atributos: { vigente_desde: '2026-12-01',
      reconocimiento: 'al_aceptar_dgii', fecha_contable: 'fecha_documento', inventario: 'al_aceptar_dgii', motivo: 'QA' }, actor: @actor)
    Contabilidad::ConversionInformativa.configurar!(atributos: { vigente_desde: '2026-12-01',
      tratamiento: 'conservar_origen_sin_efectos', motivo: 'QA' }, actor: @actor)
    DgiiWorkerControl.pause!('QA aislada')
    tipo = qa_insert(TipoFactura, key: 'cotizacion', descripcion: 'cotizacion', referencia: '00', serie: 'normal')
    @origen = CabeceraFactura.create!(tipo: 'cotizacion', tipo_factura_id: tipo, serie: 'normal', estado: true,
      cliente_id: @cliente.id, user_id: @actor.id, divisa_id: @local.id, fecha_equivalente: Date.current,
      total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 0)
    qa_insert(DetalleFactura, cabecera_factura_id: @origen.id, articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad',
      cantidad: 1, cantidad_en_unidades: 1, total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0)
  end

  teardown do
    qa_teardown if defined?(@previous_accounting)
    %w[NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA NOVAC_CONVERSION_INFORMATIVA_ELECTRONICA_HABILITADA USE_DGII_MICROSERVICE DGII_ENV].each { |k| ENV[k] = @env[k] } if @env
    travel_back
  end

  def crear
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @op_e, tipo_factura_id: @tipo_e,
      tipo: 'venta', serie: 'electronica', condicion: 'Crédito', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id,
      divisa_id: @local.id, cotizacion: @origen.id, total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1,
        cantidad_en_unidades: 1, total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0 }])
    r = DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) { CabeceraFactura.create_factura(p, true) }
      end
    end
    return r unless r.status_valid
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
  end

  def resolver(factura, estado)
    factura.dgii_send_job.update!(status: estado, stage: 'resolved', fiscal_status: estado, sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    factura.update_columns(dgii_fiscal_status: estado, dgii_send_status: estado, dgii_sequence_status: 'used')
    Contabilidad::ReconocimientoVentaElectronica.reconciliar!(ReconocimientoVentaElectronica.find_by!(cabecera_factura: factura).id)
  end

  test 'aceptación consolida una sola vez sin modificar origen' do
    anterior = @origen.reload.attributes
    factura = crear
    assert_instance_of CabeceraFactura, factura, factura.respond_to?(:get_msgs) ? factura.get_msgs.to_a.join(' | ') : nil
    assert_equal 'pendiente', ReservaConversionInformativa.find_by!(destino: factura).estado
    assert_not ConversionInformativa.exists?(origen_id: @origen.id)
    assert_not CabeceraFactura.payFactura(@origen.id, { 'deposito' => 100 }, true).status_valid
    detalle = @origen.detalle_facturas.first
    assert_not detalle.update(total: 99)
    assert_not detalle.destroy
    assert_not @origen.detalle_facturas.build(articulo: @article, cantidad_en_unidades: 1).save
    resolver(factura, 'accepted')
    resolver(factura, 'accepted')
    assert_equal 'aplicada', ReservaConversionInformativa.find_by!(destino: factura).estado
    assert_equal 1, ConversionInformativa.where(origen_id: @origen.id).count
    assert_equal anterior, @origen.reload.attributes
    assert_not detalle.reload.update(total: 99)
    assert_equal 100, @cliente.reload.balance.to_i
  end

  test 'rechazo libera la reserva y condicional la conserva' do
    factura = crear
    assert_instance_of CabeceraFactura, factura, factura.respond_to?(:get_msgs) ? factura.get_msgs.to_a.join(' | ') : nil
    resolver(factura, 'accepted_conditional')
    assert_equal 'pendiente', ReservaConversionInformativa.find_by!(destino: factura).estado
    resolver(factura, 'rejected')
    assert_equal 'rechazada', ReservaConversionInformativa.find_by!(destino: factura).estado
    assert_not ConversionInformativa.exists?(origen_id: @origen.id)
    assert_equal 0, @cliente.reload.balance.to_i
    assert_not Contabilidad::ConversionInformativa.origen_protegido?(@origen.id)
  end
end
