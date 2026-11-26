require 'test_helper'

class DetalleFacturaInventarioReversionTest < ActiveSupport::TestCase
  ArticuloStub = Struct.new(:existencia, :errors) do
    def update(attrs)
      self.existencia = attrs.fetch(:existencia)
      true
    end
  end

  DetalleStub = Struct.new(:articulo, :cantidad_en_unidades, :destroyed) do
    def destroy
      self.destroyed = true
      true
    end

    def errors
      []
    end
  end

  class FacturaStub
    attr_reader :tipo, :evento_salida_factura_adelantada

    def initialize(tipo, evento)
      @tipo = tipo
      @evento_salida_factura_adelantada = evento
    end

    def is_adelantada? = true
  end

  test 'preserva el detalle relacionado al anular una factura con conduces históricos' do
    articulo = ArticuloStub.new(7, [])
    detalle = DetalleStub.new(articulo, 3, false)
    factura = FacturaStub.new('venta', 'al_facturar')

    response = DetalleFactura.anular_detalles(detalle, factura, destruir: false)

    assert response.status_valid
    assert_equal 10, articulo.existencia
    assert_not detalle.destroyed
  end

  test 'una factura cuya salida ocurre al conducir no revierte la existencia al anularse' do
    articulo = ArticuloStub.new(7, [])
    detalle = DetalleStub.new(articulo, 3, false)
    factura = FacturaStub.new('venta', 'al_conducir')

    response = DetalleFactura.anular_detalles(detalle, factura, destruir: false)

    assert response.status_valid
    assert_equal 7, articulo.existencia
    assert_not detalle.destroyed
  end
end
