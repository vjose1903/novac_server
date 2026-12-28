require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class ChequesCicloTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []

  setup do
    travel_to Time.zone.local(2026, 12, 11, 12)
    @empresa_previa = ENV['FIREBASE_EMPRESA_ID']
    @mora_previa = MoraConfiguracion.proveedor
    ENV['FIREBASE_EMPRESA_ID'] = 'empresa-qa'
    MoraConfiguracion.reiniciar!
    MoraConfiguracion.proveedor = ->(_empresa) { false }
    qa_setup
    @transito = qa_account(@asset, 'D', 'R', 'CHQ')
    @banco_gl = qa_account(@asset, 'D', 'R', 'BNK')
    banco = qa_insert(Banco, nombre: 'Banco QA', estado: true)
    tipo_banco = qa_insert(TipoCuentaBancaria, descripcion: 'Banco QA', estado: true)
    @banco = CuentaBancaria.find(qa_insert(CuentaBancaria, banco_id: banco, tipo_cuenta_bancaria_id: tipo_banco,
      divisa_id: @local.id, cuenta_contable_id: @banco_gl, numero_cuenta: @token, descripcion: 'Banco QA', estado: true))
    tipo = qa_insert(TipoFactura, key: 'recibo_ingreso', descripcion: 'Recibo QA', referencia: 'RC', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    @tipo_recibo = tipo
    cxc = ConfiguracionEntidadCuenta.find_by!(entidad: 'cliente', key: 'cobrar').id
    qa_template('recibo_ingreso', [
      { lado: 'credito', importe_key: 'deposito', ambito: 'aplicacion', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: true },
      { lado: 'credito', importe_key: 'mora', ambito: 'aplicacion', selector_tipo: 'cuenta_fija', selector_key: 'mora', cuenta_contable_id: @ventas, omitir_si_cero: true },
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Cheque', cuenta_contable_id: @transito, omitir_si_cero: true }
    ])
    qa_template('deposito_cobro_vinculado', [
      { lado: 'debito', importe_key: 'total', ambito: 'documento', selector_tipo: 'cuenta_bancaria', selector_key: 'banco_deposito' },
      { lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_contrapartida_deposito' }
    ])
    Contabilidad::ChequesRecibidos.publicar!(atributos: { vigente_desde: '2026-01-01', motivo: 'QA', cuenta_transitoria_id: @transito }, actor: @actor)
    Contabilidad::ConfiguracionLiquidacionDeposito.new.publicar!(atributos: {
      vigente_desde: '2026-01-01', motivo: 'QA', politica_fecha_reversa: 'periodo_original',
      origenes: [
        { tipo_origen: 'traslado_caja', habilitado: false, modo_contrapartida: 'cuenta_fija' },
        { tipo_origen: 'cobro_vinculado', habilitado: true, modo_contrapartida: 'cuenta_origen_vinculada' },
        { tipo_origen: 'otro', habilitado: false, modo_contrapartida: 'seleccion_documento' }
      ] }, actor: @actor)
  end

  teardown do
    qa_teardown
    travel_back
    MoraConfiguracion.reiniciar!
    MoraConfiguracion.proveedor = @mora_previa
    ENV['FIREBASE_EMPRESA_ID'] = @empresa_previa
  end

  test 'cheque local conserva su asiento y permite depósito y reversas' do
    factura = qa_venta
    params = ActionController::Parameters.new(tipo_factura_id: @tipo_recibo,
      fecha_calculo: '2026-12-11', usa_mora: false, cliente_id: @cliente.id, total: 40, bruto: 40, mora: 0, devuelta: 0,
      balance_cliente: 100, estado: true, metodos_de_pago: [{ forma_pago: 'Cheque', monto: 40 }],
      cheques_recibidos: [{ metodo_pago_indice: 0, numero: '123456', banco: 'Banco emisor', fecha_cheque: '2026-12-10' }],
      detalle_recibos: [{ cabecera_factura_id: factura.id, deposito: 40, mora: 0, pago_total: false, modo_mora: 'personalizada', mora_aplicable: 0, balance_esperado: 100 }])
    r = RecibosIngreso.create_update_recibo(params, true)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    recibo = RecibosIngreso.find_by!(cliente_id: @cliente.id)
    cheque = ChequeRecibido.find_by!(recibos_ingreso_id: recibo.id)
    assert_equal @transito, cheque.cuenta_transitoria_id
    assert_equal 'medio_pago_cheque', cheque.detalle_asiento_contable.rol_contable
    deposito = Deposito.create!(cuenta_bancaria_id: @banco.id, divisa_id: @local.id, user_creador_id: @actor.id,
      fecha_equivalente: Date.new(2026,12,11), monto: 40, tasa: 1, monto_local: 40, estado: true,
      tipo_origen: 'cobro_vinculado', es_moneda_funcional_snapshot: true, divisa_codigo_snapshot: @local.code)
    [ { divisa_id: @local.id + 999 }, { divisa_codigo_snapshot: 'USD' }, { monto: 39 },
      { tasa: 2 }, { fecha_equivalente: Date.new(2026, 12, 9) } ].each do |change|
      invalid = Deposito.find(deposito.id)
      invalid.assign_attributes(change)
      assert_raises(Contabilidad::ChequesRecibidos::Error) do
        Contabilidad::ChequesRecibidos.validar_vinculo!(cheque_id: cheque.id, recibo_id: recibo.id, deposito: invalid)
      end
    end
    assert_raises(Contabilidad::ChequesRecibidos::Error) do
      Contabilidad::ChequesRecibidos.capturar!(recibo: recibo, actor: @actor,
        atributos: [{ metodo_pago_indice: 0, numero: '123456', banco: 'Banco emisor', fecha_cheque: '2026-12-10' }])
    end
    svc = Contabilidad::LiquidacionesDepositos.new
    args = { deposito: deposito, fecha_liquidacion: '2026-12-11', request_key: SecureRandom.uuid,
      evidencia_bancaria: 'QA depositado', recibo_ingreso_id: recibo.id, cheque_recibido_id: cheque.id, actor: @actor }
    liq = svc.liquidar!(**args)
    assert_equal liq.id, svc.liquidar!(**args).id
    gl = liq.cabeza_asiento_contable.detalles_asientos_contables
    assert_equal BigDecimal('40'), gl.find_by!(rol_contable: 'banco_deposito').valor_debito_decimal.to_d
    assert_equal @transito, gl.find_by!(rol_contable: 'cuenta_contrapartida_deposito').cuenta_contable_auxiliar_id
    rev_args = { recibo_id: recibo.id, tipo: 'by_id', fecha_efectiva: '2026-12-11',
      motivo: 'QA reversa', request_key: SecureRandom.uuid, actor: @actor }
    rev = Contabilidad::AsientosAutomaticos::ReversorRecibo.new
    assert_raises(Contabilidad::AsientosAutomaticos::ReversorRecibo::Error) { rev.revertir!(**rev_args) }
    svc.revertir!(deposito: deposito, liquidacion_id: liq.id, motivo: 'QA', evidencia_reverso_bancario: 'QA', request_key: SecureRandom.uuid, actor: @actor)
    a = rev.revertir!(**rev_args)
    assert_equal a.id, rev.revertir!(**rev_args).id
  end
end
