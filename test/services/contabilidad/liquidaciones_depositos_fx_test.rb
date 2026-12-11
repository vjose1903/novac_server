require_relative '../../support/contabilidad_fx_test_helper'

class ContabilidadLiquidacionesDepositosFxTest < ActiveSupport::TestCase
  DivisaStub = Struct.new(:id, :is_principal, :estado, :code, :simbolo, :nombre)
  DepositoStub = Struct.new(:divisa, :divisa_id, :monto, :tasa, :monto_local, :fecha_equivalente,
    :es_moneda_funcional_snapshot, :divisa_codigo_snapshot, :atestacion_monetaria)
  AtestacionStub = Struct.new(:id, :es_moneda_funcional_snapshot, :divisa_id, :divisa_codigo_snapshot,
    :importe_divisa, :tasa_aplicada, :importe_funcional, :moneda_funcional_id, :fuente_tasa, :referencia_evidencia)
  OrigenStub = Struct.new(:fuente_tasa_fx, :tratamiento_valor_origen_fx,
    :cuenta_ganancia_realizada_fx, :cuenta_perdida_realizada_fx,
    :cuenta_ganancia_realizada_fx_id, :cuenta_perdida_realizada_fx_id)

  test 'conserva el valor en libros y calcula diferencia realizada usando tasa manual explícita' do
    # The live catalog now says functional, but the persisted deposit snapshot proves it was FX.
    divisa = DivisaStub.new(2, true, true, 'USD', '$', 'Dólar')
    deposito = DepositoStub.new(divisa, 2, BigDecimal('100'), BigDecimal('50'), BigDecimal('5000'), Date.new(2026, 11, 1), false, 'USD')
    cuenta_ganancia = Object.new
    cuenta_perdida = Object.new
    origen = OrigenStub.new('captura_manual', 'conservar_valor_libros', cuenta_ganancia, cuenta_perdida, 31, 32)
    moneda_funcional = Struct.new(:id).new(1)

    resultado = Divisa.stub(:find_by!, moneda_funcional) do
      Contabilidad::LiquidacionesDepositos.new.send(:validar_importes!, deposito, origen_config: origen,
        fecha: Date.new(2026, 11, 5), tasa_manual: '52.00')
    end

    assert_equal BigDecimal('5200.0'), resultado[:monto_banco_funcional]
    assert_equal BigDecimal('5000.0'), resultado[:monto_origen_funcional]
    assert_equal BigDecimal('200.0'), resultado[:diferencia_funcional]
    assert_equal 31, resultado.dig(:snapshot, :cuenta_ganancia_realizada_id)
    assert_equal 'deposito_fx', resultado.dig(:evidencia_por_rol, 'banco_deposito', :fuente_tasa)
  end

  test 'reexpresar el origen a la tasa de liquidación no crea diferencia cambiaria' do
    divisa = DivisaStub.new(2, false, true, 'USD', '$', 'Dólar')
    deposito = DepositoStub.new(divisa, 2, BigDecimal('100'), BigDecimal('50'), BigDecimal('5000'), Date.new(2026, 11, 1), false, 'USD')
    origen = OrigenStub.new('captura_manual', 'reexpresar_a_tasa_liquidacion', Object.new, Object.new, 31, 32)
    moneda_funcional = Struct.new(:id).new(1)

    resultado = Divisa.stub(:find_by!, moneda_funcional) do
      Contabilidad::LiquidacionesDepositos.new.send(:validar_importes_fx!, deposito, origen, Date.new(2026, 11, 5), '52.00')
    end

    assert_equal BigDecimal('5200.0'), resultado[:monto_origen_funcional]
    assert_equal BigDecimal('0.0'), resultado[:diferencia_funcional]
  end

  test 'el flujo doméstico conserva la conversión histórica monto por tasa' do
    divisa = DivisaStub.new(1, false, true, 'DOP', '$', 'Peso')
    deposito = DepositoStub.new(divisa, 1, BigDecimal('100'), BigDecimal('1'), BigDecimal('100'), Date.new(2026, 11, 1), true, 'DOP')
    resultado = Contabilidad::LiquidacionesDepositos.new.send(:validar_importes!, deposito,
      origen_config: nil, fecha: Date.new(2026, 11, 5))

    assert_equal BigDecimal('100.0'), resultado[:monto_banco_funcional]
    assert_equal BigDecimal('0'), resultado[:diferencia_funcional]
  end

  test 'un depósito legacy sin snapshot exige revisión manual sin usar la clasificación actual de Divisa' do
    [true, false].each do |clasificacion_actual|
      divisa = DivisaStub.new(2, clasificacion_actual, true, 'USD', '$', 'Dólar')
      deposito = DepositoStub.new(divisa, 2, BigDecimal('100'), BigDecimal('50'), BigDecimal('5000'),
        Date.new(2026, 11, 1), nil, nil)

      error = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
        Contabilidad::LiquidacionesDepositos.new.send(:validar_importes!, deposito,
          origen_config: nil, fecha: Date.new(2026, 11, 5))
      end
      assert_includes error.message, 'requiere revisión manual'
      assert_includes error.message, 'atestación monetaria con evidencia'
    end
  end

  test 'un legacy doméstico consume la clasificación congelada de su atestación' do
    divisa = DivisaStub.new(1, false, true, 'DOP', '$', 'Peso')
    atestacion = AtestacionStub.new(8, true, 1, 'DOP', BigDecimal('100'), BigDecimal('1'), BigDecimal('100'), 1, 'documento_original', 'DOC-1')
    deposito = DepositoStub.new(divisa, 1, BigDecimal('100'), BigDecimal('1'), BigDecimal('100'), Date.new(2026, 11, 1), nil, nil, atestacion)

    resultado = Contabilidad::LiquidacionesDepositos.new.send(:validar_importes!, deposito, origen_config: nil,
      fecha: Date.new(2026, 11, 5))

    assert_equal BigDecimal('100.0'), resultado[:monto_banco_funcional]
  end

  test 'un legacy FX consume moneda y tasa declaradas sin consultar clasificación actual de Divisa' do
    divisa = DivisaStub.new(2, true, true, 'EUR', '€', 'Euro')
    atestacion = AtestacionStub.new(9, false, 2, 'USD-LEGACY', BigDecimal('100'), BigDecimal('50'), BigDecimal('5000'), 1, 'soporte_bancario', 'BANCO-9')
    deposito = DepositoStub.new(divisa, 2, BigDecimal('100'), BigDecimal('50'), BigDecimal('5000'), Date.new(2026, 11, 1), nil, nil, atestacion)
    origen = OrigenStub.new('captura_manual', 'conservar_valor_libros', Object.new, Object.new, 31, 32)

    resultado = Contabilidad::LiquidacionesDepositos.new.send(:validar_importes_fx!, deposito, origen,
      Date.new(2026, 11, 5), '52.00')

    assert_equal 'USD-LEGACY', resultado.dig(:snapshot, :divisa_codigo)
    assert_equal 9, resultado.dig(:snapshot, :atestacion_monetaria_deposito_id)
    assert_equal 1, resultado.dig(:snapshot, :moneda_funcional_id)
    assert_equal 'USD-LEGACY', resultado.dig(:evidencia_por_rol, 'banco_deposito', :divisa_codigo_snapshot)
    assert_equal 'USD-LEGACY', resultado.dig(:evidencia_por_rol, 'cuenta_contrapartida_deposito', :divisa_codigo_snapshot)
  end

  test 'la reversa FX copia la evidencia histórica por línea de un depósito atestado' do
    cuenta = Struct.new(:id, :estado?, :is_control, :cuenta_control_id).new(10, true, false, 20)
    control = Struct.new(:id, :estado?, :is_control, :cuenta_control_id).new(20, true, true, nil)
    evidencia = Struct.new(:linea_plantilla_asiento_automatico_id, :divisa_id, :es_moneda_funcional_snapshot,
      :tasa_cambio_id, :divisa_codigo_snapshot, :importe_divisa, :tasa_aplicada, :fecha_tasa)
      .new(5, 2, false, nil, 'USD-LEGACY', 100, 50, Date.new(2026, 11, 1))
    detalle = Struct.new(:cuenta_contable_auxiliar_id, :cuenta_contable_control_id, :valor_debito,
      :valor_credito, :cuenta_comun, :tercero_type, :tercero_id, :entidad_type, :entidad_id,
      :forma_pago, :rol_contable, :origen_detalle_type, :origen_detalle_id, :evidencia_moneda_detalle_asiento)
      .new(10, 20, 5000, nil, nil, nil, nil, nil, nil, nil, 'banco_deposito', nil, nil, evidencia)
    relacion = Object.new
    relacion.define_singleton_method(:includes) { |*| self }
    relacion.define_singleton_method(:order) { |*| self }
    relacion.define_singleton_method(:to_a) { [detalle] }
    asiento = Struct.new(:detalles_asientos_contables).new(relacion)
    liquidacion = Struct.new(:id, :plantilla_key, :plantilla_version).new(91, 'deposito_fx_otro', 3)
    cuentas = { 10 => cuenta, 20 => control }

    propuesta = CuentaContable.stub(:find_by, ->(id:) { cuentas[id] }) do
      Contabilidad::LiquidacionesDepositos.new.send(:propuesta_reversa!, liquidacion, asiento,
        Date.new(2026, 12, 1), 'Corrección')
    end

    assert_equal 'reversa', propuesta.dig(:lineas, 0, :evidencia_moneda, :fuente_tasa)
    assert_equal 'USD-LEGACY', propuesta.dig(:lineas, 0, :evidencia_moneda, :divisa_codigo_snapshot)
  end

  test 'rechaza atestación sin fuente y referencia explícita antes de tocar el depósito' do
    error = assert_raises(Contabilidad::AtestacionesMonetariasDepositos::ErrorOperacion) do
      Contabilidad::AtestacionesMonetariasDepositos.new.atestar!(deposito: Object.new,
        atributos: { request_key: 'legacy-1', es_moneda_funcional_snapshot: false,
          moneda_funcional_id: 1, divisa_id: 2, divisa_codigo_snapshot: 'USD', importe_divisa: 100,
          tasa_aplicada: 50, importe_funcional: 5000, fuente_tasa: '', referencia_evidencia: '', motivo: '' }, actor: Object.new)
    end
    assert_includes error.message, 'evidencia y motivo'
  end

  test 'rechaza declarar moneda funcional como FX aunque la tasa sea mayor que uno' do
    error = assert_raises(Contabilidad::AtestacionesMonetariasDepositos::ErrorOperacion) do
      Contabilidad::AtestacionesMonetariasDepositos.new.atestar!(deposito: Object.new,
        atributos: { request_key: 'legacy-fx-igual', es_moneda_funcional_snapshot: false,
          moneda_funcional_id: 1, divisa_id: 1, divisa_codigo_snapshot: 'DOP', importe_divisa: 100,
          tasa_aplicada: 50, importe_funcional: 5000, fuente_tasa: 'documento_original',
          referencia_evidencia: 'DOC-IGUAL', motivo: 'Revisión de clasificación' }, actor: Object.new)
    end
    assert_includes error.message, 'debe ser distinta de la moneda funcional'
  end

  test 'la clave repetida devuelve la misma atestación sin crear una segunda' do
    liquidaciones = Struct.new(:"exists?").new(false)
    deposito = Struct.new(:id, :estado?, :liquidaciones_depositos, :atestacion_monetaria).new(44, true, liquidaciones, nil)
    relacion = Object.new
    relacion.define_singleton_method(:find) { |_id| deposito }
    registro = Struct.new(:deposito_id, :request_key, :request_fingerprint).new(44, 'legacy-44', nil)
    atributos = { request_key: 'legacy-44', es_moneda_funcional_snapshot: true, moneda_funcional_id: 1,
      divisa_id: 1, divisa_codigo_snapshot: 'DOP', importe_divisa: 100, tasa_aplicada: 1,
      importe_funcional: 100, fuente_tasa: 'documento_original', referencia_evidencia: 'DOC-44', motivo: 'Verificación' }
    guardada = false
    lookup = ->(request_key:) { registro if guardada && registro.request_key == request_key }
    create = ->(attrs) { registro.request_fingerprint = attrs[:request_fingerprint]; guardada = true; registro }
    transaction = ->(*_args, **_kwargs, &operation) { operation.call }
    connection = Object.new
    connection.define_singleton_method(:execute) { |_sql| nil }

    Deposito.stub(:lock, relacion) do
      ActiveRecord::Base.stub(:transaction, transaction) do
        ActiveRecord::Base.stub(:connection, connection) do
          AtestacionMonetariaDeposito.stub(:find_by, lookup) do
            AtestacionMonetariaDeposito.stub(:create!, create) do
              servicio = Contabilidad::AtestacionesMonetariasDepositos.new
              primera = servicio.atestar!(deposito: deposito, atributos: atributos, actor: Object.new)
              segunda = servicio.atestar!(deposito: deposito, atributos: atributos, actor: Object.new)
              assert_same primera, segunda
            end
          end
        end
      end
    end
  end

  test 'el modelo registra callbacks append-only para updates y deletes' do
    assert_includes AtestacionMonetariaDeposito._update_callbacks.map(&:filter), :rechazar_mutacion
    assert_includes AtestacionMonetariaDeposito._destroy_callbacks.map(&:filter), :rechazar_mutacion
  end

  test 'cobro vinculado sigue rechazando habilitación sin enlace histórico verificable' do
    origen = OrigenConfiguracionLiquidacionDeposito.new(tipo_origen: 'cobro_vinculado', habilitado: true,
      modo_contrapartida: 'cuenta_origen_vinculada')
    origen.send(:no_habilitar_cobro_sin_fuente_verificada)

    assert_includes origen.errors[:habilitado], 'el origen cobro vinculado permanece bloqueado hasta verificar la cuenta de fondos del recibo contabilizado.'
  end
end
