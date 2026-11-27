require 'test_helper'

class ArticuloStockCreationContractTest < ActiveSupport::TestCase
  test 'existencia inicial se registra después de persistir y no se asigna directo en alta' do
    source = File.read(Rails.root.join('app/models/articulo.rb'))
    initial_assignment = source.index("articulo.existencia                       = BigDecimal('0') if nuevo_articulo")
    save_parent = source.index('articulo.set_contenido_referencia_and_codigo()')
    stock_movement = source.index('Inventario::MovimientoFisico.aplicar(')

    assert initial_assignment
    assert save_parent
    assert stock_movement
    assert_operator initial_assignment, :<, save_parent
    assert_operator save_parent, :<, stock_movement
    assert_operator stock_movement, :<, source.index('articulo.reload', stock_movement)
    assert_includes source, 'Inventario::Ledger.lock!'
  end

  test 'existencia conserva un número en la respuesta JSON aunque el atributo sea decimal' do
    source = File.read(Rails.root.join('app/serializers/articulo_serializer.rb'))
    formulas = File.read(Rails.root.join('app/serializers/formulas_productos_terminado_serializer.rb'))

    assert_includes source, 'existencia: ->(articulo) { articulo.existencia&.to_f }'
    assert_includes source, 'Articulo.cantidades_calculadas(object).transform_values'
    assert_includes formulas, 'Articulo.cantidades_calculadas(combo).transform_values'
  end
end
