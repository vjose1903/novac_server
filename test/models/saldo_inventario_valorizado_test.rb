require 'test_helper'

class SaldoInventarioValorizadoTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'mapea la tabla real y usa articulo_id para CRUD' do
    assert_equal 'saldos_inventario_valorizados', SaldoInventarioValorizado.table_name
    assert_equal 'articulo_id', SaldoInventarioValorizado.primary_key

    tipo = TipoArticulo.create!(descripcion: "Tipo WAC #{SecureRandom.hex(4)}", tipo: TipoArticuloType.venta_normal)
    articulo = Articulo.create!(
      tipo_articulo: tipo,
      nombre: "Artículo WAC #{SecureRandom.hex(4)}",
      estado: true,
      costo_principal: 58,
      precio_principal: 100,
      existencia: 0,
      medida: 'Unidad',
      vendido_en: 'Unidad'
    )

    saldo = SaldoInventarioValorizado.create!(
      articulo: articulo, cantidad_base: 10, valor_funcional: 580, costo_promedio_funcional: 58
    )
    assert_equal articulo.id, saldo.id
    assert_equal BigDecimal('580'), SaldoInventarioValorizado.find(articulo.id).valor_funcional

    saldo.update!(cantidad_base: 8, valor_funcional: 464)
    assert_equal BigDecimal('8'), SaldoInventarioValorizado.find_by!(articulo_id: articulo.id).cantidad_base

    saldo.destroy!
    refute SaldoInventarioValorizado.exists?(articulo_id: articulo.id)
  end
end
