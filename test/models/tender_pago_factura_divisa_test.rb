require 'test_helper'
require 'ostruct'

class TenderPagoFacturaDivisaTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'compara la línea bancaria con débito nulo como cero y crédito decimal' do
    tender = TenderPagoFacturaDivisa.new
    linea_gl = OpenStruct.new(valor_debito: nil, valor_credito: BigDecimal('1740.250001'))

    assert_equal BigDecimal('0'), tender.send(:decimal_lado_gl, linea_gl.valor_debito, 6)
    assert_equal BigDecimal('1740.250001'), tender.send(:decimal_lado_gl, linea_gl.valor_credito, 6)
  end

  test 'rechaza un importe GL no numérico o no finito' do
    tender = TenderPagoFacturaDivisa.new

    assert_raises(ArgumentError) { tender.send(:decimal_lado_gl, 'invalid', 6) }
    assert_raises(ArgumentError) { tender.send(:decimal_lado_gl, 'NaN', 6) }
  end
end
