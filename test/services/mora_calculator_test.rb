require 'test_helper'

class MoraCalculatorTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  VECTORES = JSON.parse(File.read(Rails.root.join('test/fixtures/files/mora_vectores.json')))

  def calcular(entrada)
    MoraCalculator.call(
      balance: entrada['balance'], fecha_vencimiento: entrada['fecha_vencimiento'], porcentaje: entrada['porcentaje'],
      pagos: entrada['pagos'], usa_mora: entrada.fetch('usa_mora', true), fecha_calculo: entrada['fecha_calculo']
    )
  end

  def esperado_de(resultado)
    {
      'mora' => format('%.2f', resultado.mora), 'fecha_base' => resultado.fecha_base&.iso8601,
      'dias_retraso' => resultado.dias_retraso, 'dias_mes' => resultado.dias_mes,
      'mora_generada' => format('%.2f', resultado.mora_generada), 'abonos_a_mora' => format('%.2f', resultado.abonos_a_mora)
    }
  end

  VECTORES['casos'].each do |caso|
    test "vector comun #{caso['id']}" do
      assert_equal caso['esperado'], esperado_de(calcular(caso['entrada']))
    end
  end

  test 'caso real 191.03 y total a liquidar 49,541.03' do
    r = MoraCalculator.call(balance: 49_350.0, fecha_vencimiento: '2026-12-02', porcentaje: 2, fecha_calculo: '2026-12-08',
                            pagos: [{ id: 1, fecha_equivalente: '2026-11-19', deposito: 121_400.0, mora: 0.0 }])
    assert_equal BigDecimal('191.03'), r.mora
    assert_equal Date.new(2026, 12, 2), r.fecha_base
    assert_equal 6, r.dias_retraso
    assert_equal 31, r.dias_mes
    assert_equal BigDecimal('49541.03'), BigDecimal('49350') + r.mora
  end

  test 'devuelve BigDecimal y no muta los pagos de entrada' do
    pagos = [{ id: 3, fecha_equivalente: '2026-12-05', deposito: 100, mora: 0 }, { id: 1, fecha_equivalente: '2026-11-15', deposito: 100, mora: 0 }]
    copia = Marshal.load(Marshal.dump(pagos))
    r = MoraCalculator.call(balance: 1000, fecha_vencimiento: '2026-11-01', porcentaje: 2, fecha_calculo: '2026-12-08', pagos: pagos)
    assert_equal copia, pagos
    assert_kind_of BigDecimal, r.mora
  end

  test 'fechas nulas o invalidas no lanzan excepcion' do
    [nil, '', 'abc', '2026-02-30', '1970-13-01', 12_345, {}].each do |venc|
      r = MoraCalculator.call(balance: 1000, fecha_vencimiento: venc, porcentaje: 2, fecha_calculo: '2026-12-08')
      assert_equal 0, r.mora
      assert_nil r.fecha_base
    end
  end

  test 'entradas numericas invalidas no dividen entre cero ni fallan' do
    [nil, '', 'abc', 0, -2].each do |pct|
      assert_equal 0, MoraCalculator.call(balance: 1000, fecha_vencimiento: '2026-12-01', porcentaje: pct, fecha_calculo: '2026-12-08').mora
    end
    [nil, '', 'abc', 0, -5].each do |bal|
      assert_equal 0, MoraCalculator.call(balance: bal, fecha_vencimiento: '2026-12-01', porcentaje: 2, fecha_calculo: '2026-12-08').mora
    end
  end

  test 'acepta Date, Time y TimeWithZone como fechas' do
    fecha = Time.use_zone('America/Santo_Domingo') { Time.zone.local(2026, 12, 8, 23, 30) }
    r = MoraCalculator.call(balance: 49_350, fecha_vencimiento: Date.new(2026, 12, 2), porcentaje: 2, fecha_calculo: fecha)
    assert_equal BigDecimal('191.03'), r.mora
  end

  test 'fecha de calculo por defecto es hoy' do
    r = MoraCalculator.call(balance: 1000, fecha_vencimiento: '2000-01-01', porcentaje: 2)
    assert_operator r.dias_retraso, :>, 0
    assert_equal 0, MoraCalculator.call(balance: 1000, fecha_vencimiento: '2999-01-01', porcentaje: 2).mora
  end

  test 'acepta objetos con metodos (detalles de recibo) y orden determinista por id' do
    detalle = Struct.new(:id, :fecha_equivalente, :deposito, :mora)
    pagos = [detalle.new(6, '2026-12-02', 100.0, 0.0), detalle.new(5, '2026-12-02', 0.0, 40.0)]
    r = MoraCalculator.call(balance: 77_500, fecha_vencimiento: '2026-11-20', porcentaje: 2, fecha_calculo: '2026-12-12', pagos: pagos)
    assert_equal BigDecimal('500.00'), r.mora
    assert_equal BigDecimal('0'), r.abonos_a_mora
  end

  test 'pagos_desde_detalles toma la fecha equivalente y el id del recibo' do
    recibo = Struct.new(:fecha_equivalente).new(Date.new(2026, 12, 5))
    detalle = Struct.new(:id, :recibos_ingreso_id, :recibos_ingreso, :deposito, :mora).new(9, 77, recibo, 10.5, 2.0)
    assert_equal [{ id: 77, fecha_equivalente: Date.new(2026, 12, 5), deposito: 10.5, mora: 2.0 }], MoraCalculator.pagos_desde_detalles([detalle])
  end

  test 'redondeo half-up exacto sin errores binarios' do
    r = MoraCalculator.call(balance: 10, fecha_vencimiento: '2026-11-10', porcentaje: 1.5, fecha_calculo: '2026-11-11')
    assert_equal BigDecimal('0.01'), r.mora
  end

  test 'valores no finitos (NaN/Infinity) se tratan como invalidos sin excepcion' do
    base = { fecha_vencimiento: '2026-12-02', porcentaje: 2, fecha_calculo: '2026-12-08' }
    ['NaN', 'Infinity', '-Infinity', Float::NAN, Float::INFINITY, BigDecimal('NaN'), BigDecimal('Infinity')].each do |malo|
      assert_equal 0, MoraCalculator.call(**base, balance: malo).mora
      assert_equal 0, MoraCalculator.call(**base.merge(porcentaje: malo), balance: 1000).mora

      r = MoraCalculator.call(**base, balance: 49_350, pagos: [{ id: 1, fecha_equivalente: '2026-12-05', deposito: malo, mora: malo }])
      assert_equal BigDecimal('191.03'), r.mora
      assert_equal Date.new(2026, 12, 2), r.fecha_base
      assert_equal 0, r.abonos_a_mora
      assert r.mora.finite?
    end
  end

  test 'fecha_calculo explicita invalida no cae a hoy: sin mora y sin excepcion' do
    ['2026-02-30', '', 'abc', 123].each do |fecha|
      r = MoraCalculator.call(balance: 1000, fecha_vencimiento: '2000-01-01', porcentaje: 2, fecha_calculo: fecha)
      assert_equal 0, r.mora
      assert_equal 0, r.dias_mes
      assert_equal Date.new(2000, 1, 1), r.fecha_base
    end
  end
end
