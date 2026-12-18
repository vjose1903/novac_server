require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class RetencionAplicadaContableTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'retención de cliente enlaza evidencia 607 y conserva saldo y espejo fiscal' do
    ret = qa_account(@asset, 'D', 'R', 'RET')
    qa_insert(ConfiguracionFiscal, version: 1, vigente_desde: Date.new(2026, 1, 1), rnc: '131996035',
      regimen: 'general', modo_emisor: 'mixto', usa_itbis: false, presenta_606: true, presenta_607: true,
      cuentas: { 'retencion_isr_cobrar' => ret }, actor_id: @actor.id)
    LineaPlantillaAsientoAutomatico::REGLAS_RETENCION.each do |key, roles|
      qa_template(key, roles.map { |rol, lado| { lado: lado, importe_key: 'monto_retencion', ambito: 'documento',
        selector_tipo: 'cuenta_origen', selector_key: rol } })
    end
    factura = qa_venta
    factura.update_columns(numero_comprobante: 'B0200000001')
    datos = Contabilidad::Fiscal::Registro::CAMPOS_607.index_with { '0' }.merge(
      'id_fiscal' => '123456789', 'tipo_id' => '1', 'tipo_ingreso' => '1', 'monto_facturado' => '100', 'credito' => '100')
    evidencia = Contabilidad::Fiscal::Registro.new.registrar!(atributos: { documento_type: 'CabeceraFactura',
      documento_id: factura.id, formato: '607', datos: datos, detalle_itbis_ids: [] }, actor: @actor)
    svc = Contabilidad::RetencionesAplicadas.new
    p = { evidencia_fiscal_id: evidencia.id, tipo: 'isr', fecha_efectiva: '2026-12-11', monto: '10',
      evidencia: 'QA', request_key: 'retencion' }
    aplicacion = svc.registrar!(p, actor: @actor)
    assert_equal aplicacion.id, svc.registrar!(p, actor: @actor).id
    assert_raises(Contabilidad::RetencionesAplicadas::Error) { svc.registrar!(p.merge(request_key: 'duplicada'), actor: @actor) }
    assert_equal 90.to_d, factura.reload.balance.to_d
    gl = qa_gl('retencion_cliente', aplicacion)
    assert_equal 10.to_d, gl.find_by!(rol_contable: 'retencion_fiscal').valor_debito_decimal
    assert_equal 10.to_d, gl.find_by!(rol_contable: 'cuenta_por_cobrar').valor_credito_decimal
    rev = svc.revertir!(aplicacion.id, { fecha_efectiva: '2026-12-12', motivo: 'QA', evidencia: 'QA', request_key: 'reversa' }, actor: @actor)
    assert_equal 100.to_d, factura.reload.balance.to_d
    assert rev.persisted?
    assert_equal 2, RetencionFiscal.where(evidencia_fiscal: evidencia).count
  end
end
