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
  TenderStub = Struct.new(:divisa_id, :importe_divisa, :tasa_aplicada, :importe_funcional,
    :divisa_codigo_snapshot, :fecha_tasa, :recibos_ingreso_id, :id,
    :cuenta_bancaria_id, :cuenta_contable_id, :divisa_funcional_id,
    :divisa_funcional_codigo_snapshot, :divisa)
  LiquidacionReplayDeposit = Struct.new(:id, :tipo_origen, :cuenta_bancaria_id, :divisa_id,
    :monto, :tasa, :monto_local)
  LiquidacionReplayActor = Struct.new(:id) do
    def persisted? = true
  end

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

  test 'cobro vinculado toma importe y carrying del tender histórico, no del depósito' do
    divisa = DivisaStub.new(2, false, true, 'USD', '$', 'Dólar')
    deposito = DepositoStub.new(divisa, 2, BigDecimal('100'), BigDecimal('50'), BigDecimal('5000'),
      Date.new(2026, 11, 1), false, 'USD')
    tender = TenderStub.new(2, BigDecimal('100'), BigDecimal('51'), BigDecimal('5100'), 'USD',
      Date.new(2026, 10, 30), 70, 80, 90, 91, 1, 'DOP', divisa)
    origen = OrigenStub.new('captura_manual', 'conservar_valor_libros', Object.new, Object.new, 31, 32)
    moneda_funcional = Struct.new(:id).new(1)

    resultado = Divisa.stub(:find_by!, moneda_funcional) do
      Contabilidad::LiquidacionesDepositos.new.send(:validar_importes_fx!, deposito, origen,
        Date.new(2026, 11, 5), '52.00', tender_recibo_divisa: tender)
    end

    assert_equal BigDecimal('5100.0'), resultado[:monto_origen_funcional]
    assert_equal BigDecimal('5200.0'), resultado[:monto_banco_funcional]
    assert_equal BigDecimal('100.0'), resultado[:diferencia_funcional]
    assert_equal 70, resultado.dig(:snapshot, :recibo_ingreso_id)
    assert_equal 80, resultado.dig(:snapshot, :tender_recibo_divisa_id)
    assert_equal BigDecimal('51.0'), resultado.dig(:evidencia_por_rol, 'cuenta_contrapartida_deposito', :tasa_aplicada)
    assert_equal 'deposito_fx', resultado.dig(:evidencia_por_rol, 'cuenta_contrapartida_deposito', :fuente_tasa)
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

  test 'cobro vinculado requiere IDs explícitos de recibo y tender FX' do
    error = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
      Contabilidad::LiquidacionesDepositos.new.send(:validar_fuente_cobro_vinculado!, Object.new, nil, nil)
    end
    assert_includes error.message, 'ID del tender FX contabilizado'
  end

  test 'la elegibilidad FX usa los IDs y códigos históricos aunque cambie is_principal actual' do
    servicio = Contabilidad::LiquidacionesDepositos.new
    catalogo_divisa_fx = DivisaStub.new(2, false, true, 'USD', '$', 'Dólar')
    tender_fx = TenderStub.new(2, 100, 51, 5100, 'USD', Date.new(2026, 10, 30), 70, 80, 90, 91,
      1, 'DOP', catalogo_divisa_fx)
    catalogo_divisa_fx.is_principal = true  # Catálogo editado después; no altera el snapshot.
    catalogo_divisa_funcional = DivisaStub.new(1, false, true, 'DOP', 'RD$', 'Peso')
    tender_funcional = TenderStub.new(1, 100, 1, 100, 'DOP', Date.new(2026, 10, 30), 70, 81, 92, 93,
      1, 'DOP', catalogo_divisa_funcional)

    assert servicio.send(:tender_fx_snapshot?, tender_fx)
    refute servicio.send(:tender_fx_snapshot?, tender_funcional)
  end

  test 'el modo de origen vinculado exige un tender y no acepta cuenta manual' do
    origen = OrigenConfiguracionLiquidacionDeposito.new(tipo_origen: 'cobro_vinculado', habilitado: true,
      modo_contrapartida: 'cuenta_origen_vinculada')
    servicio = Contabilidad::LiquidacionesDepositos.new
    error_sin_tender = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
      servicio.send(:validar_modo_origen!, Object.new, origen, nil, nil)
    end
    assert_includes error_sin_tender.message, 'requiere un tender FX validado'
    error = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
      servicio.send(:validar_modo_origen!, Object.new, origen, 123, TenderReciboDivisa.new)
    end
    assert_includes error.message, 'No se admite seleccionar una cuenta manual'
  end

  test 'cuenta_origen solo publica para la contrapartida exacta de depósitos con origen vinculado' do
    build_line = lambda do |event_key, importe_key|
      template = PlantillaAsientoAutomatico.new(key: event_key)
      LineaPlantillaAsientoAutomatico.new(plantilla_asiento_automatico: template, orden: 2,
        concepto: 'Banco origen histórico', lado: 'credito', importe_key: importe_key,
        ambito: 'documento', selector_tipo: 'cuenta_origen',
        selector_key: 'cuenta_contrapartida_deposito', omitir_si_cero: false)
    end

    domestico = build_line.call('deposito_cobro_vinculado', 'total')
    assert domestico.valid?(:publicacion), domestico.errors.full_messages.to_sentence
    assert_equal 'cuenta_contrapartida_deposito', domestico.rol_contable_semantico

    fx = build_line.call('deposito_fx_cobro_vinculado', 'valor_funcional_origen_fx')
    assert fx.valid?(:publicacion), fx.errors.full_messages.to_sentence
    assert_equal 'cuenta_contrapartida_deposito', fx.rol_contable_semantico

    otro_origen = build_line.call('deposito_fx_otro', 'valor_funcional_origen_fx')
    refute otro_origen.valid?(:publicacion)
    assert_includes otro_origen.errors[:selector_tipo],
      'solo se puede usar en aplicaciones de recibos o pagos FX, notas de crédito, reclasificaciones, regularizaciones o contrapartidas históricas de depósitos vinculados.'
  end

  test 'el esquema ubica la política FX en el origen versionado del depósito' do
    columnas = OrigenConfiguracionLiquidacionDeposito.column_names

    assert_equal 'origenes_configuracion_liquidaciones_depositos', OrigenConfiguracionLiquidacionDeposito.table_name
    assert_includes columnas, 'fuente_tasa_fx'
    assert_includes columnas, 'tratamiento_valor_origen_fx'
    assert_includes columnas, 'cuenta_ganancia_realizada_fx_id'
    assert_includes columnas, 'cuenta_perdida_realizada_fx_id'
  end

  test 'el esquema conserva snapshots monetarios históricos del depósito como columnas nullable' do
    columnas = Deposito.columns_hash

    assert_equal :boolean, columnas.fetch('es_moneda_funcional_snapshot').type
    assert_equal :string, columnas.fetch('divisa_codigo_snapshot').type
    assert_nil columnas.fetch('es_moneda_funcional_snapshot').default
    assert_nil columnas.fetch('divisa_codigo_snapshot').default
  end

  test 'el depósito resuelve sus liquidaciones al modelo singular persistido' do
    asociacion = Deposito.new.association(:liquidaciones_depositos)

    assert_equal LiquidacionDeposito, asociacion.klass
    assert_equal 'LiquidacionDeposito', Deposito.reflect_on_association(:liquidaciones_depositos).class_name
  end

  test 'el esquema restaura el contrato append-only de atestaciones monetarias de depósitos' do
    table = AtestacionMonetariaDeposito.table_name
    columnas = AtestacionMonetariaDeposito.columns_hash
    conexion = ActiveRecord::Base.connection

    assert AtestacionMonetariaDeposito.table_exists?
    assert_equal :boolean, columnas.fetch('es_moneda_funcional_snapshot').type
    assert_equal false, columnas.fetch('es_moneda_funcional_snapshot').null
    assert_equal 1, columnas.fetch('version').default.to_i
    assert_equal 80, columnas.fetch('divisa_codigo_snapshot').limit
    assert_equal 500, columnas.fetch('referencia_evidencia').limit
    assert_equal 500, columnas.fetch('motivo').limit
    assert_equal 200, columnas.fetch('request_key').limit
    assert_equal 64, columnas.fetch('request_fingerprint').limit
    assert_equal 6, columnas.fetch('importe_divisa').scale
    assert_equal 10, columnas.fetch('tasa_aplicada').scale
    assert_equal 6, columnas.fetch('importe_funcional').scale

    indices = conexion.indexes(table)
    assert_includes indices.map(&:name), 'idx_atestaciones_monetarias_deposito_version'
    assert_includes indices.map(&:name), 'idx_atestaciones_monetarias_deposito_request_key'
    claves = conexion.foreign_keys(table).map { |foreign_key| [foreign_key.to_table, foreign_key.column] }
    assert_includes claves, ['depositos', 'deposito_id']
    assert_includes claves, ['users', 'user_id']
    assert_includes claves, ['divisas', 'moneda_funcional_id']
    assert_includes claves, ['divisas', 'divisa_id']
    restricciones = conexion.check_constraints(table).map(&:name)
    assert_includes restricciones, 'chk_atestacion_monetaria_deposito_fuente'
    assert_includes restricciones, 'chk_atestacion_monetaria_deposito_importes'
    assert_includes restricciones, 'chk_atestacion_deposito_identidad_monetaria'
    trigger = conexion.select_value(<<~SQL)
      SELECT 1 FROM pg_trigger
      WHERE tgname = 'atestacion_monetaria_deposito_append_only'
        AND tgrelid = 'atestaciones_monetarias_depositos'::regclass
        AND NOT tgisinternal
    SQL
    assert_equal '1', trigger.to_s
  end

  test 'el check de evidencia monetaria admite deposito_fx y conserva las fuentes anteriores' do
    check = ActiveRecord::Base.connection.check_constraints(:evidencias_moneda_detalles_asientos)
      .find { |constraint| constraint.name == 'evidencia_moneda_snapshot_valida' }

    assert check
    %w[snapshot_operativo tasa_documento manual reversa apertura recibo_fx valor_en_libros pago_suplidor_fx deposito_fx].each do |fuente|
      assert_includes check.expression, fuente
    end
    assert_includes check.expression, 'linea_plantilla_asiento_automatico_id'
  end

  test 'la solicitud de liquidación replaya sin depender de liquidacion_id' do
    deposito = LiquidacionReplayDeposit.new(73, 'traslado_caja', 4, 2, 100, 1, 100)
    actor = LiquidacionReplayActor.new(8)
    existente = Struct.new(:configuracion_liquidacion_deposito, :origen_configuracion_liquidacion_deposito,
      :cuenta_contable_contrapartida_id, :request_fingerprint).new(nil, nil, 9, 'fingerprint-distinto')
    deposito_lock = Object.new
    deposito_lock.define_singleton_method(:find) { |_id| deposito }
    liquidacion_lock = Object.new
    liquidacion_lock.define_singleton_method(:includes) { |*| self }
    liquidacion_lock.define_singleton_method(:find_by) { |**| existente }
    transaction = ->(&operation) { operation.call }

    error = LiquidacionDeposito.stub(:transaction, transaction) do
      LiquidacionDeposito.stub(:lock, liquidacion_lock) do
        Deposito.stub(:lock, deposito_lock) do
          Contabilidad::AdvisoryLock.stub(:acquire!, nil) do
            assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
              Contabilidad::LiquidacionesDepositos.new.liquidar!(deposito: deposito,
                fecha_liquidacion: '2026-12-10', request_key: 'replay-key', evidencia_bancaria: 'BANCO-73', actor: actor)
            end
          end
        end
      end
    end
    assert_includes error.message, 'solicitud distinta'
  end

  test 'una liquidación vinculada conserva la identidad explícita del recibo y tender' do
    liquidacion = LiquidacionDeposito.new(tipo_origen_snapshot: 'cobro_vinculado',
      recibo_ingreso_id: 17, tender_recibo_divisa_id: 29, snapshot_monetario: {})
    liquidacion.send(:vinculo_recibo_coherente)

    assert_includes liquidacion.errors[:snapshot_monetario], 'debe conservar la identidad y la cuenta histórica del tender FX.'
  end
end
