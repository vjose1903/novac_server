require 'test_helper'
require_relative '../support/cobros_helper'

# El 409 controlado de porcentaje_mora por el endpoint real (autenticado con token). Sin fixtures.
class ReportesCxcMoraControllerTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 0.0, balances_facturas: [1000.0])
    @headers = @user.create_new_auth_token
  end
  teardown { limpiar_cobros }

  def pedir(extra)
    get '/reportes/custom/cuentas_cobrar', params: { tipo_reporte: 'cuentas_cobrar', tipo: Report::CxC.por_cliente, cliente_id: @cliente.id,
                                                    include_mora: 'true', desde: '2026-12-01', hasta: '2026-12-01' }.merge(extra), headers: @headers.merge('X-Empresa-Id' => EMPRESA_PRUEBA)
  end

  test 'porcentaje_mora invalido responde 409 porcentaje_mora_invalido' do
    pedir(porcentaje_mora: '3')
    assert_response :conflict
    cuerpo = JSON.parse(response.body)
    assert_equal 'porcentaje_mora_invalido', cuerpo.dig('data', 'codigo')
    assert_match(/porcentaje de mora/, cuerpo.to_json)
  end

  test 'control negativo: porcentaje valido no responde 409' do
    pedir(porcentaje_mora: '1.5')
    assert_response :success
  end
end
