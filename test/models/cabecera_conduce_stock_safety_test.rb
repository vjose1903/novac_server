require 'test_helper'

class CabeceraConduceStockSafetyTest < ActiveSupport::TestCase
  test 'detecta detalles de conduce omitidos en una edición' do
    payload = [{ 'id' => '10' }, { 'id' => '12' }, { 'cantidad' => 1 }]

    assert_equal [11], [10, 11, 12] - CabeceraConduce.send(:detalle_ids_enviados, payload)
  end

  test 'permite reemplazar atributos sin eliminar detalles persistidos' do
    payload = [{ 'id' => '10' }, { 'id' => '11' }, { 'cantidad' => 1 }]

    assert_empty [10, 11] - CabeceraConduce.send(:detalle_ids_enviados, payload)
  end

  test 'detecta y rechaza IDs de detalle pertenecientes a otro conduce' do
    payload = [{ 'id' => '10' }, { 'id' => '99' }]

    assert_equal [99], CabeceraConduce.send(:detalle_ids_ajenos, [10, 11], payload)
  end

  test 'detecta IDs de detalle repetidos en el mismo payload' do
    payload = [{ 'id' => '10' }, { 'id' => '10' }]

    assert_equal [10], CabeceraConduce.send(:ids_detalle_duplicados, payload)
  end
end
