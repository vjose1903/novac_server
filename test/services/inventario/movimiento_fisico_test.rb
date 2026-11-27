require 'test_helper'

class InventarioMovimientoFisicoTest < ActiveSupport::TestCase
  ArticuloStub = Struct.new(:existencia)

  test 'calcula entradas y salidas sobre el saldo del artículo' do
    articulo = ArticuloStub.new(BigDecimal('8.500000000001'))
    movimiento = { 'cantidad_en_unidades' => '2.250000000002' }

    assert_equal BigDecimal('10.750000000003'), Inventario::MovimientoFisico.send(:calcular_existencia, articulo, movimiento, '+')
    assert_equal BigDecimal('6.249999999999'), Inventario::MovimientoFisico.send(:calcular_existencia, articulo, movimiento, '-')
  end

  test 'normaliza fracciones a doce decimales y rechaza cantidades fuera de rango' do
    assert_equal BigDecimal('0.123456789124'), Inventario::MovimientoFisico.cantidad_normalizada('0.1234567891235')
    assert_raises(Inventario::MovimientoFisico::Error) { Inventario::MovimientoFisico.cantidad_normalizada('-0.1') }
    assert_raises(Inventario::MovimientoFisico::Error) { Inventario::MovimientoFisico.cantidad_normalizada('1000000000000000000') }
  end

  test 'rechaza una entrada cuyo saldo acumulado desborda el numeric físico' do
    articulo = ArticuloStub.new(BigDecimal('999999999999999999.999999999999'))
    movimiento = { 'cantidad_en_unidades' => '0.000000000001' }

    error = assert_raises(Inventario::MovimientoFisico::Error) do
      Inventario::MovimientoFisico.send(:calcular_existencia, articulo, movimiento, '+')
    end
    assert_includes error.message, 'existencia resultante excede'
  end

  test 'la sincronización calcula el delta y no vuelve a sumar el saldo objetivo' do
    assert_equal BigDecimal('2.25'), Inventario::MovimientoFisico.calcular_delta('8.5', '10.75')
    assert_equal BigDecimal('-2.25'), Inventario::MovimientoFisico.calcular_delta('10.75', '8.5')
    assert_equal BigDecimal('0'), Inventario::MovimientoFisico.calcular_delta('10.75', '10.75')
  end

  test 'el servicio evita conversiones Float en el cálculo de existencia física' do
    source = File.read(Rails.root.join('app/services/inventario/movimiento_fisico.rb'))

    assert_includes source, "require 'bigdecimal'"
    assert_includes source, 'BigDecimal(value.to_s)'
    refute_includes source, '.to_f'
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
