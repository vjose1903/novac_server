require 'test_helper'
require 'minitest/mock'

class ContabilidadEfectivoFxEfeTest < ActiveSupport::TestCase
  Relation = Struct.new(:rows) do
    def includes(*) = self
    def joins(*) = self
    def where(*) = self
    def order(*) = self
    def pluck(*) = rows
    def find_by(*) = rows.first
    def to_a = rows
  end
  Opening = Struct.new(:id, :periodo_fiscal, :configuracion_flujo_efectivo, :detalles)
  Period = Struct.new(:fecha_inicio)
  Config = Struct.new(:publicada_at, :vigente_desde, :cuentas_efectivo_configuradas, :politicas_monedas_extranjeras)
  Account = Struct.new(:cuenta_contable_id, :tipo)
  Policy = Struct.new(:fuente_tasa) do
    def find_by(*) = self
  end
  Position = Struct.new(:id, :cuenta_contable_id, :divisa_id, :divisa_codigo_snapshot, :unidades,
    :tasa_aplicada, :importe_funcional, :fecha_tasa, :fuente_tasa, :liberada_at,
    :detalle_asiento_contable_id, :detalle_asiento_contable, keyword_init: true)
  Evidence = Struct.new(:divisa_id, :divisa_codigo_snapshot, :es_moneda_funcional_snapshot, :importe_divisa,
    :tasa_aplicada, :fecha_tasa, :ajuste_redondeo_funcional, keyword_init: true)
  Head = Struct.new(:id, :fecha_equivalente, :estado, :is_validated, :tipo, :comentario, :codigo,
    :contabilizacion_automatica, :detalles_asientos_contables, keyword_init: true) do
    def estado? = estado
    def is_validated? = is_validated
  end
  Line = Struct.new(:id, :cabeza_asiento_contable_id, :cabeza_asiento_contable, :cuenta_contable_auxiliar_id,
    :cuenta_contable_auxiliar, :valor_debito, :valor_credito, :valor_debito_decimal, :valor_credito_decimal,
    :rol_contable, :origen_type, :origen_id, :evidencia_moneda_detalle_asiento, keyword_init: true)
  Posting = Struct.new(:id, :evento_key, :origen_type, :origen_id, :revision, :plantilla_key, :plantilla_version,
    :fecha, :cabeza_asiento_contable_id, keyword_init: true) do
    def procesada? = true
    def procesada_historicamente? = true
  end
  Reversal = Struct.new(:contabilizacion_automatica_id, :cabeza_asiento_contable_id, :fecha_efectiva)
  Closing = Struct.new(:id, :cuenta_bancaria_id, :cuenta_contable_id, :divisa_id, :divisa_codigo_snapshot, :fecha_desde, :fecha_hasta,
    :configuracion_moneda_extranjera_id,
    :configuracion_moneda_extranjera, :fuente_tasa_snapshot, :tasa_cambio_cierre_id, :fecha_tasa_cierre,
    :tasa_cierre_snapshot, :saldo_final_extracto, :saldo_final_funcional_snapshot, :saldo_libro_final,
    :movimientos_gl_transito, :diferencia_cierre, :asiento_revaluacion_apertura, :asiento_revaluacion_cierre,
    :asiento_reversa_revaluacion_id, :reversion_conciliacion_bancaria, :cobertura_transitos_snapshot, :estado, keyword_init: true)
  Transit = Struct.new(:detalle_asiento_contable_id, :detalle_asiento_contable, :conciliacion_bancaria,
    :monto_snapshot, :fecha_snapshot, :codigo_snapshot, :tipo, :divisa_id_snapshot, :divisa_codigo_snapshot,
    :monto_divisa_snapshot, :tasa_snapshot, :fecha_tasa_snapshot, keyword_init: true)

  def setup
    @desde = Date.new(2026, 1, 1)
    @hasta = Date.new(2026, 1, 31)
    @servicio = Contabilidad::EfectivoFxEfe.new
    @config = Config.new(@desde, @desde, [Account.new(10)], Policy.new('captura_manual'))
    apertura_gl = Head.new(id: 1, fecha_equivalente: @desde - 1, estado: true, is_validated: true,
      tipo: AsientoContable.manual, comentario: 'APERTURA EFECTIVO FX: saldo')
    linea_apertura = Line.new(id: 1, cabeza_asiento_contable: apertura_gl, cuenta_contable_auxiliar_id: 10, valor_debito: 2400)
    posicion = Position.new(id: 1, cuenta_contable_id: 10, divisa_id: 2, divisa_codigo_snapshot: 'USD', unidades: 40,
      tasa_aplicada: 60, importe_funcional: 2400, fecha_tasa: @desde, fuente_tasa: 'manual',
      detalle_asiento_contable_id: 1, detalle_asiento_contable: linea_apertura)
    @apertura = Opening.new(1, Period.new(@desde), @config, [posicion])
    movimiento = Head.new(id: 2, fecha_equivalente: @desde + 5)
    @linea_movimiento = Line.new(id: 2, cabeza_asiento_contable_id: 2, cabeza_asiento_contable: movimiento,
      cuenta_contable_auxiliar_id: 10, valor_debito: 610,
      evidencia_moneda_detalle_asiento: Evidence.new(divisa_id: 2, divisa_codigo_snapshot: 'USD',
        es_moneda_funcional_snapshot: false, importe_divisa: 10, tasa_aplicada: 61, fecha_tasa: @desde + 5,
        ajuste_redondeo_funcional: 0))
    cierre_gl = Head.new(id: 3, fecha_equivalente: @hasta)
    cierre_gl.contabilizacion_automatica = Posting.new(id: 3, evento_key: 'revaluacion_bancaria_fx',
      origen_type: 'ConciliacionBancaria', origen_id: 1, revision: 2, plantilla_key: 'revaluacion_bancaria_fx',
      plantilla_version: 1, fecha: @hasta, cabeza_asiento_contable_id: 3)
    @linea_revaluacion = Line.new(id: 3, cabeza_asiento_contable_id: 3, cabeza_asiento_contable: cierre_gl,
      cuenta_contable_auxiliar_id: 10, valor_debito: 90, rol_contable: 'banco_ganancia_revaluacion_fx',
      origen_type: 'ConciliacionBancaria', origen_id: 1)
    resultado = Line.new(id: 4, cuenta_contable_auxiliar_id: 20, cuenta_contable_auxiliar: Account.new(20, 'N'),
      valor_credito: 90, rol_contable: 'ganancia_no_realizada_fx')
    cierre_gl.detalles_asientos_contables = [@linea_revaluacion, resultado]
    @cierre = Closing.new(id: 1, cuenta_bancaria_id: 101, cuenta_contable_id: 10, divisa_id: 2, divisa_codigo_snapshot: 'USD',
      fecha_desde: @desde, fecha_hasta: @hasta, configuracion_moneda_extranjera_id: 8, configuracion_moneda_extranjera: @config,
      fuente_tasa_snapshot: 'captura_manual', fecha_tasa_cierre: @hasta, tasa_cierre_snapshot: 62,
      saldo_final_extracto: 50, saldo_final_funcional_snapshot: 3100, saldo_libro_final: 3100,
      movimientos_gl_transito: 0, diferencia_cierre: 0, asiento_revaluacion_cierre: cierre_gl,
      cobertura_transitos_snapshot: { 'version' => 2, 'filas' => [] }, estado: 'cerrada')
    @lineas = [linea_apertura, @linea_movimiento, @linea_revaluacion]
    @cierres = [@cierre]
    @matches = [[1, 2]]
  end

  test 'concilia unidades y libro con el cierre histórico y separa la revaluación del flujo' do
    resultado = evaluar
    assert_equal 'conciliada', resultado[:estado]
    assert_equal BigDecimal('90'), resultado[:efecto_cambiario]
    assert_equal [3], resultado[:lineas_efecto_ids]
    assert_equal [20], resultado[:cuentas_resultado_ids]
    assert_equal [1], resultado[:conciliaciones_bancarias_ids]
  end

  test 'las asociaciones del circuito resuelven sus modelos explícitos' do
    asociaciones = {
      ConfiguracionFlujoEfectivo => {
        cuentas_efectivo_configuradas: 'CuentaEfectivoConfigurada',
        politicas_flujo_efectivo: 'PoliticaFlujoEfectivo',
        reglas_flujo_efectivo: 'ReglaFlujoEfectivo'
      },
      ConciliacionBancaria => { partidas_extractos_bancarios: 'PartidaExtractoBancario' },
      DetalleAsientoContable => { eventos_clasificacion_manual_flujo_efectivo: 'EventoClasificacionManualFlujoEfectivo' },
      CabezaAsientoContable => { detalles_asientos_contables: 'DetalleAsientoContable' }
    }
    asociaciones.each do |modelo, relaciones|
      relaciones.each { |nombre, clase| assert_equal clase, modelo.reflect_on_association(nombre).klass.name }
    end
  end

  test 'bloquea sin tasa de cierre verificable o con tránsito pendiente' do
    @cierre.fecha_tasa_cierre = nil
    resultado = evaluar
    assert_nil resultado[:efecto_cambiario]
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'cierre_fx_no_conciliado'

    @cierre.fecha_tasa_cierre = @hasta
    @cierre.movimientos_gl_transito = nil
    assert_includes evaluar[:bloqueos].map { |item| item[:codigo] }, 'cierre_fx_no_conciliado'
  end

  test 'bloquea movimientos sin evidencia y revaluaciones que no coinciden con su contrapartida' do
    @linea_movimiento.evidencia_moneda_detalle_asiento = nil
    @linea_revaluacion.cabeza_asiento_contable.detalles_asientos_contables.last.valor_credito = 89
    codigos = evaluar[:bloqueos].map { |item| item[:codigo] }
    assert_includes codigos, 'movimiento_efectivo_sin_evidencia_fx'
    assert_includes codigos, 'revaluacion_fx_sin_vinculo'
  end

  test 'bloquea movimientos sin match aunque el tránsito neto del cierre sea cero' do
    @matches = []
    resultado = evaluar
    assert_nil resultado[:efecto_cambiario]
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'cierre_fx_con_movimientos_sin_conciliar'
  end

  test 'concilia un tránsito FX histórico sin tratarlo como flujo adicional ni exigir match posterior' do
    cabeza = @linea_movimiento.cabeza_asiento_contable
    cabeza.estado = cabeza.is_validated = true
    cabeza.codigo = 'A2'
    transito = Transit.new(detalle_asiento_contable_id: 2, detalle_asiento_contable: @linea_movimiento,
      conciliacion_bancaria: @cierre, monto_snapshot: BigDecimal('610'), fecha_snapshot: cabeza.fecha_equivalente,
      codigo_snapshot: 'A2', tipo: 'deposito_transito', divisa_id_snapshot: 2, divisa_codigo_snapshot: 'USD',
      monto_divisa_snapshot: BigDecimal('10'), tasa_snapshot: BigDecimal('61'), fecha_tasa_snapshot: cabeza.fecha_equivalente)
    @cierre.saldo_final_extracto = 40
    @cierre.saldo_final_funcional_snapshot = 2480
    @cierre.saldo_libro_final = 3090
    @cierre.movimientos_gl_transito = 610
    @linea_revaluacion.valor_debito = 80
    @linea_revaluacion.cabeza_asiento_contable.detalles_asientos_contables.last.valor_credito = 80
    @matches = []
    @cierre.cobertura_transitos_snapshot = Contabilidad::TransitosBancarios.new.cobertura([transito], fx: true)
    TransitoBancario.stub(:includes, Relation.new([transito])) do
      resultado = evaluar
      assert_equal 'conciliada', resultado[:estado], resultado[:bloqueos].inspect
      assert_equal BigDecimal('80'), resultado[:efecto_cambiario]
      assert_equal resultado, evaluar
      transito.tasa_snapshot = 60
      assert_includes evaluar[:bloqueos].map { |item| item[:codigo] }, 'cierre_fx_no_conciliado'
    end
  end

  test 'no presume cobertura vacía para un cierre legado aun cuando el neto sea cero' do
    @cierre.cobertura_transitos_snapshot = nil
    assert_includes evaluar[:bloqueos].map { |item| item[:codigo] }, 'cierre_fx_no_conciliado'
  end

  test 'requiere un cierre para el corte inicial si el rango empieza después de la apertura' do
    resultado = evaluar(desde: @desde + 10)
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'cierre_fx_sin_tasa_verificable'
    assert_nil resultado[:efecto_cambiario]
  end

  test 'admite un auxiliar nuevo desde cero con cierre histórico verificable' do
    cierre_nuevo = @cierre.dup
    cierre_nuevo.id = 2
    cierre_nuevo.cuenta_bancaria_id = 102
    cierre_nuevo.cuenta_contable_id = 11
    cierre_nuevo.divisa_id = 3
    cierre_nuevo.divisa_codigo_snapshot = 'EUR'
    cierre_nuevo.saldo_final_extracto = 0
    cierre_nuevo.saldo_final_funcional_snapshot = 0
    cierre_nuevo.saldo_libro_final = 0
    cierre_nuevo.asiento_revaluacion_cierre = nil
    @cierres << cierre_nuevo
    resultado = evaluar(cuentas: [10, 11])
    assert_equal 'conciliada', resultado[:estado]
    assert_equal [1, 2], resultado[:conciliaciones_bancarias_ids]
    assert_equal BigDecimal('90'), resultado[:efecto_cambiario]
  end

  test 'no presume cero para un auxiliar nuevo con historia anterior al corte' do
    anterior = @linea_movimiento.dup
    anterior.id = 7
    anterior.cuenta_contable_auxiliar_id = 11
    anterior.cabeza_asiento_contable = Head.new(id: 7, fecha_equivalente: @desde - 1)
    anterior.evidencia_moneda_detalle_asiento = anterior.evidencia_moneda_detalle_asiento.dup
    anterior.evidencia_moneda_detalle_asiento.es_moneda_funcional_snapshot = true
    anterior.evidencia_moneda_detalle_asiento.divisa_id = 1
    anterior.evidencia_moneda_detalle_asiento.tasa_aplicada = 1
    anterior.evidencia_moneda_detalle_asiento.importe_divisa = 610
    @lineas.unshift(anterior)
    resultado = evaluar(cuentas: [10, 11])
    assert_nil resultado[:efecto_cambiario]
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'cuenta_nueva_con_historia_sin_apertura'
  end

  test 'bloquea dos divisas en el mismo auxiliar aunque coincidan las cuentas GL' do
    @linea_movimiento.evidencia_moneda_detalle_asiento.divisa_id = 3
    @linea_movimiento.evidencia_moneda_detalle_asiento.divisa_codigo_snapshot = 'EUR'
    resultado = evaluar
    assert_nil resultado[:efecto_cambiario]
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'auxiliar_fx_multimoneda_ambiguo'
  end

  test 'bloquea dos bancos históricos que comparten auxiliar y divisa' do
    otro = @cierre.dup
    otro.id = 2
    otro.cuenta_bancaria_id = 102
    otro.asiento_revaluacion_cierre = nil
    @cierres << otro
    resultado = evaluar
    assert_nil resultado[:efecto_cambiario]
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'identidad_bancaria_fx_ambigua'
  end

  test 'el indirecto bloquea una cuenta que mezcla revaluación y otros resultados' do
    reportes = Contabilidad::ReportesContables.new
    fx = { cuentas_resultado_ids: [20], lineas_resultado_ids: [4] }
    DetalleAsientoContable.stub(:joins, Relation.new([[4, 20]])) do
      assert_empty reportes.send(:diagnosticar_cuentas_resultado_fx_compartidas, fx, @desde, @hasta)
    end
    DetalleAsientoContable.stub(:joins, Relation.new([[4, 20], [7, 20]])) do
      bloqueos = reportes.send(:diagnosticar_cuentas_resultado_fx_compartidas, fx, @desde, @hasta)
      assert_equal 'cuenta_revaluacion_fx_compartida', bloqueos.first[:codigo]
      assert_equal [7], bloqueos.first[:detalles_asiento_contable_ids]
    end
  end

  test 'no calcula efecto sin apertura aprobada' do
    @apertura = nil
    resultado = evaluar
    assert_nil resultado[:efecto_cambiario]
    assert_includes resultado[:bloqueos].map { |item| item[:codigo] }, 'apertura_fx_ausente'
  end

  test 'solo excluye una reversa enlazada que invierte exactamente la revaluación original' do
    fecha = @hasta + 1
    cabeza = Head.new(id: 4, fecha_equivalente: fecha)
    posting = Posting.new(id: 4, evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria',
      origen_id: 1, revision: 3, plantilla_key: 'revaluacion_bancaria_fx', plantilla_version: 1,
      fecha: fecha, cabeza_asiento_contable_id: 4)
    cabeza.contabilizacion_automatica = posting
    banco = Line.new(id: 5, cabeza_asiento_contable_id: 4, cabeza_asiento_contable: cabeza,
      cuenta_contable_auxiliar_id: 10, valor_credito: 90, rol_contable: 'banco_ganancia_revaluacion_fx',
      origen_type: 'ConciliacionBancaria', origen_id: 1)
    resultado = Line.new(id: 6, cuenta_contable_auxiliar_id: 20, cuenta_contable_auxiliar: Account.new(20, 'N'),
      valor_debito: 90, rol_contable: 'ganancia_no_realizada_fx')
    cabeza.detalles_asientos_contables = [banco, resultado]
    @cierre.asiento_reversa_revaluacion_id = 4
    @cierre.reversion_conciliacion_bancaria = Reversal.new(4, 4, fecha)
    assert @servicio.send(:revaluacion_valida?, banco, posting, { cierre: @cierre, revision: 3 })

    banco.valor_credito = 89
    assert_not @servicio.send(:revaluacion_valida?, banco, posting, { cierre: @cierre, revision: 3 })
  end

  private

  def evaluar(desde: @desde, cuentas: [10])
    AperturaEfectivoDivisa.stub(:includes, Relation.new([@apertura])) do
      DetalleAsientoContable.stub(:joins, Relation.new(@lineas)) do
        ConciliacionBancaria.stub(:where, Relation.new(@cierres)) do
          ConciliacionBancariaMatch.stub(:activos, Relation.new(@matches)) do
            @servicio.evaluar(cuentas_ids: cuentas, desde: desde, hasta: @hasta)
          end
        end
      end
    end
  end
end
