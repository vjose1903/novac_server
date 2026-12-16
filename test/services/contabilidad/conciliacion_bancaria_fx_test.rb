require_relative '../../support/contabilidad_fx_test_helper'

class ContabilidadConciliacionBancariaFxTest < ActiveSupport::TestCase
  Policy = Struct.new(:evento_key) do
    def valid? = true
  end
  PolicyCollection = Struct.new(:policy) do
    def lock = self
    def find_by(evento_key:)
      policy if policy&.evento_key == evento_key
    end
  end
  Config = Struct.new(:id, :version, :vigente_desde, :politicas_monedas_extranjeras) do
    def publicada_at = Time.utc(2026, 1, 1)
  end
  Evidence = Struct.new(:divisa_id, :divisa_codigo_snapshot, :importe_divisa, :tasa_aplicada,
    :fecha_tasa, :es_moneda_funcional_snapshot)
  Head = Struct.new(:fecha_equivalente, :periodo_fiscal_id) do
    def estado? = true
    def is_validated? = true
  end
  Detail = Struct.new(:valor_debito, :valor_credito, :cuenta_contable_auxiliar_id,
    :cuenta_contable_control_id, :evidencia_moneda_detalle_asiento, :rol_contable,
    :origen_type, :origen_id, :cuenta_comun, :forma_pago, :tercero_type, :tercero_id,
    :entidad_type, :entidad_id, :origen_detalle_type, :origen_detalle_id, :id) do
    def cabeza_asiento_contable = Head.new(Date.new(2026, 5, 15), 31)
  end
  Conciliation = Struct.new(:configuracion_moneda_extranjera_id, :divisa_id,
    :divisa_codigo_snapshot, :cuenta_contable_id, :fecha_desde, :fecha_hasta,
    :periodo_fiscal_id, :asiento_revaluacion_apertura_id,
    :asiento_revaluacion_cierre_id, :asiento_reversa_revaluacion_id)
  StatementLine = Struct.new(:monto)
  Currency = Struct.new(:id, :nombre)
  RevaluationLine = Struct.new(:cuenta_contable_auxiliar_id, :valor_debito, :valor_credito)
  DetailLines = Struct.new(:rows) do
    def order(*) = self
    def to_a = rows
  end
  BankSeat = Struct.new(:details) do
    def detalles_asientos_contables
      Class.new do
        define_method(:initialize) { |rows| @rows = rows }
        define_method(:where) { |cuenta_contable_auxiliar_id:| @rows.select { |linea| linea.cuenta_contable_auxiliar_id == cuenta_contable_auxiliar_id } }
      end.new(details)
    end
  end

  class RateRelationDouble
    def order(*) = self
    def lock = self
    def limit(*) = self
    def to_a = []
  end
  class EmptyTemplateRelation
    def lock = self
    def first = nil
  end

  class ConfigRelationDouble
    def initialize(rows)
      @rows = rows
    end

    def where(*args, **kwargs)
      return self if args.empty? && kwargs.empty?

      if args.first == 'vigente_desde <= ?'
        @direction, @date = :before, args.second
      elsif args.first == 'vigente_desde > ?'
        @direction, @date = :after, args.second
      end
      self
    end

    def not(*) = self
    def order(*) = self
    def lock = self

    def first
      return @rows.select { |row| row.vigente_desde <= @date }.max_by(&:vigente_desde) if @direction == :before
      return @rows.select { |row| row.vigente_desde > @date }.min_by(&:vigente_desde) if @direction == :after

      nil
    end
  end

  class QueryDouble
    attr_reader :where_calls, :not_calls, :selected

    def initialize
      @where_calls = []
      @not_calls = []
    end

    def where(*args, **kwargs)
      @where_calls << [args, kwargs]
      self
    end

    def not(*args, **kwargs)
      @not_calls << [args, kwargs]
      self
    end

    def select(*fields)
      @selected = fields
      self
    end
  end

  class MatchScopeDouble
    def exists?(*) = false
  end

  def setup
    @service = Contabilidad::ConciliacionBancaria.new
  end

  test 'el cierre FX usa la identidad histórica aunque cambie la moneda principal del catálogo' do
    moneda = Struct.new(:id, :code, :is_principal) do
      def estado? = true
    end.new(5, 'USD', false)
    cuenta = Struct.new(:is_control) do
      def estado? = true
    end.new(false)
    banco = Struct.new(:divisa, :divisa_id, :cuenta_contable, :cuenta_contable_id) do
      def estado? = true
    end.new(moneda, 5, cuenta, 91)
    conciliacion = Struct.new(:configuracion_moneda_extranjera_id, :divisa_id, :cuenta_contable_id,
      :divisa_codigo_snapshot, :fecha_tasa_apertura, :fecha_desde, :tasa_apertura_snapshot)
      .new(8, 5, 91, 'USD', Date.new(2026, 5, 1), Date.new(2026, 5, 1), BigDecimal('60'))

    assert_nothing_raised { @service.send(:validar_cuenta_fx!, banco) }
    moneda.is_principal = true
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) { @service.send(:validar_cuenta_fx!, banco) }
    assert_nothing_raised { @service.send(:validar_cuenta_fx!, banco, conciliacion: conciliacion) }
    conciliacion.divisa_id = 6
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
      @service.send(:validar_cuenta_fx!, banco, conciliacion: conciliacion)
    end
  end

  test 'FX matcher exige divisa, fecha de tasa e importe firmado exactos' do
    conciliacion = Conciliation.new(8, 5, 'USD', 91, Date.new(2026, 5, 1), Date.new(2026, 5, 31), 31)
    evidencia = Evidence.new(5, 'USD', BigDecimal('25'), BigDecimal('58'), Date.new(2026, 5, 15), false)
    detalle = Detail.new(BigDecimal('1450'), nil, 91, 90, evidencia)
    detalle.id = 501
    partida = StatementLine.new(BigDecimal('25'))

    ConciliacionBancariaMatch.stub(:activos, MatchScopeDouble.new) do
      assert_nothing_raised { @service.send(:validar_detalle_emparejable!, conciliacion, partida, detalle, detalle.cabeza_asiento_contable) }
      partida.monto = BigDecimal('-25')
      assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
        @service.send(:validar_detalle_emparejable!, conciliacion, partida, detalle, detalle.cabeza_asiento_contable)
      end
      partida.monto = BigDecimal('25')
      evidencia.divisa_id = 7
      assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
        @service.send(:validar_detalle_emparejable!, conciliacion, partida, detalle, detalle.cabeza_asiento_contable)
      end
    end
  end

  test 'la ruta doméstica conserva comparación exacta en moneda funcional' do
    conciliacion = Conciliation.new(nil, 1, 'DOP', 91, Date.new(2026, 5, 1), Date.new(2026, 5, 31), 31)
    detalle = Detail.new(nil, BigDecimal('40'), 91, 90, nil)
    detalle.id = 502
    partida = StatementLine.new(BigDecimal('-40'))

    ConciliacionBancariaMatch.stub(:activos, MatchScopeDouble.new) do
      assert_nothing_raised { @service.send(:validar_detalle_emparejable!, conciliacion, partida, detalle, detalle.cabeza_asiento_contable) }
    end
  end

  test 'los montos de ajuste separan ganancia y pérdida por signo' do
    ganancia = @service.send(:importes_revaluacion_fx, BigDecimal('17.1256789'))
    perdida = @service.send(:importes_revaluacion_fx, BigDecimal('-8.50'))

    assert_equal BigDecimal('17.125679'), ganancia[:ganancia_revaluacion_fx]
    assert_equal BigDecimal('0'), ganancia[:perdida_revaluacion_fx]
    assert_equal BigDecimal('0'), perdida[:ganancia_revaluacion_fx]
    assert_equal BigDecimal('8.50'), perdida[:perdida_revaluacion_fx]
  end

  test 'la serialización de tasas FX conserva diez decimales sin alterar la precisión monetaria' do
    tasa = BigDecimal('58.1234567891')

    assert_equal '58.1234567891', @service.send(:decimal_rate_string, tasa)
    assert_equal '58.123457', @service.send(:decimal_string, tasa)
  end

  test 'la reversa rev3 espeja monto, cuentas, controles y roles del asiento rev2' do
    original = Detail.new(BigDecimal('120'), nil, 301, 30, nil, 'banco_ganancia_revaluacion_fx', 'ConciliacionBancaria', 6)
    propuesta = @service.send(:linea_reversa_fx, original, 1, 6)
    reverso = Detail.new(propuesta[:valor_debito], propuesta[:valor_credito], propuesta[:cuenta_contable_auxiliar_id],
      propuesta[:cuenta_contable_control_id], nil, propuesta[:rol_contable], propuesta[:origen_type], propuesta[:origen_id])
    asiento_original = Struct.new(:detalles_asientos_contables).new(DetailLines.new([original]))
    asiento_reverso = Struct.new(:detalles_asientos_contables).new(DetailLines.new([reverso]))

    assert_equal [301, 30, 'banco_ganancia_revaluacion_fx'], propuesta.values_at(
      :cuenta_contable_auxiliar_id, :cuenta_contable_control_id, :rol_contable
    )
    assert_nil propuesta[:valor_debito]
    assert_equal BigDecimal('120'), propuesta[:valor_credito]
    assert_nothing_raised { @service.send(:validar_asiento_reverso_fx!, asiento_original, asiento_reverso) }
  end

  test 'apertura toma el impacto del asiento bancario vinculado al snapshot' do
    asiento = BankSeat.new([RevaluationLine.new(91, BigDecimal('75'), nil)])

    assert_equal BigDecimal('75'), @service.send(:impacto_asiento_banco, asiento, 91)
    assert_equal BigDecimal('0'), @service.send(:impacto_asiento_banco, nil, 91)
  end

  test 'el tránsito excluye eventos de revaluación bancaria de cualquier conciliación y revisión' do
    evento_scope = QueryDouble.new
    movimientos = QueryDouble.new
    conciliacion = Conciliation.new(nil, 5, 'USD', 91, Date.new(2026, 6, 1), Date.new(2026, 6, 30), 31)

    ContabilizacionAutomatica.stub(:where, ->(**filters) { evento_scope.where(**filters) }) do
      resultado = @service.send(:transito_sin_revaluaciones, movimientos, conciliacion)
      assert_same movimientos, resultado
    end

    filtro_evento = evento_scope.where_calls.last
    assert_equal 'revaluacion_bancaria_fx', filtro_evento.last[:evento_key]
    assert_equal 'ConciliacionBancaria', filtro_evento.last[:origen_type]
    assert_equal :cabeza_asiento_contable_id, evento_scope.selected.first
    assert movimientos.not_calls.any? { |_args, kwargs| kwargs.dig(:cabezas_asientos_contables, :id).equal?(evento_scope) }
  end

  test 'usa la política de apertura y bloquea rangos que cruzan una nueva vigencia' do
    inicio = Date.new(2026, 5, 1)
    vigente = Config.new(11, 2, Date.new(2026, 4, 1), PolicyCollection.new(Policy.new('conciliacion_bancaria_fx')))
    siguiente = Config.new(12, 3, Date.new(2026, 6, 1), PolicyCollection.new(Policy.new('conciliacion_bancaria_fx')))
    relation = ConfigRelationDouble.new([vigente, siguiente])
    query = ->(*_args, **_kwargs) { relation }

    Contabilidad::AdvisoryLock.stub(:acquire!, true) do
      ::ConfiguracionMonedaExtranjera.stub(:where, query) do
        politica, config = @service.send(:politica_fx_vigente!, inicio, Date.new(2026, 5, 31))
        assert_equal vigente, config
        assert_equal 'conciliacion_bancaria_fx', politica.evento_key

        assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
          @service.send(:politica_fx_vigente!, inicio, Date.new(2026, 6, 30))
        end
      end
    end
  end

  test 'bloquea cuando falta una configuración FX publicada que cubra el rango' do
    relation = ConfigRelationDouble.new([])
    query = ->(*_args, **_kwargs) { relation }

    Contabilidad::AdvisoryLock.stub(:acquire!, true) do
      ::ConfiguracionMonedaExtranjera.stub(:where, query) do
        assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
          @service.send(:politica_fx_vigente!, Date.new(2026, 5, 1), Date.new(2026, 5, 31))
        end
      end
    end
  end

  test 'bloquea la conversión FX si falta la tasa requerida' do
    fecha = Date.new(2026, 5, 31)
    divisa = Currency.new(5, 'USD')
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
      @service.send(:tasa_fx!, divisa, fecha, 'captura_manual', nil, 'cierre')
    end

    ::TasaCambio.stub(:where, RateRelationDouble.new) do
      assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
        @service.send(:tasa_fx!, divisa, fecha, 'tasa_cambio_por_fecha', nil, 'cierre')
      end
    end
  end

  test 'bloquea el cierre FX si no hay plantilla vigente para la fecha del asiento' do
    ::PlantillaAsientoAutomatico.stub(:vigente, EmptyTemplateRelation.new) do
      assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
        @service.send(:generar_ajuste_revaluacion_fx!, nil, nil, nil, BigDecimal('10'), nil,
          fecha: Date.new(2026, 5, 31), revision: 2)
      end
    end
  end
end
