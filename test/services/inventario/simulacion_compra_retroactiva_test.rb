require 'test_helper'
require 'minitest/mock'

class SimulacionCompraRetroactivaTest < ActiveSupport::TestCase
  Movimiento = Struct.new(:id, :fecha_efectiva, :tipo, :direccion, :cantidad_base, :costo_unitario_funcional,
    :valor_funcional, :reversa_de_id, :movimiento_venta_origen_id, :reversion_asignacion_regularizacion_faltante_id,
    :asignacion_faltante_nota_credito_id, :origen_type, :origen_id, :origen_detalle_type, :origen_detalle_id,
    :request_fingerprint, keyword_init: true)

  test 'reconstruye entradas y ventas a promedio móvil sin modificar la historia' do
    servicio = Inventario::SimulacionCompraRetroactiva.new
    original = { cantidad: 0.to_d, valor: 0.to_d }
    escenario = original.dup
    apertura = Movimiento.new(id: 1, tipo: 'apertura', direccion: 'entrada', cantidad_base: 10, costo_unitario_funcional: 10, valor_funcional: 100)
    venta = Movimiento.new(id: 2, tipo: 'venta', direccion: 'salida', cantidad_base: 5, costo_unitario_funcional: 10, valor_funcional: 50)
    [apertura].each { |m| servicio.send(:aplicar!, original, m, verificar: true); servicio.send(:aplicar!, escenario, m, verificar: false) }
    servicio.send(:sumar_compra!, escenario, 10.to_d, 200.to_d)
    assert_equal 50.to_d, servicio.send(:aplicar!, original, venta, verificar: true)
    assert_equal 75.to_d, servicio.send(:aplicar!, escenario, venta, verificar: false)
    assert_equal({ cantidad: 5.to_d, valor: 50.to_d }, original)
    assert_equal({ cantidad: 15.to_d, valor: 225.to_d }, escenario)
    assert_equal 50, venta.valor_funcional
  end

  test 'rechaza historia inconsistente y movimientos que requieren propagación adicional' do
    servicio = Inventario::SimulacionCompraRetroactiva.new
    venta = Movimiento.new(id: 2, tipo: 'venta', direccion: 'salida', cantidad_base: 2, valor_funcional: 99)
    assert_raises(Inventario::SimulacionCompraRetroactiva::Error) do
      servicio.send(:aplicar!, { cantidad: 10.to_d, valor: 100.to_d }, venta, verificar: true)
    end
    venta.tipo = 'transferencia_produccion'
    assert_raises(Inventario::SimulacionCompraRetroactiva::Error) { servicio.send(:validar_movimiento!, venta) }
  end
end
