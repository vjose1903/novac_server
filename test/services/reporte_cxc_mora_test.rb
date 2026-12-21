require 'test_helper'
require_relative '../support/cobros_helper'

# Reporte de cuentas por cobrar por cliente con mora: el servidor calcula la mora con MoraCalculator (BigDecimal),
# con el balance ACTUAL de cada factura y la fecha de hoy. Transacciones reales, sin fixtures.
class ReporteCxcMoraTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 100_000.0, balances_facturas: [49_350.0, 1_000.0, 0.0, 2_000.0])
    @cliente.update_columns(estado: true)
    fecha = Time.zone.local(2026, 12, 1, 10)
    @facturas.each { |f| f.update_columns(fecha_equivalente: fecha, numero_comprobante: "E32#{f.id}") }
    @facturas[0].update_columns(fecha_vencimiento: Time.zone.local(2026, 12, 2, 12))
    @facturas[1].update_columns(fecha_vencimiento: Time.zone.local(2026, 12, 2, 12))
    @facturas[2].update_columns(fecha_vencimiento: Time.zone.local(2026, 12, 2, 12), pagada: true)
    @facturas[3].update_columns(fecha_vencimiento: nil)
    previo = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 121_400, fecha_equivalente: Time.zone.local(2026, 11, 19, 10), estado: true)
    previo.save!(validate: false)
    DetalleRecibo.new(recibos_ingreso_id: previo.id, cabecera_factura_id: @facturas[0].id, deposito: 121_400.0, mora: 0.0, balance_anterior_factura: 170_750.0, balance_factura: 49_350.0, is_ultimo: true).save!(validate: false)
  end
  teardown { limpiar_cobros }

  def usuario_reporte
    Thread.current[:current_user] = @user
  end

  def reporte(extra = {})
    params = { tipo: Report::CxC.por_cliente, cliente_id: @cliente.id, include_pagadas: 'true', include_mora: 'true',
               desde: '2026-12-01', hasta: '2026-12-01', empresa_id: EMPRESA_PRUEBA }.merge(extra).with_indifferent_access
    usuario_reporte
    travel_to(Time.zone.local(2026, 12, 8, 10)) { Reporte.get_cuentas_cobrar(params) }
  end

  def fila(resultado, factura)
    resultado[:body].find { |f| f['id'] == factura.id }
  end

  test 'caso real 191.03 por la ruta del reporte, con total_calculado y totales' do
    r = reporte
    assert_equal 191.03, fila(r, @facturas[0])['total_mora']
    assert_equal 49_541.03, fila(r, @facturas[0])['total_calculado']
  end

  test 'T42: el porcentaje configurable cambia el resultado y 0 no genera mora' do
    assert_equal 95.52, fila(reporte(porcentaje_mora: '1'), @facturas[0])['total_mora']
    assert_equal 143.27, fila(reporte(porcentaje_mora: 1.5), @facturas[0])['total_mora']
    assert_equal 191.03, fila(reporte(porcentaje_mora: '2'), @facturas[0])['total_mora']
    assert_equal 0.0, fila(reporte(porcentaje_mora: 0), @facturas[0])['total_mora']
    assert_equal 49_350.0, fila(reporte(porcentaje_mora: 0), @facturas[0])['total_calculado']
  end

  test 'el valor por defecto es 2 y no hay 2 fijo oculto: 1 da otro resultado que el defecto' do
    refute_equal fila(reporte, @facturas[0])['total_mora'], fila(reporte(porcentaje_mora: '1'), @facturas[0])['total_mora']
  end

  test 'factura sin pagos: mora sobre el vencimiento' do
    # vence 2/12, hoy 8/12 => 6 dias; 1000 * 2% * 6 / 31 = 3.87
    f = fila(reporte, @facturas[1])
    assert_equal [], f['pagos']
    assert_equal 3.87, f['total_mora']
    assert_equal 1003.87, f['total_calculado']
  end

  test 'balance 0 (incluida pagada): sin mora' do
    f = fila(reporte, @facturas[2])
    assert_equal 0.0, f['total_mora']
    assert_equal 0.0, f['total_calculado']
  end

  test 'vencimiento nulo: sin mora ni excepcion' do
    f = fila(reporte, @facturas[3])
    assert_equal 0.0, f['total_mora']
    assert_equal 2000.0, f['total_calculado']
  end

  test 'pagos NULL en la fila: el calculo no falla' do
    mora, calculado = Reporte.mora_factura({ 'total_pendiente' => 1000.0, 'fecha_vencimiento' => Time.zone.local(2026, 12, 2), 'pagos' => nil }, BigDecimal('2'), Date.new(2026, 12, 8))
    assert_equal BigDecimal('3.87'), mora
    assert_equal BigDecimal('1003.87'), calculado
    mora, = Reporte.mora_factura({ 'total_pendiente' => nil, 'fecha_vencimiento' => 'basura', 'pagos' => [nil] }, BigDecimal('2'), Date.new(2026, 12, 8))
    assert_equal BigDecimal('0'), mora
  end

  test 'paridad con MoraCalculator para cada factura' do
    r = reporte
    @facturas.each do |f|
      f.reload
      pagos = MoraCalculator.pagos_desde_detalles(DetalleRecibo.where(cabecera_factura_id: f.id).includes(:recibos_ingreso))
      esperado = MoraCalculator.call(balance: f.balance, fecha_vencimiento: f.fecha_vencimiento, porcentaje: 2, pagos: pagos, fecha_calculo: Date.new(2026, 12, 8)).mora
      assert_equal esperado.to_f, fila(r, f)['total_mora'], "factura #{f.id}"
    end
  end

  test 'totales: mora y total_general salen de las filas (BigDecimal) y total_general == suma de total_calculado' do
    r = reporte
    assert_equal 194.9, r[:totalizacion][:mora]
    assert_equal r[:body].sum { |f| BigDecimal(f['total_calculado'].to_s) }.round(2).to_f, r[:totalizacion][:total_general]
    assert_equal 52_544.9, r[:totalizacion][:total_general]
  end

  test 'el subtitulo aclara que la mora es al dia de hoy con el balance actual' do
    assert_includes reporte[:sub_t], 'Mora 2% calculada al 08/12/2026 con el balance actual'
    assert_includes reporte(porcentaje_mora: '1.5')[:sub_t], 'Mora 1.5%'
  end

  test 'sin include_mora no hay mora ni campos de mora' do
    r = reporte(include_mora: 'false')
    refute fila(r, @facturas[0]).key?('total_mora')
    refute r[:totalizacion].key?(:mora)
  end

  test 'porcentaje invalido: 409 controlado; valido o sin mora: nil' do
    ['3', '2.5', '-1', 'abc', 'NaN', 'Infinity', '1e1'].each do |valor|
      res = Reporte.validar_mora_cxc({ tipo: Report::CxC.por_cliente, include_mora: true, porcentaje_mora: valor, empresa_id: EMPRESA_PRUEBA }.with_indifferent_access)
      assert_equal HTTP_STATUS_CODE[:conflict], res.get_status, valor
      assert_equal 'porcentaje_mora_invalido', res.get_data[:codigo]
    end
    ['0', '1', '1.5', '2', 2, nil, ''].each do |valor|
      assert_nil Reporte.validar_mora_cxc({ tipo: Report::CxC.por_cliente, include_mora: true, porcentaje_mora: valor, empresa_id: EMPRESA_PRUEBA }.with_indifferent_access), valor.inspect
    end
    assert_nil Reporte.validar_mora_cxc({ tipo: Report::CxC.por_cliente, include_mora: false, porcentaje_mora: '9', empresa_id: EMPRESA_PRUEBA }.with_indifferent_access)
  end

  # Oraculo independiente (Rational, half-up): mora = balance * pct/100 * dias / dias_del_mes - abonos a mora (minimo 0).
  def oraculo(balance, dias, dias_mes, abonos = 0, pct = 2)
    generada = Rational(balance) * pct * dias / (100 * dias_mes)
    [(generada - abonos), 0].max.round(2, half: :up).to_f
  end

  def factura_con_pagos(balance, vencimiento, pagos)
    f = registrar(CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: @cliente.id, balance: balance, total_factura: balance,
                                      estado: true, pagada: false, tipo: 'venta', fecha_equivalente: Time.zone.local(2026, 12, 1, 10), fecha_vencimiento: vencimiento))
    @facturas << f
    pagos.each do |fecha, deposito, mora|
      recibo = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: deposito + mora, fecha_equivalente: fecha, estado: true)
      recibo.save!(validate: false)
      DetalleRecibo.new(recibos_ingreso_id: recibo.id, cabecera_factura_id: f.id, deposito: deposito, mora: mora, balance_anterior_factura: balance + deposito, balance_factura: balance, is_ultimo: true).save!(validate: false)
    end
    f
  end

  test 'los pagos mueven la base: abono a capital posterior al vencimiento, solo-mora que se descuenta y base futura' do
    venc = Time.zone.local(2026, 11, 10, 12)
    capital = factura_con_pagos(1000.0, venc, [[Time.zone.local(2026, 11, 25, 10), 500.0, 0.0]])
    solo_mora = factura_con_pagos(1000.0, venc, [[Time.zone.local(2026, 11, 20, 10), 100.0, 0.0], [Time.zone.local(2026, 11, 28, 10), 0.0, 5.0]])
    base_futura = factura_con_pagos(1000.0, venc, [[Time.zone.local(2026, 12, 15, 10), 100.0, 0.0]])
    r = reporte
    # hoy 08/12 (31 dias). Base 25/11 => 13 dias; base 20/11 => 18 dias menos 5 de mora pagada; base 15/12 futura => 0.
    assert_equal oraculo(1000, 13, 31), fila(r, capital)['total_mora']
    assert_equal 8.39, fila(r, capital)['total_mora']
    assert_equal oraculo(1000, 18, 31, 5), fila(r, solo_mora)['total_mora']
    assert_equal 6.61, fila(r, solo_mora)['total_mora']
    assert_equal 0.0, fila(r, base_futura)['total_mora']
    # Sin los pagos el resultado seria otro (28 dias desde el vencimiento): 18.06.
    refute_equal oraculo(1000, 28, 31), fila(r, capital)['total_mora']
  end

  test 'control negativo: un 2% fijo sobre el balance no coincide con el resultado a 1%' do
    fijo = (BigDecimal('49350') * 2 * 6 / (100 * 31)).round(2).to_f
    refute_equal fijo, fila(reporte(porcentaje_mora: '1'), @facturas[0])['total_mora']
    refute_equal 604.94, fila(reporte, @facturas[0])['total_mora']
  end
end
