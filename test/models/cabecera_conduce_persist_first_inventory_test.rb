require 'test_helper'

class CabeceraConducePersistFirstInventoryTest < ActiveSupport::TestCase
  test 'cabecera y detalles se guardan antes de aplicar movimientos' do
    header = File.read(Rails.root.join('app/models/cabecera_conduce.rb'))
    detail = File.read(Rails.root.join('app/models/detalle_conduce.rb'))
    create = header[header.index('def self.create_update_conduce')...header.index('# =========================================================================================================================================================', header.index('def self.create_update_conduce'))]

    assert_operator create.index('Inventario::Ledger.lock!'), :<, create.index('CabeceraConduce.lock.find_by')
    assert_operator create.index('conduce.save'), :<, create.index('DetalleConduce.crear_actualizar_detalle_conduce')
    assert_operator detail.index('detalle_conduce.save'), :<, detail.index('detalle_conduce.procesos_detalle')
    assert_operator detail.index('detalle_conduce.cabecera_conduce       = padre if is_save'), :<, detail.index('detalle_conduce.valid?')
    assert_includes detail, 'origen: padre'
    assert_includes detail, 'detalle_origen: self'
  end

  test 'alta y edición usan receipts idempotentes y el mismo contenido no repite movimientos' do
    header = File.read(Rails.root.join('app/models/cabecera_conduce.rb'))
    create = header[header.index('def self.create_update_conduce')...header.index('# =========================================================================================================================================================', header.index('def self.create_update_conduce'))]

    assert_includes create, 'Inventario::Idempotency.key_from'
    assert_includes create, 'Inventario::Idempotency.find_request!'
    assert_includes create, 'Inventario::Idempotency.store_request!'
    assert_includes create, "action: operation"
    assert_includes create, 'idempotency_key: "#{operation}:#{idempotency_key}"'
  end

  test 'al facturar registra cantidad física cero y al conducir registra salida' do
    detail = File.read(Rails.root.join('app/models/detalle_conduce.rb'))
    advanced_flow = detail[detail.index('def procesos_detalle')...detail.index('# ===================================================================================================================================================', detail.index('def procesos_detalle'))]
    cancel_flow = detail[detail.index('def procesoAnularConduceDetalle')...detail.index('def revertir_movimiento_activo!')]

    assert_includes detail, "cantidad_fisica = evento == 'al_conducir' ? cantidad_en_unidades : BigDecimal('0')"
    assert_includes detail, "evento: evento == 'al_conducir' ? evento : 'conduce_documental'"
    assert_operator advanced_flow.index('self.evento_salida_factura_adelantada = evento'), :<, advanced_flow.index('unless save')
    assert_operator advanced_flow.index('unless save'), :<, advanced_flow.index('registrar_movimiento_fisico(')
    assert_includes cancel_flow, 'validar_evento!(evento_salida_factura_adelantada)'
    assert_includes detail, 'detalle_factura.retirado = retirado_despues'
    assert_includes detail, 'EventoSalidaFacturaAdelantada.retirado_despues_de_anulacion!'
  end

  test 'un conduce ligado a factura normal es documental y no duplica la salida de factura' do
    detail = File.read(Rails.root.join('app/models/detalle_conduce.rb'))
    documentary_event = detail.index("evento: 'conduce_documental_factura'")
    generic_stock_event = detail.index("res_movimiento = registrar_movimiento_fisico(\n      cantidad_en_unidades")

    assert_includes detail, "evento: 'conduce_documental_factura'"
    assert_includes detail, "BigDecimal('0')"
    assert_includes detail, 'No se puede asociar un conduce a una factura anulada.'
    assert_includes detail, 'El artículo del conduce debe coincidir con el artículo de la factura.'
    assert_operator documentary_event, :<, generic_stock_event
  end

  test 'un conduce anulado no puede reactivarse mediante edición' do
    header = File.read(Rails.root.join('app/models/cabecera_conduce.rb'))

    assert_includes header, 'if conduce.persisted? && !conduce.estado?'
    assert_includes header, 'No se puede editar un conduce anulado.'
  end

  test 'anulación enlaza reversa, descuenta retirado y rechaza la segunda anulación' do
    header = File.read(Rails.root.join('app/models/cabecera_conduce.rb'))
    detail = File.read(Rails.root.join('app/models/detalle_conduce.rb'))

    assert_includes header, "res.add_msg('El conduce ya fue anulado.')"
    assert_includes detail, 'reversa_de: movimiento'
    assert_includes detail, 'detalle_factura.retirado = retirado_despues'
    assert_includes detail, "evento: 'conduce_reversa'"
  end

  test 'no repone la cantidad solicitada a ciegas cuando un conduce histórico no tiene movimiento fuente' do
    detail = File.read(Rails.root.join('app/models/detalle_conduce.rb'))
    cancel = detail[detail.index('def revertir_movimiento_conduce!')...detail.index('def movimiento_conduce_activo')]
    edit = detail[detail.index('def revertir_movimiento_activo!')...detail.index('private')]

    assert_includes cancel, "elsif evento == 'al_facturar'"
    assert_includes cancel, 'La salida pertenece a la factura'
    assert_includes cancel, 'No se puede anular este conduce histórico'
    assert_includes edit, 'No se puede editar este conduce histórico'
    assert_not_includes cancel, 'MovimientosInventario.movimientos_de_inventario'
  end

  test 'despachos parciales usan precisión decimal de doce posiciones' do
    migration = File.read(Rails.root.join('db/migrate/20261127140000_use_decimal_conduce_dispatch_quantities.rb'))
    schema = File.read(Rails.root.join('db/schema.rb'))
    factura_schema = schema[schema.index('create_table "detalle_facturas"')...schema.index('create_table "detalle_recibos"')]

    assert_includes migration, ':retirado, :decimal, precision: 30, scale: 12'
    assert_includes migration, ':detalle_facturas, :cantidad_en_unidades, :decimal, precision: 30, scale: 12'
    assert_includes migration, ':detalle_conduces, :cantidad_en_unidades, :decimal, precision: 30, scale: 12'
    assert_includes migration, "using: 'cantidad_en_unidades::numeric(30,12)'"
    assert_match(/t\.decimal "cantidad_en_unidades", precision: 30, scale: 12/, factura_schema)
  end

  test 'serializers mantienen cantidades físicas como número para el frontend' do
    invoice_serializer = File.read(Rails.root.join('app/serializers/detalle_factura_serializer.rb'))
    conduce_serializer = File.read(Rails.root.join('app/serializers/detalle_conduce_serializer.rb'))

    assert_includes invoice_serializer, 'object.cantidad_en_unidades&.to_f'
    assert_includes invoice_serializer, 'object.retirado&.to_f'
    assert_includes conduce_serializer, 'cantidad_en_unidades: ->(_record) { serializer.cantidad_en_unidades }'
    assert_includes conduce_serializer, 'object.cantidad_en_unidades&.to_f'
  end

  test 'detalle de factura valida cantidad en unidades como valor positivo' do
    invoice_detail = File.read(Rails.root.join('app/models/detalle_factura.rb'))

    assert_includes invoice_detail, 'validates :cantidad_en_unidades, presence:'
    assert_includes invoice_detail, 'numericality: { greater_than: 0'
  end
end
