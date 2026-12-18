require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class NotaDebitoVentaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'nota de débito monetaria y anulación conservan asiento histórico y saldo' do
    tipo = qa_insert(TipoFactura, key: 'nota_de_debito', descripcion: 'Nota débito QA', referencia: '03', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: tipo, secuencia: 90_000_000, referencia: '03',
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31),
      estado: true, usado: false)
    qa_template('nota_debito_venta', [
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'ingreso_ventas' },
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar' }
    ])
    factura = qa_venta
    detalle = factura.detalle_facturas.first!
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: tipo, serie: 'normal', fecha_equivalente: '2026-12-11', bruto: 10, itbis: 0, total: 10,
      facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 10, detalles_facturas_notas: [{
        articulo_id: detalle.articulo_id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad',
        cantidad: 0, cantidad_origin: 0, cantidad_en_unidades: 0, itbis: 0, itbis_real: 0, descuento: 0,
        descuento_real: 0, precio: 10, precio_real: 10, costo: 0, total: 10 }] }])
    r = Nota.create_nota(p)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    nota = Nota.order(:id).last
    assert_equal 110.to_d, factura.reload.balance.to_d
    gl = qa_gl('nota_debito_venta', nota)
    assert_equal 10.to_d, gl.sum(:valor_debito_decimal)
    assert_equal 10.to_d, gl.sum(:valor_credito_decimal)
    assert_equal @cxc, gl.find_by!(rol_contable: 'cuenta_por_cobrar').cuenta_contable_auxiliar_id
    assert Nota.create_nota(p).status_valid
    cancel = ActionController::Parameters.new(id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')
    r = Nota.anular_nota(cancel)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    assert_equal 100.to_d, factura.reload.balance.to_d
    assert_not nota.reload.estado
    espejo = qa_gl('nota_debito_venta_reversion', nota)
    assert_equal 10.to_d, espejo.find_by!(rol_contable: 'cuenta_por_cobrar').valor_credito_decimal
    assert Nota.anular_nota(cancel).status_valid
  end
end
