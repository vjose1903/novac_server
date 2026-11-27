require 'test_helper'

class InventarioMovimientoFisicoTest < ActiveSupport::TestCase
  ArticuloStub = Struct.new(:existencia)

  test 'calcula entradas y salidas sobre el saldo del artículo' do
    articulo = ArticuloStub.new(8.5)
    movimiento = { 'cantidad_en_unidades' => '2.25' }

    assert_equal 10.75, Inventario::MovimientoFisico.send(:calcular_existencia, articulo, movimiento, '+')
    assert_equal 6.25, Inventario::MovimientoFisico.send(:calcular_existencia, articulo, movimiento, '-')
  end

  test 'permite stock negativo solo para venta marcada como vender sin inventario' do
    movimiento = { 'vende_sin_inventario' => true }

    assert Inventario::MovimientoFisico.send(:vende_sin_inventario?, movimiento, -1)
    assert_not Inventario::MovimientoFisico.send(:vende_sin_inventario?, movimiento, 0)
    assert_not Inventario::MovimientoFisico.send(:vende_sin_inventario?, {}, -1)
  end

  test 'el helper de compatibilidad delega el movimiento al servicio central' do
    response = Response.new
    movimiento = { 'articulo_id' => 4 }

    Inventario::MovimientoFisico.stub(:aplicar, response) do
      assert_same response, MovimientosInventario.movimientos_de_inventario(movimiento, '-', '26/11/2026', 'factura', {})
    end
  end

  test 'el modelo protege el historial de movimientos contra borrado físico' do
    movimiento = MovimientosInventario.new

    assert_not movimiento.destroy
    assert_includes movimiento.errors.full_messages.join(' '), 'no se pueden borrar'
  end
end
