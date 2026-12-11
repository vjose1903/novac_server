require 'test_helper'
require 'minitest/mock'
require 'ostruct'

class DetalleNotaCreditoCompraTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'expone el articulo heredado desde la linea original para el ledger WAC' do
    detalle = DetalleNotaCreditoCompra.new
    detalle_factura = OpenStruct.new(articulo_id: 42, articulo: OpenStruct.new(id: 42), cabecera_factura: nil)

    detalle.stub(:detalle_factura, detalle_factura) do
      assert_equal 42, detalle.articulo_id
      assert_equal 42, detalle.articulo.id
    end
  end
end
