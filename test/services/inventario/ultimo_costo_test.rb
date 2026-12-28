require 'test_helper'

class UltimoCostoTest < ActiveSupport::TestCase
  test 'el prorrateo conserva el importe disponible tras compensar un tramo anterior' do
    original = Struct.new(:cantidad_base, :provisional_snapshot).new(3.to_d, 1.to_d)
    tramo = Struct.new(:cantidad_base, :provisional_snapshot).new(1.to_d, '0.333333'.to_d)
    motor = Inventario::UltimoCosto
    assert_equal '0.333334'.to_d, motor.disponible!(original, [tramo], 1)
    assert_equal '0.666667'.to_d, motor.disponible!(original, [tramo], 2)
    assert_raises(Inventario::UltimoCosto::Error) { motor.disponible!(original, [tramo], 3) }
  end

  test 'el motor no se habilita en producción por configuración de pruebas' do
    assert_equal false, Inventario::UltimoCosto::HABILITADO
  end
end
