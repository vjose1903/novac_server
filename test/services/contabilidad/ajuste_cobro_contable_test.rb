require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class AjusteCobroContableTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'descuento financiero conserva CxC histórica y revierte el saldo una sola vez' do
    grupo = qa_insert(GrupoCuenta, descripcion: 'Gastos QA', grupo: 6, origen: 'D', tipo: 'N', estado: true)
    gasto = qa_account(grupo, 'D', 'N', 'DSC')
    qa_template('descuento_cobro_cliente', [
      { lado: 'debito', importe_key: 'monto_descuento_cobro', ambito: 'documento',
        selector_tipo: 'cuenta_fija', selector_key: 'descuento_financiero', cuenta_contable_id: gasto },
      { lado: 'credito', importe_key: 'monto_descuento_cobro', ambito: 'documento',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar' }
    ])
    factura = qa_venta
    servicio = Contabilidad::AjustesCobros.new
    p = { cabecera_factura_id: factura.id, fecha_efectiva: '2026-12-11', monto: '10',
      motivo: 'Descuento QA', evidencia: 'QA', request_key: 'descuento' }
    ajuste = servicio.registrar!(p, actor: @actor)
    assert_equal ajuste.id, servicio.registrar!(p, actor: @actor).id
    assert_raises(Contabilidad::AjustesCobros::Error) { servicio.registrar!(p.merge(monto: '11'), actor: @actor) }
    assert_raises(Contabilidad::AjustesCobros::Error) { servicio.registrar!(p.merge(monto: '91', request_key: 'exceso'), actor: @actor) }
    assert_equal 90.to_d, factura.reload.balance.to_d
    gl = qa_gl('descuento_cobro_cliente', ajuste)
    assert_equal 10.to_d, gl.sum(:valor_debito_decimal)
    assert_equal 10.to_d, gl.sum(:valor_credito_decimal)
    assert_equal gasto, gl.find_by!(rol_contable: 'descuento_financiero').cuenta_contable_auxiliar_id
    assert_equal @cxc, gl.find_by!(rol_contable: 'cuenta_por_cobrar').cuenta_contable_auxiliar_id
    r = { fecha_efectiva: '2026-12-12', motivo: 'QA', evidencia: 'QA', request_key: 'reversa' }
    rev = servicio.revertir!(ajuste.id, r, actor: @actor)
    assert_equal rev.id, servicio.revertir!(ajuste.id, r, actor: @actor).id
    assert_equal 100.to_d, factura.reload.balance.to_d
    espejo = qa_gl('reversa_descuento_cobro_cliente', rev)
    assert_equal 10.to_d, espejo.find_by!(rol_contable: 'descuento_financiero').valor_credito_decimal
    assert_equal 10.to_d, espejo.find_by!(rol_contable: 'cuenta_por_cobrar').valor_debito_decimal
  end
end
