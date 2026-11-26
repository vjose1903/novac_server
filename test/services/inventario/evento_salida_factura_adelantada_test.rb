require 'test_helper'

class InventarioEventoSalidaFacturaAdelantadaTest < ActiveSupport::TestCase
  FacturaStub = Struct.new(:evento_salida_factura_adelantada)
  ConfiguracionStub = Struct.new(:evento_salida_factura_adelantada)

  test 'rechaza registrar una factura adelantada sin política configurada' do
    ConfiguracionInventarioCosteo.stub(:find_by, ConfiguracionStub.new(nil)) do
      assert_raises(Inventario::EventoSalidaFacturaAdelantada::Error) do
        Inventario::EventoSalidaFacturaAdelantada.capturar_para_factura!
      end
    end
  end

  test 'captura la política singleton para facturas nuevas' do
    ConfiguracionInventarioCosteo.stub(:find_by, ConfiguracionStub.new('al_facturar')) do
      assert_equal 'al_facturar', Inventario::EventoSalidaFacturaAdelantada.capturar_para_factura!
    end
  end

  test 'resuelve la salida usando el snapshot de la factura y no el valor global actual' do
    factura = FacturaStub.new('al_conducir')

    assert Inventario::EventoSalidaFacturaAdelantada.descuenta_al_conducir?(factura)
    assert_not Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(factura)
  end

  test 'rechaza snapshots desconocidos' do
    factura = FacturaStub.new('descontar_dos_veces')

    assert_raises(Inventario::EventoSalidaFacturaAdelantada::Error) do
      Inventario::EventoSalidaFacturaAdelantada.evento_de(factura)
    end
  end

  test 'acumula despachos parciales y rechaza superar el saldo pendiente' do
    detalle = Struct.new(:cantidad_en_unidades, :retirado).new(10, 3)

    assert_equal BigDecimal('7'), Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_despacho!(detalle, '4')
    assert_raises(Inventario::EventoSalidaFacturaAdelantada::Error) do
      Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_despacho!(detalle, '8')
    end
  end

  test 'resta el despacho anulado sin permitir retirar más unidades de las registradas' do
    detalle = Struct.new(:retirado).new(3)

    assert_equal BigDecimal('1'), Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_anulacion!(detalle, '2')
    assert_raises(Inventario::EventoSalidaFacturaAdelantada::Error) do
      Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_anulacion!(detalle, '4')
    end
  end
end
