require 'test_helper'

class AperturaEfectivoDivisaTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'mapea la tabla pluralizada y la asociación de detalles' do
    assert_equal 'aperturas_efectivo_divisas', AperturaEfectivoDivisa.table_name

    detalles = AperturaEfectivoDivisa.reflect_on_association(:detalles)
    assert_equal 'AperturaEfectivoDivisaDetalle', detalles.class_name
    assert_equal 'apertura_efectivo_divisa_id', detalles.foreign_key
  end
end
