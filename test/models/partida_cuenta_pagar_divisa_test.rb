require 'test_helper'
require 'ostruct'

class PartidaCuentaPagarDivisaTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'compara línea CxP de débito con crédito nulo como cero' do
    partida = PartidaCuentaPagarDivisa.new
    linea_gl = OpenStruct.new(valor_debito: BigDecimal('1740.250001'), valor_credito: nil)

    assert_equal BigDecimal('1740.250001'), partida.send(:decimal_lado_gl, linea_gl.valor_debito, 6)
    assert_equal BigDecimal('0'), partida.send(:decimal_lado_gl, linea_gl.valor_credito, 6)
  end

  test 'rechaza importes GL no numéricos o no finitos' do
    partida = PartidaCuentaPagarDivisa.new

    assert_raises(ArgumentError) { partida.send(:decimal_lado_gl, 'invalid', 6) }
    assert_raises(ArgumentError) { partida.send(:decimal_lado_gl, 'NaN', 6) }
  end
end
