require 'test_helper'

class CabeceraFacturaImportesTest < ActiveSupport::TestCase
  test 'valida importes de cabecera contra líneas usando tolerancia de un centavo' do
    params = payload_valido.merge(total_factura: '100.01', Bruto: '87.01')

    assert CabeceraFactura.send(:validar_consistencia_importes, params).status_valid

    params[:total_factura] = '100.02'
    response = CabeceraFactura.send(:validar_consistencia_importes, params)
    assert_not response.status_valid
    assert_includes response.get_msgs, 'La suma de los totales de líneas no coincide con total_factura.'
  end

  test 'rechaza discrepancias de ITBIS, descuentos y Bruto' do
    casos = [
      [:itbis, '17.00', 'La suma del ITBIS de líneas no coincide con el ITBIS de cabecera.'],
      [:descuento, '4.00', 'La suma de descuentos de líneas no coincide con el descuento de cabecera.'],
      [:Bruto, '86.00', 'Bruto debe ser igual a total_factura + descuento - itbis.']
    ]

    casos.each do |campo, valor, mensaje|
      response = CabeceraFactura.send(:validar_consistencia_importes, payload_valido.merge(campo => valor))

      assert_not response.status_valid
      assert_includes response.get_msgs, mensaje
    end
  end

  test 'suma las líneas que el frontend conserva y usa sus importes declarados en prefactura y defectuosos' do
    params = payload_valido.merge(
      pre_factura: 17,
      detalle_facturas: [
        { total: '100.00', itbis: '18.00', descuento_valor: '2.00' },
        { total: '10.00', itbis: '2.00', descuento_valor: nil, is_devuelto: true, is_defectuoso: false },
        { total: '5.00', itbis: '1.00', descuento_valor: '1.00', is_devuelto: true, is_defectuoso: true }
      ],
      total_factura: '105.00', itbis: '19.00', descuento: '3.00', Bruto: '89.00'
    )

    assert CabeceraFactura.send(:validar_consistencia_importes, params).status_valid
  end

  test 'rechaza valores ausentes o no numéricos y no trata nil de cabecera como cero' do
    params = payload_valido.merge(itbis: nil)
    response = CabeceraFactura.send(:validar_consistencia_importes, params)
    assert_not response.status_valid
    assert_includes response.get_msgs, 'Falta el importe itbis.'

    params = payload_valido.merge(detalle_facturas: [{ total: 'Infinity', itbis: '0', descuento_valor: nil }])
    response = CabeceraFactura.send(:validar_consistencia_importes, params)
    assert_not response.status_valid
    assert_includes response.get_msgs, 'El importe detalle 1: total debe ser un número finito.'
  end

  test 'rechaza inconsistencias al inicio del flujo de creación' do
    params = payload_valido.merge(total_factura: '99.00')

    response = CabeceraFactura.send(:validar_y_crear_factura, params, false)

    assert_not response.status_valid
    assert_includes response.get_msgs, 'La suma de los totales de líneas no coincide con total_factura.'
  end

  test 'rechaza inconsistencias al inicio de edición antes de cambiar balance o detalles' do
    params = payload_valido.merge(id: 1, condicion: 'Crédito', cliente_id: 9, total_factura: '99.00')
    valid_update = Response.new
    error_if_called = ->(*) { flunk 'No debe actualizar el balance ni cargar la factura antes de validar importes.' }

    response = nil
    CabeceraFactura.stub(:verificate_can_update_factura, valid_update) do
      CabeceraFactura.stub(:find_by_id, error_if_called) do
        Cliente.stub(:calculate_balance_cliente, error_if_called) do
          response = CabeceraFactura.updateFactura(params)
        end
      end
    end

    assert_not response.status_valid
    assert_includes response.get_msgs, 'La suma de los totales de líneas no coincide con total_factura.'
  end

  private

  def payload_valido
    {
      total_factura: '100.00', itbis: '18.00', descuento: '5.00', Bruto: '87.00',
      detalle_facturas: [{ total: '100.00', itbis: '18.00', descuento_valor: '5.00' }]
    }
  end
end
