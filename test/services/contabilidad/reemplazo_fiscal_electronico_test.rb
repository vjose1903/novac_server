require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class ReemplazoFiscalElectronicoTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  def setup
    skip 'Requiere base aislada' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    @env = ENV.to_h.slice('NOVAC_REEMPLAZO_FISCAL_ELECTRONICO_HABILITADO', 'USE_DGII_MICROSERVICE', 'DGII_ENV')
    ENV['NOVAC_REEMPLAZO_FISCAL_ELECTRONICO_HABILITADO'] = 'true'
    ENV['USE_DGII_MICROSERVICE'] = 'true'; ENV['DGII_ENV'] = '1'
    qa_setup
    ConfiguracionSistema.synchronize_firebase!(empresa_id: "qa-#{@token}", has_contabilidad: true)
    @fiscal = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Fiscal QA', referencia: '01', serie: 'normal')
    qa_insert(SecuenciaComprobante, tipo_factura_id: @fiscal, secuencia: 90_000_000, referencia: '01', desde: 90_000_000,
      hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    @fiscal_e = qa_insert(TipoFactura, key: 'factura_de_credito_fiscal', descripcion: 'Fiscal E QA', referencia: '31', serie: 'electronica')
    @op_e = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Crédito E QA', referencia: nil, serie: 'electronica')
    qa_insert(SecuenciaFactura, tipo_factura_id: @op_e, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @fiscal_e, secuencia: 9000000000, referencia: '31', desde: 9000000000,
      hasta: 9000000010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    Contabilidad::ReemplazoFiscalElectronico.configurar!(atributos: { vigente_desde: '2026-12-01', tratamiento: 'solo_identidad_fiscal', motivo: 'QA' }, actor: @actor)
    DgiiWorkerControl.pause!('QA aislada')
  end

  def teardown
    qa_teardown if defined?(@previous_accounting)
    %w[NOVAC_REEMPLAZO_FISCAL_ELECTRONICO_HABILITADO USE_DGII_MICROSERVICE DGII_ENV].each { |k| ENV[k] = @env[k] } if @env
    travel_back
  end

  def origen
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @tipo, tipo_factura_id: @fiscal,
      tipo: 'venta', serie: 'normal', condicion: 'Crédito', fecha_equivalente: Date.current.to_s, cliente_id: @cliente.id,
      divisa_id: @local.id, total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0 }])
    r = CabeceraFactura.create_factura(p, true)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
  end

  def crear(f, clave)
    DgiiServiceStatusPoller.stub(:refresh_snapshot, nil) do
      DgiiSendWorker.stub(:prepare_contingency_initial_job!, nil) do
        DgiiSendWorker.stub(:process_direct_initial_job!, nil) do
          Contabilidad::ReemplazoFiscalElectronico.crear!(factura_id: f.id, clave: clave, motivo: 'QA', actor: @actor)
        end
      end
    end
  end

  def terminal(r, estado)
    f = r.factura_fiscal
    f.dgii_send_job.update!(status: estado, stage: 'resolved', fiscal_status: estado, sequence_status: 'used', resolved_at: Time.current, track_ids: [])
    f.update_columns(dgii_fiscal_status: estado, dgii_send_status: estado, dgii_sequence_status: 'used')
  end

  test 'aceptación cambia solo la identidad fiscal y respeta replay' do
    f = origen; clave = SecureRandom.uuid; r = crear(f, clave)
    assert_equal r.id, crear(f, clave).id
    assert_equal [true, 100, false, 0], [f.reload.estado?, f.balance.to_i, r.factura_fiscal.estado?, r.factura_fiscal.balance.to_i]
    svc = Contabilidad::ReemplazoFiscalElectronico
    assert svc.pendiente?([f.id])
    assert_raises(Contabilidad::ReemplazoFiscalElectronico::Error) { svc.crear!(factura_id: f.id, clave: clave, motivo: 'Otro', actor: @actor) }
    assert_raises(Contabilidad::ReemplazoFiscalElectronico::Error) { crear(f, SecureRandom.uuid) }
    assert_raises(ActiveRecord::RecordNotSaved) { f.update!(balance: 99) }
    assert_raises(ActiveRecord::RecordNotSaved) { r.factura_fiscal.update!(balance: 1) }
    periodo = PeriodoFiscal.find(@period)
    detalle = DetallePeriodoFiscal.find_by!(periodo_fiscal_id: periodo.id)
    Contabilidad::TransicionMensualPeriodoFiscal::MESES.each { |mes| detalle[mes] = mes == 'diciembre' }
    mensual = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: periodo.id, mes: 12, accion: 'close_month', actor: @actor, motivo: 'QA')
    assert_match(/reemplazos fiscales pendientes/, assert_raises(Contabilidad::TransicionMensualPeriodoFiscal::ErrorTransicion) { mensual.send(:cerrar!, periodo, detalle, true) }.message)
    assert_match(/reemplazos fiscales pendientes/, assert_raises(Contabilidad::CierreAnual::ErrorCierre) { Contabilidad::CierreAnual.new.send(:validar_actividad_pendiente!, periodo) }.message)
    terminal(r, 'accepted_conditional')
    svc.reconciliar!(r.id)
    assert_equal 'pendiente', r.reload.estado
    consulta = SecureRandom.uuid
    a = svc.reconsultar!(id: r.id, clave: consulta, motivo: 'QA', actor: @actor)
    assert_equal a.id, svc.reconsultar!(id: r.id, clave: consulta, motivo: 'QA', actor: @actor).id
    terminal(r, 'accepted')
    2.times { Contabilidad::ReemplazoFiscalElectronico.reconciliar!(r.id) }
    assert_equal ['aplicado', true, 100, true], [r.reload.estado, f.reload.estado?, f.balance.to_i, f.is_ncf_modificado?]
    assert_equal r.factura_fiscal.numero_comprobante, Contabilidad::ReemplazoFiscalElectronico.ncf_vigente(f)
    assert_equal 0, ContabilizacionAutomatica.where(origen_type: 'CabeceraFactura', origen_id: r.factura_fiscal_id).count
    assert_equal 100, @cliente.reload.balance.to_i
    fiscal = Contabilidad::Fiscal::Documento.cargar!('CabeceraFactura', f.id)
    assert_equal r.factura_fiscal.numero_comprobante, fiscal['ncf']
    assert_raises(Contabilidad::Fiscal::Error) { Contabilidad::Fiscal::Documento.cargar!('CabeceraFactura', r.factura_fiscal_id) }
  end

  test 'rechazo y aceptación condicional conservan el original' do
    f = origen; r = crear(f, SecureRandom.uuid)
    terminal(r, 'accepted_conditional'); Contabilidad::ReemplazoFiscalElectronico.reconciliar!(r.id)
    assert_equal ['pendiente', false], [r.reload.estado, f.reload.is_ncf_modificado?]
    terminal(r, 'rejected'); Contabilidad::ReemplazoFiscalElectronico.reconciliar!(r.id)
    assert_equal ['rechazado', true, 100, false], [r.reload.estado, f.reload.estado?, f.balance.to_i, f.is_ncf_modificado?]
  end
end
