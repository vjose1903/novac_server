require 'test_helper'
require 'cgi'
require_relative '../support/cobros_helper'

# Filtros del modulo de recibos con entrada del usuario: parametrizados, sin inyeccion SQL, y los filtros legitimos siguen funcionando.
# Por HTTP real (token). Sin fixtures; transacciones reales.
class FiltrosRecibosSeguridadTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 5_000.0, balances_facturas: [5_000.0])
    @cliente.update_columns(nombre: 'Marta', apellido: "O'Brien Ñandú", estado: true)
    @facturas[0].update_columns(numero_comprobante: 'E320000099001', fecha_equivalente: Time.zone.local(2026, 12, 1, 10))
    res = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 100, mora: 0, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }]), true)
    assert res.status_valid, res.get_msgs.inspect
    @recibo = RecibosIngreso.where(cliente_id: @cliente.id).last
    @headers = @user.create_new_auth_token.merge('X-Empresa-Id' => EMPRESA_PRUEBA)
  end
  teardown { limpiar_cobros }

  def filtrar(arg)
    get "/recibos_ingresos/filtro/#{CGI.escape(arg.to_s).gsub('+', '%20')}", headers: @headers
    [response.status, (JSON.parse(response.body) rescue {})]
  end

  def ids(cuerpo)
    Array(cuerpo['data']).map { |r| r['id'] }
  end

  def conteo_tablas
    [RecibosIngreso.count, DetalleRecibo.count, CabeceraFactura.count, Cliente.count]
  end

  # --- Filtros legitimos --------------------------------------------------------------------------------------------------

  test 'filtros legitimos: por nombre, por apellido con comilla y unicode, por comprobante y sin distinguir mayusculas' do
    ['Marta', 'marta', "O'Brien", 'ñandú', 'ÑANDÚ', 'E320000099001', '99001', 'marta o'].each do |arg|
      estado, cuerpo = filtrar(arg)
      assert_equal 200, estado, "filtro #{arg.inspect}: #{cuerpo.inspect}"
      assert_includes ids(cuerpo), @recibo.id, "filtro #{arg.inspect} debe encontrar el recibo"
    end
  end

  test 'filtro sin coincidencias responde 409 con mensaje y sin datos' do
    estado, cuerpo = filtrar('zzzz-no-existe')
    assert_equal 409, estado
    assert_empty ids(cuerpo)
  end

  # --- Payloads maliciosos ------------------------------------------------------------------------------------------------

  PAYLOADS = [
    "'; DROP TABLE recibos_ingresos; --",
    "x') OR 1=1; DELETE FROM clientes; --",
    "' OR '1'='1",
    "' OR 1=1 --",
    "%' OR true OR '%'='",
    "\\'; SELECT pg_sleep(5); --",
    "'' UNION SELECT null,null,null --",
    'Ω☃😀\'";',
    "a\nb\tc",
    '%',
    '_'
  ].freeze

  test 'payloads maliciosos: no se inyecta (tablas intactas, sin error 500, sin devolver todo)' do
    antes = conteo_tablas
    PAYLOADS.each do |p|
      inicio = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      estado, cuerpo = filtrar(p)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - inicio, :<, 4, "#{p.inspect} no debe ejecutar pg_sleep"
      assert_includes [200, 409], estado, "#{p.inspect} => #{estado}"
      refute_includes ids(cuerpo), @recibo.id, "#{p.inspect} se tomo como condicion SQL y devolvio filas"
    end
    assert_equal antes, conteo_tablas
    assert ActiveRecord::Base.connection.table_exists?('recibos_ingresos')
  end

  test 'el modelo trata arrays y no-strings como texto sin romper (arg no string)' do
    [["a'b"], { 'x' => "'; DROP TABLE clientes; --" }, nil, 12_345].each do |arg|
      res = RecibosIngreso.filtrarRecibos(arg, {})
      refute res.status_valid && res.get_data.to_a.any? { |r| r.respond_to?(:id) && r.id == @recibo.id }
    end
    assert ActiveRecord::Base.connection.table_exists?('clientes')
  end

  # --- order del reporte de recibos (antes interpolado) ---------------------------------------------------------------------

  test 'reporte de recibos: order se limita a ASC/DESC; un valor malicioso no se ejecuta y ordena como el defecto' do
    params = { desde: '2026-01-01', hasta: '2027-12-31', tipo: 'detallado', search_by: Report::ReciboBuscarPor.por_cliente, cliente_id: @cliente.id }.with_indifferent_access
    otro = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 5, bruto: 5, mora: 0, fecha_equivalente: Time.zone.local(2026, 12, 2, 10), estado: true)
    otro.save!(validate: false)
    ascendente  = Reportes::Recibos::Recibos.get_recibos(params.merge(order: 'asc'))[:body].map { |r| r[:id] }
    descendente = Reportes::Recibos::Recibos.get_recibos(params.merge(order: 'DESC'))[:body].map { |r| r[:id] }
    assert_equal ascendente.reverse, descendente
    assert_equal ascendente, Reportes::Recibos::Recibos.get_recibos(params)[:body].map { |r| r[:id] } # sin order: igual que antes (ascendente)
    antes = conteo_tablas
    malicioso = Reportes::Recibos::Recibos.get_recibos(params.merge(order: 'desc; DROP TABLE recibos_ingresos; --'))[:body].map { |r| r[:id] }
    assert_equal ascendente, malicioso
    assert_equal antes, conteo_tablas
    assert_equal ascendente, Reportes::Recibos::Recibos.get_recibos(params.merge(order: "id; DROP TABLE x"))[:body].map { |r| r[:id] }
  ensure
    RecibosIngreso.where(id: otro&.id).delete_all
  end

  test 'DetalleRecibo.get_last_recibo_by_cabecera_factura no interpreta SQL en el id' do
    assert_equal @recibo.id, DetalleRecibo.get_last_recibo_by_cabecera_factura(@facturas[0].id).recibos_ingreso_id
    assert_nil DetalleRecibo.get_last_recibo_by_cabecera_factura("0 OR 1=1")
    assert_nil DetalleRecibo.get_last_recibo_by_cabecera_factura("#{@facturas[0].id + 1_000_000}; DROP TABLE recibos_ingresos")
    assert ActiveRecord::Base.connection.table_exists?('recibos_ingresos')
  end
end

# Reporte de recibos: totales exactos (BigDecimal) y contrato JSON numerico hacia el FE (BigDecimal no debe viajar como string).
class ReporteRecibosPrecisionTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 5_000.0, balances_facturas: [5_000.0])
    @cliente.update_columns(estado: true)
    @headers = @user.create_new_auth_token.merge('X-Empresa-Id' => EMPRESA_PRUEBA)
    [[0.1, 0.2, 0.3], [0.2, 0.1, 0.3], [33.33, 0.01, 33.34]].each_with_index do |(bruto, mora, total), i|
      r = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, bruto: bruto, mora: mora, total: total, numero_recibo: 900 + i, forma_pago: 'Efectivo',
                             fecha_equivalente: Time.zone.local(2026, 12, 2, 10 + i), estado: true)
      r.save!(validate: false)
    end
  end
  teardown do
    RecibosIngreso.where(cliente_id: @cliente.id).delete_all
    limpiar_cobros
  end

  def reporte(tipo)
    get '/reportes/custom/recibos', params: { tipo_reporte: 'recibos', tipo: tipo, search_by: Report::ReciboBuscarPor.por_cliente, cliente_id: @cliente.id, desde: '2026-12-01', hasta: '2026-12-31', order: 'asc' }, headers: @headers
    assert_response :success, response.body
    [JSON.parse(response.body), response.body]
  end

  test 'totales exactos y numericos (no string) en el JSON del reporte de recibos detallado' do
    json, crudo = reporte(Report::ReciboIngreso.detallado)
    tot = json # la totalizacion viaja plana: bruto, mora, total...
    assert_equal [33.63, 0.31, 33.94], [tot['bruto'], tot['mora'], tot['total']] # con Float la suma deja ruido binario
    [tot['bruto'], tot['mora'], tot['total']].each { |v| assert_kind_of Numeric, v }
    refute_match(/"(bruto|mora|total)":"/, crudo)
  end

  test 'detallado: la totalizacion del modelo (antes del round(2) de estructura_reporte, que enmascara el ruido) es exacta' do
    params = { desde: '2026-12-01', hasta: '2026-12-31', tipo: Report::ReciboIngreso.detallado, search_by: Report::ReciboBuscarPor.por_cliente, cliente_id: @cliente.id, order: 'asc' }.with_indifferent_access
    tot = Reportes::Recibos::Recibos.get_recibos(params)[:totalizacion]
    assert_equal [33.63, 0.31, 33.94], [tot[:bruto], tot[:mora], tot[:total]]
    [tot[:bruto], tot[:mora], tot[:total]].each { |v| assert_kind_of Float, v }
    # Con Float estas sumas dan 33.629999999999995 / 0.31000000000000005 / 33.940000000000005: el test detecta una regresion a Float.
  end

  test 'agrupado por dia: totales numericos y exactos' do
    json, crudo = reporte(Report::ReciboIngreso.agrupado)
    filas = json['contenido_reporte']
    assert_equal 1, filas.size
    assert_equal [33.63, 0.31, 33.94], [filas[0]['total_bruto'], filas[0]['total_mora'], filas[0]['total_general']]
    filas[0].slice('total_bruto', 'total_mora', 'total_general').values.each { |v| assert_kind_of Numeric, v }
    refute_match(/"total_(bruto|mora|general)":"/, crudo)
  end
end
