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

  # Valores REALES de la mora del reporte (estructurados, para que PDF y Excel los muestren): los del servidor, no los del cliente.
  test 'con mora expone porcentaje_mora y fecha_calculo_mora reales; coinciden con el sub_titulo y la fecha es la del servidor' do
    ['0', '1', '1.5', '2'].each do |pct|
      travel_to(Time.zone.local(2026, 12, 9, 10)) { pedir(porcentaje_mora: pct, fecha_calculo: '2026-01-01', fecha_calculo_mora: '2020-02-02') }
      assert_response :success
      cuerpo = JSON.parse(response.body)
      assert_equal pct.to_f, cuerpo['porcentaje_mora'], pct
      assert_equal '2026-12-09', cuerpo['fecha_calculo_mora'], 'la fecha es la del servidor (Date.current), no la que mande el cliente'
      esperado = pct.to_f == pct.to_f.to_i ? pct.to_f.to_i.to_s : pct
      assert_includes cuerpo['sub_titulo'], "Mora #{esperado}% calculada al 09/12/2026"
    end
  end

  test 'sin porcentaje_mora el servidor usa 2 y lo informa; sin mora no hay porcentaje ni fecha de mora' do
    travel_to(Time.zone.local(2026, 12, 9, 10)) { pedir({}) }
    assert_equal 2.0, JSON.parse(response.body)['porcentaje_mora']
    travel_to(Time.zone.local(2026, 12, 9, 10)) { pedir(include_mora: 'false', porcentaje_mora: '1.5') }
    assert_response :success
    cuerpo = JSON.parse(response.body)
    refute cuerpo.key?('porcentaje_mora')
    refute cuerpo.key?('fecha_calculo_mora')
    refute_match(/Mora \d/, cuerpo['sub_titulo'])
    refute cuerpo.key?('mora') && cuerpo['mora'].to_f.positive?
  end

  # Entre las 20:00 y las 24:00 de Santo Domingo en UTC ya es el dia siguiente: la fecha informada es Date.current (zona de la aplicacion).
  test 'noche en Santo Domingo (UTC ya es el dia siguiente): fecha_calculo_mora es la fecha local y coincide con el subtitulo y con la del calculo' do
    instante = Time.utc(2026, 12, 10, 2, 30) # 22:30 del 9/12 en America/Santo_Domingo (UTC-4)
    travel_to(instante) do
      assert_equal Date.new(2026, 12, 9), Date.current
      assert_equal Date.new(2026, 12, 10), Time.now.utc.to_date
      pedir(porcentaje_mora: '1.5')
    end
    assert_response :success
    cuerpo = JSON.parse(response.body)
    assert_equal '2026-12-09', cuerpo['fecha_calculo_mora']
    assert_includes cuerpo['sub_titulo'], 'calculada al 09/12/2026'
    assert_equal 1.5, cuerpo['porcentaje_mora']
  end
end
