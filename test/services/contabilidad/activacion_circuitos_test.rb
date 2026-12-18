require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class ActivacionCircuitosTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'activación FX coordinada acepta solo venta normal a crédito' do
    fx = Divisa.find(qa_insert(Divisa, nombre: "USD #{@token}", simbolo: 'US$', code: 'USD', estado: true, is_principal: false))
    gates = Contabilidad::FeatureGateMonedaExtranjera
    habilitado = ENV['NOVAC_VENTAS_FX_HABILITADAS'] == 'true'
    assert_equal [habilitado] * 5, %i[VENTAS_FX_HABILITADAS PARTIDAS_CXC_FX_HABILITADAS
      PARTIDAS_CXC_FACTURAS_FX_HABILITADAS PARTIDAS_CXC_COBROS_FX_HABILITADAS RECIBOS_FX_HABILITADOS].map { |k| gates.const_get(k) }
    base = { tipo: 'venta', condicion: 'Crédito', serie: SerieFactura.normal, divisa_id: fx.id }
    assert_equal(habilitado ? nil : gates::MENSAJE_VENTA_BLOQUEADA, gates.mensaje_bloqueo_venta(params: base))
    [{ condicion: 'Contado' }, { serie: SerieFactura.electronica }, { is_external: true },
      { is_adelantada: true }, { is_nota: true }, { pre_factura: 'QA' }, { cotizacion: 'QA' }].each do |cambio|
      assert gates.mensaje_bloqueo_venta(params: base.merge(cambio)).present?, cambio.inspect
    end
    assert_nil gates.mensaje_bloqueo_venta(params: base.merge(divisa_id: @local.id, condicion: 'Contado'))
    actual = CabeceraFactura.new(tipo: 'venta', divisa_id: fx.id, condicion: 'Crédito', serie: SerieFactura.normal, is_external: true)
    assert gates.mensaje_bloqueo_venta(params: {}, factura_actual: actual).present?
  end

  test 'conduce al facturar requiere opt-in explícito o el opt-in exclusivo de test' do
    esperado = ENV['NOVAC_CONDUCE_INDEPENDIENTE_AL_FACTURAR_HABILITADO'] == 'true' ||
      (Rails.env.test? && ENV['NOVAC_TEST_AL_FACTURAR_CONDUCE_INDEPENDIENTE'] == '1')
    assert_equal esperado, ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
  end
end
