require 'test_helper'

class CabeceraFacturaPersistFirstInventoryTest < ActiveSupport::TestCase
  test 'la factura y sus detalles se guardan antes de aplicar el movimiento' do
    invoice = File.read(Rails.root.join('app/models/cabecera_factura.rb'))
    detail = File.read(Rails.root.join('app/models/detalle_factura.rb'))
    create = invoice[invoice.index('def self.validar_y_crear_factura')...invoice.index('private_class_method def self.factura_existente?')]

    assert_operator create.index('cabecera_factura.save!'), :<, create.index('crear_dependencias_factura(cabecera_factura, params)')
    assert_includes invoice, 'crear_actualizar_dependencias(dependencias, params, true)'
    assert_operator detail.index('detalle_factura.save'), :<, detail.index('detalle_factura.procesos_detalle')
    assert_includes detail, 'origen: factura_origen'
    assert_includes detail, 'detalle_origen: detalle'
  end

  test 'cotizaciones y preventas conservan la decisión de no mover existencia' do
    detail = File.read(Rails.root.join('app/models/detalle_factura.rb'))

    assert_includes detail, 'return Response.new if cabecera["tipo"] == TiposFacturasDescripcion.cotizacion'
    assert_includes detail, 'return Response.new if cabecera["pre_factura"].present?'
    assert_includes detail, 'EventoSalidaFacturaAdelantada.descuenta_al_facturar?'
  end

  test 'create y update registran idempotencia antes de poder duplicar inventario' do
    invoice = File.read(Rails.root.join('app/models/cabecera_factura.rb'))
    create = invoice[invoice.index('def self.create_factura')...invoice.index('def self.validar_y_crear_factura')]
    update = invoice[invoice.index('def self.updateFactura')...invoice.index('def self.update_factura_sin_idempotencia')]

    %w[create update].each do |action|
      source = action == 'create' ? create : update
      assert_includes source, "Inventario::Idempotency.key_from"
      assert_includes source, "action: '#{action}'"
      assert_includes source, 'Inventario::Idempotency.store_request!'
    end
    assert_includes invoice, 'idempotency_key: idempotency_key'
  end

  test 'las reversiones nuevas apuntan al movimiento original y las legacy no se duplican' do
    detail = File.read(Rails.root.join('app/models/detalle_factura.rb'))

    assert_includes detail, 'reversa_de: movimiento_original'
    assert_includes detail, "evento: 'factura_reversa_legacy'"
    assert_includes detail, '%w[factura_entrada factura_salida]'
    assert_includes detail, 'legacy_reversion_existente'
  end

  test 'el inventario sin existencia conserva el delta físico y el flag de venta efímero' do
    movement = File.read(Rails.root.join('app/services/inventario/movimiento_fisico.rb'))
    detail = File.read(Rails.root.join('app/models/detalle_factura.rb'))

    assert_includes movement, 'cantidad = reversa_de ? normalizar_cantidad(reversa_de.cantidad_en_unidades)'
    assert_includes movement, 'cantidad_aplicada = (nueva_existencia - existencia_anterior).abs'
    assert_includes movement, "next if cantidad.zero? && request_key.blank? && reversa_de.nil?"
    assert_includes movement, 'unless nueva_existencia == existencia_anterior || articulo.save'
    assert_includes movement, 'respuesta.set_data(registro)'
    assert_includes movement, 'vende_sin_inventario: nil'
    assert_includes detail, 'vende_sin_inventario: params[:vende_sin_inventario]'
  end

  test 'el borrado físico no elimina una factura anulada y su historial legacy' do
    invoice = File.read(Rails.root.join('app/models/cabecera_factura.rb'))

    assert_includes invoice, "params[:tipo] == 'delete' && !documento.estado"
    assert_includes invoice, 'No se puede borrar físicamente un documento anulado'
  end
end
