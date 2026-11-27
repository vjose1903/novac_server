require 'test_helper'

class InventarioAperturaTest < ActiveSupport::TestCase
  ArticuloStub = Struct.new(:id)
  ArticuloAprobacionStub = Struct.new(:id, :existencia, :updated_at) do
    def update_columns(attrs)
      self.existencia = attrs.fetch(:existencia)
      self.updated_at = attrs.fetch(:updated_at)
    end
  end
  DetalleAprobacionStub = Struct.new(
    :articulo_id, :articulo, :cantidad_base, :costo_unitario_funcional,
    :valor_funcional, :existencia_snapshot, :articulo_updated_at_snapshot
  )

  class RelationStub
    def initialize(rows)
      @rows = rows
    end

    def includes(*) = @rows
    def lock = self
    def order(*) = self
    def to_a = @rows
  end

  class QueryStub
    def initialize(status = 'aprobada', lock_recorder: nil)
      @status = status
      @lock_recorder = lock_recorder
    end

    def where(*) = self
    def exists? = false
    def pick(*) = @status
    def lock(value = true)
      @lock_recorder << value if @lock_recorder
      self
    end
  end
  QueryStub.define_method(:not) { |*| self }

  class ParentStateQueryFactory
    def initialize(lock_recorder)
      @lock_recorder = lock_recorder
    end

    def call(*args, **kwargs)
      id = kwargs[:id] || args.first&.dig(:id)
      QueryStub.new(id.to_i == 100 ? 'borrador' : 'aprobada', lock_recorder: @lock_recorder)
    end
  end

  class OpeningStub
    attr_accessor :estado, :approval_request_key, :user_aprobador, :aprobada_at
    attr_reader :fecha_corte, :detalles, :id

    def initialize(fecha_corte:, estado:, detalles:, approval_request_key: nil, fail_update: false)
      @fecha_corte = fecha_corte
      @id = 100
      @estado = estado
      @detalles = RelationStub.new(detalles)
      @approval_request_key = approval_request_key
      @fail_update = fail_update
    end

    def lock! = self

    def update!(attrs)
      raise 'simulated persistence failure' if @fail_update
      attrs.each { |key, value| public_send("#{key}=", value) }
    end
  end

  def setup
    @service = Inventario::Apertura.new
  end

  test 'normaliza cada articulo a valor funcional sin perder decimales de cantidad' do
    @service.stub(:articulos_inventariables, [ArticuloStub.new(4), ArticuloStub.new(9)]) do
      rows = @service.send(:normalizar_detalles, [
        linea(4, '1.25', '15.50'),
        linea(9, '0', '0')
      ])

      assert_equal BigDecimal('1.25'), rows.first[:cantidad_base]
      assert_equal BigDecimal('15.50'), rows.first[:costo_unitario_funcional]
      assert_equal BigDecimal('19.375'), rows.first[:valor_funcional]
      assert_equal BigDecimal('0'), rows.last[:valor_funcional]
    end
  end

  test 'acepta hashes con claves string y ceros decimales excedentes' do
    @service.stub(:articulos_inventariables, [ArticuloStub.new(4)]) do
      rows = @service.send(:normalizar_detalles, [
        linea(4, '1.0000000', '5.100000000000').transform_keys(&:to_s)
      ])

      assert_equal BigDecimal('1'), rows.first[:cantidad_base]
      assert_equal BigDecimal('5.1'), rows.first[:costo_unitario_funcional]
    end
  end

  test 'rechaza lineas duplicadas y articulos omitidos' do
    @service.stub(:articulos_inventariables, [ArticuloStub.new(4), ArticuloStub.new(9)]) do
      duplicate_rows = [
        linea(4, '1', '1'),
        linea(4, '1', '1')
      ]
      assert_raises(Inventario::Apertura::Error) { @service.send(:normalizar_detalles, duplicate_rows) }

      omitted_rows = [linea(4, '1', '1')]
      assert_raises(Inventario::Apertura::Error) { @service.send(:normalizar_detalles, omitted_rows) }
    end
  end

  test 'rechaza cantidades negativas, costos con precisión excesiva y costo sin existencia' do
    @service.stub(:articulos_inventariables, [ArticuloStub.new(4)]) do
      assert_raises(Inventario::Apertura::Error) do
        @service.send(:normalizar_detalles, [linea(4, '-1', '1')])
      end
      assert_raises(Inventario::Apertura::Error) do
        @service.send(:normalizar_detalles, [linea(4, '1', '1.12345678901')])
      end
      assert_raises(Inventario::Apertura::Error) do
        @service.send(:normalizar_detalles, [linea(4, '0', '1')])
      end
    end
  end

  test 'rechaza rangos que desbordan cantidad, costo o valor funcional' do
    @service.stub(:articulos_inventariables, [ArticuloStub.new(4)]) do
      assert_raises(Inventario::Apertura::Error) do
        @service.send(:normalizar_detalles, [linea(4, '100000000000000', '1')])
      end
      assert_raises(Inventario::Apertura::Error) do
        @service.send(:normalizar_detalles, [linea(4, '1', '100000000000000')])
      end
      assert_raises(Inventario::Apertura::Error) do
        @service.send(:normalizar_detalles, [linea(4, '10000000000000', '10000')])
      end
    end
  end

  test 'no permite aprobar una apertura con fecha pasada' do
    apertura, articulo = apertura_de_prueba(fecha: Date.yesterday)

    with_aprobacion_stubs(apertura, articulo) do
      assert_raises(Inventario::Apertura::Error) do
        @service.aprobar!(apertura: apertura, request_key: 'approval-key', actor: Object.new)
      end
    end
    assert_equal BigDecimal('10'), BigDecimal(articulo.existencia.to_s)
  end

  test 'solo acepta la fecha actual para aprobar' do
    assert_raises(Inventario::Apertura::Error) do
      @service.send(:validar_fecha_apertura!, Date.yesterday)
    end
    assert_nil @service.send(:validar_fecha_apertura!, Date.current)
  end

  test 'bloquea guardar el borrador si el snapshot ya quedó obsoleto' do
    articulo = ArticuloAprobacionStub.new(4, 11.0, Time.zone.now)
    fila = {
      articulo: articulo,
      existencia_snapshot: BigDecimal('10'),
      articulo_updated_at_snapshot: articulo.updated_at
    }

    assert_raises(Inventario::Apertura::Error) do
      @service.send(:validar_snapshots_vigentes!, [fila])
    end
  end

  test 'rechaza aprobación si cambió existencia o updated_at desde la captura' do
    apertura, articulo = apertura_de_prueba(fecha: Date.current)
    articulo.existencia = 11

    with_aprobacion_stubs(apertura, articulo) do |state|
      assert_raises(Inventario::Apertura::Error) do
        @service.aprobar!(apertura: apertura, request_key: 'approval-key', actor: Object.new)
      end
      assert_empty state[:saldos]
      assert_empty state[:movimientos]
    end
  end

  test 'aprueba una sola vez, sincroniza existencia y permite reintento idempotente' do
    apertura, articulo = apertura_de_prueba(fecha: Date.current)
    with_aprobacion_stubs(apertura, articulo) do |state|
      result = @service.aprobar!(apertura: apertura, request_key: 'approval-key', actor: :contador)
      assert_same apertura, result
      assert_equal 1, state[:saldos].length
      assert_equal 1, state[:movimientos].length
      assert_equal 1, state[:physical].length
      assert_includes state[:locks], 'LOCK TABLE articulos IN SHARE ROW EXCLUSIVE MODE'
      assert_equal BigDecimal('5.5'), articulo.existencia
      assert_equal 'aprobada', apertura.estado

      assert_same apertura, @service.aprobar!(apertura: apertura, request_key: 'approval-key', actor: nil)
      assert_equal 1, state[:movimientos].length
    end
  end

  test 'aprobación sincroniza la existencia por movimiento físico y no asigna el saldo directamente' do
    source = File.read(Rails.root.join('app/services/inventario/apertura.rb'))

    assert_includes source, 'Inventario::MovimientoFisico.sincronizar_existencia!'
    refute_match(/articulo\.update_columns\(existencia:/, source)
  end

  test 'no persiste parcialmente si falla el guardado final de la apertura' do
    apertura, articulo = apertura_de_prueba(fecha: Date.current, fail_update: true)
    with_aprobacion_stubs(apertura, articulo) do |state|
      assert_raises(RuntimeError) do
        @service.aprobar!(apertura: apertura, request_key: 'approval-key', actor: :contador)
      end
      assert_empty state[:saldos]
      assert_empty state[:movimientos]
      assert_equal BigDecimal('10'), BigDecimal(articulo.existencia.to_s)
    end
  end

  test 'no crea saldo si el periodo fiscal está cerrado' do
    apertura, articulo = apertura_de_prueba(fecha: Date.current)
    closed_period = PeriodoFiscal::PeriodoCerradoError.new('mes cerrado')
    with_aprobacion_stubs(apertura, articulo, period_error: closed_period) do |state|
      assert_raises(PeriodoFiscal::PeriodoCerradoError) do
        @service.aprobar!(apertura: apertura, request_key: 'approval-key', actor: :contador)
      end
      assert_empty state[:saldos]
      assert_empty state[:movimientos]
      assert_equal BigDecimal('10'), BigDecimal(articulo.existencia.to_s)
    end
  end

  test 'parent cargado como borrador no permite mutar ni borrar registros aprobados persistidos' do
    apertura = AperturaInventario.new(estado: 'borrador')
    apertura.stub(:persisted?, true) do
      apertura.stub(:estado_in_database, 'aprobada') do
        assert_equal :abort, catch(:abort) { apertura.send(:bloquear_actualizacion_aprobada); :continued }
        assert_equal :abort, catch(:abort) { apertura.send(:bloquear_eliminacion_aprobada); :continued }
      end
    end

    detalle = AperturaInventarioDetalle.new
    padre_en_cache = OpeningStub.new(fecha_corte: Date.current, estado: 'borrador', detalles: [])
    lock_values = []
    detalle.stub(:persisted?, true) do
      detalle.stub(:apertura_inventario_id_in_database, 99) do
        detalle.stub(:apertura_inventario_id, 100) do
          detalle.stub(:apertura_inventario, padre_en_cache) do
            AperturaInventario.stub(:where, ParentStateQueryFactory.new(lock_values)) do
              detalle.send(:solo_borrador)
              assert detalle.errors.any?
              assert_equal :abort, catch(:abort) do
                detalle.send(:bloquear_actualizacion_fuera_de_borrador)
                :continued
              end
              assert_equal :abort, catch(:abort) do
                detalle.send(:bloquear_eliminacion_aprobada)
                :continued
              end
              assert_operator lock_values.count(true), :>=, 4
            end
          end
        end
      end
    end
  end

  private

  def linea(id, cantidad, costo)
    {
      articulo_id: id,
      cantidad_base: cantidad,
      costo_unitario_funcional: costo,
      existencia_snapshot: '0',
      articulo_updated_at_snapshot: Time.zone.now.iso8601(6)
    }
  end

  def apertura_de_prueba(fecha:, fail_update: false)
    articulo = ArticuloAprobacionStub.new(4, 10.0, Time.zone.now)
    detalle = DetalleAprobacionStub.new(
      4, articulo, BigDecimal('5.5'), BigDecimal('2'), BigDecimal('11'),
      BigDecimal('10'), articulo.updated_at
    )
    [OpeningStub.new(fecha_corte: fecha, estado: 'borrador', detalles: [detalle], fail_update: fail_update), articulo]
  end

  def with_aprobacion_stubs(apertura, articulo, period_error: nil)
    state = { saldos: [], movimientos: [], physical: [], locks: [] }
    relation = RelationStub.new([articulo])
    database = Object.new
    database.define_singleton_method(:execute) do |sql|
      state[:locks] << sql
      true
    end
    transaction = lambda do |&block|
      old_stock = articulo.existencia
      old_updated_at = articulo.updated_at
      begin
        block.call
      rescue StandardError
        state[:saldos].clear
        state[:movimientos].clear
        state[:physical].clear
        articulo.existencia = old_stock
        articulo.updated_at = old_updated_at
        raise
      end
    end
    period_check = lambda do |*|
      raise period_error if period_error
      true
    end

    @service.stub(:articulos_inventariables, relation) do
      AperturaInventario.stub(:transaction, transaction) do
        AperturaInventario.stub(:connection, database) do
          AperturaInventario.stub(:where, QueryStub.new) do
            Contabilidad::AdvisoryLock.stub(:acquire!, true) do
              PeriodoFiscal.stub(:with_open_period_for!, period_check) do
                SaldoInventarioValorizado.stub(:create!, ->(**attrs) do
                  state[:saldos] << attrs
                  attrs
                end) do
                  MovimientoInventarioValorizado.stub(:create!, ->(**attrs) do
                    state[:movimientos] << attrs
                    attrs
                  end) do
                    Inventario::MovimientoFisico.stub(:sincronizar_existencia!, lambda { |articulo:, existencia_objetivo:, **attrs|
                      state[:physical] << { articulo_id: articulo.id, existencia_objetivo: existencia_objetivo, attrs: attrs }
                      articulo.existencia = existencia_objetivo
                      Response.new
                    }) do
                      yield state
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end
end
