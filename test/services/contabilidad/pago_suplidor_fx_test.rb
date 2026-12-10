require 'test_helper'

class PagoSuplidorFxTest < ActiveSupport::TestCase
  # This unit test builds its own records; do not inherit the global fixture set.
  self.fixture_table_names = []

  SERVICE = Contabilidad::PagoSuplidorFx

  test 'el gate independiente bloquea el writer por defecto' do
    skip 'El gate se habilitó explícitamente en este entorno.' if Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    assert_raises(Contabilidad::FeatureGateMonedaExtranjera::Error) do
      Contabilidad::FeatureGateMonedaExtranjera.asegurar_pago_suplidor_fx_habilitado!
    end
  end

  test 'el writer exige una clave UUID y una sola transferencia' do
    service = SERVICE.new(idempotency_key: 'no-es-uuid', metodos_de_pago: [])
    error = assert_raises(SERVICE::Error) { service.send(:validar_identidad_request!) }
    assert_includes error.message, 'UUID'

    service = SERVICE.new(
      idempotency_key: 'e97c49a8-5e67-4a81-92e3-4997ba886f66',
      metodos_de_pago: [{ forma_pago: 'Cheque' }]
    )
    error = assert_raises(SERVICE::Error) { service.send(:validar_identidad_request!) }
    assert_includes error.message, 'transferencia'
  end

  test 'la condición de crédito acepta la grafía acentuada usada por facturas' do
    generador = Contabilidad::AsientosAutomaticos::Generador.new
    resolver = Contabilidad::AsientosAutomaticos::CuentaResolver.new

    assert generador.send(:condicion_credito?, 'Crédito')
    assert generador.send(:condicion_credito?, 'credito')
    assert resolver.send(:condicion_credito?, 'CRÉDITO')
    refute resolver.send(:condicion_credito?, 'Contado')
  end

  test 'el fingerprint incluye la tasa efectiva y la tasa solicitada normalizada' do
    service = SERVICE.new(
      suplidor_id: 12,
      fecha_equivalente: '2026-12-10',
      pago_factura_detalles: [{ cabecera_factura_id: 35, deposito: '20.00' }]
    )
    service.define_singleton_method(:get_current_user) { { id: 4 } }
    service.instance_variable_set(:@fecha, Date.new(2026, 12, 10))
    service.instance_variable_set(:@method_input, {
      forma_pago: 'Transferencia', monto: '20.00', cuenta_bancaria_id: 7, divisa_id: 2,
      tasa_aplicada: '58.00', tasa_cambio_id: 91
    }.with_indifferent_access)
    service.instance_variable_set(:@tender_input, {
      cuenta_bancaria_id: 7, divisa_id: 2, tasa_aplicada: '58.00', tasa_cambio_id: 91
    })

    original = service.send(:fingerprint_request, tasa_efectiva: '58.50', tasa_cambio_id_efectiva: 91)
    otra_tasa = service.send(:fingerprint_request, tasa_efectiva: '59.00', tasa_cambio_id_efectiva: 91)
    otra_tabla = service.send(:fingerprint_request, tasa_efectiva: '58.50', tasa_cambio_id_efectiva: 92)
    tender_input = service.instance_variable_get(:@tender_input)
    service.instance_variable_set(:@tender_input, tender_input.merge(tasa_aplicada: '59.00'))
    otra_tasa_solicitada = service.send(:fingerprint_request, tasa_efectiva: '58.50', tasa_cambio_id_efectiva: 91)
    service.instance_variable_set(:@tender_input, tender_input.merge(tasa_cambio_id: 92))
    otro_id_solicitado = service.send(:fingerprint_request, tasa_efectiva: '58.50', tasa_cambio_id_efectiva: 91)

    refute_equal original, otra_tasa
    refute_equal original, otra_tabla
    refute_equal original, otra_tasa_solicitada
    refute_equal original, otro_id_solicitado
  end

  test 'la liquidación final conserva el residual funcional exacto, aunque no sea importe por tasa redondeada' do
    aplicacion = AplicacionPagoFacturaDivisa.new(
      importe_aplicado_divisa: '0.000001', tasa_carrying_aplicada: '1.2345678901',
      importe_funcional_liberado: '0.000003', liquida_saldo_restante: true
    )
    aplicacion.define_singleton_method(:saldos_abiertos) do
      [BigDecimal('0.000001'), BigDecimal('0.000003')]
    end

    aplicacion.send(:valor_funcional_liberado_coincide)

    assert_empty aplicacion.errors[:importe_funcional_liberado]
  end

  test 'la aplicación parcial usa el carrying rate y redondea a seis decimales' do
    aplicacion = AplicacionPagoFacturaDivisa.new(
      importe_aplicado_divisa: '1.25', tasa_carrying_aplicada: '1.2345678901',
      importe_funcional_liberado: '1.543210', liquida_saldo_restante: false
    )

    aplicacion.send(:valor_funcional_liberado_coincide)

    assert_empty aplicacion.errors[:importe_funcional_liberado]
  end

  test 'cada aplicación deriva una clave idempotente única por pago y detalle' do
    primera = AplicacionPagoFacturaDivisa.new(pago_factura_id: 8, pago_factura_detalle_id: 41,
      request_key: 'e97c49a8-5e67-4a81-92e3-4997ba886f66')
    segunda = AplicacionPagoFacturaDivisa.new(pago_factura_id: 8, pago_factura_detalle_id: 42,
      request_key: 'e97c49a8-5e67-4a81-92e3-4997ba886f66')
    primera.send(:derivar_idempotency_key)
    segunda.send(:derivar_idempotency_key)

    assert_not_equal primera.idempotency_key, segunda.idempotency_key
    assert_equal 64, primera.idempotency_key.length
  end
end
