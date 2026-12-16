require 'test_helper'
require 'minitest/mock'

class InventarioDevolucionCompraWacTest < ActiveSupport::TestCase
  Saldo = Struct.new(:cantidad_base, :valor_funcional, :costo_promedio_funcional)
  Lookup = Struct.new(:record) do
    def find(*) = record
    def find_by(*) = record
  end
  Detail = Struct.new(:id, :naturaleza, :detalle_factura_id, :detalle_factura, :cantidad_base,
    :unidad_origen_snapshot, :movimiento_inventario_valorizado, :movimiento_wac_devolucion, keyword_init: true) do
    def update!(attrs)
      self.movimiento_wac_devolucion = attrs.fetch(:movimiento_wac_devolucion)
    end
  end

  test 'el costo histórico puede salir parcialmente sin perder valor del saldo' do
    saldo = Saldo.new(10.to_d, 150.to_d, 15.to_d)
    resultado = calcular(saldo, 4, 10, 40)
    assert_equal 6.to_d, resultado[:cantidad_base]
    assert_equal 110.to_d, resultado[:valor_funcional]
    assert_equal 40.to_d, resultado[:valor_movimiento]
  end

  test 'la última devolución histórica no puede borrar ni crear valor al quedar cero unidades' do
    saldo = Saldo.new(4.to_d, 60.to_d, 15.to_d)
    [10, 20].each do |costo|
      error = assert_raises(Inventario::LedgerValorizado::Error) { calcular(saldo, 4, costo, costo * 4) }
      assert_match(/valor WAC sin unidades/, error.message)
    end
    assert_equal 0.to_d, calcular(saldo, 4, 15, 60)[:valor_funcional]
  end

  test 'el promedio vigente consume el valor completo al agotar las unidades' do
    saldo = Saldo.new(4.to_d, 60.to_d, 15.to_d)
    resultado = Inventario::LedgerValorizado.send(:calcular_saldo!, saldo, 'devolucion_compra', 'salida', 4.to_d, nil, nil)
    assert_equal 60.to_d, resultado[:valor_movimiento]
    assert_equal 0.to_d, resultado[:cantidad_base]
    assert_equal 0.to_d, resultado[:valor_funcional]
  end

  test 'la devolución exige paridad física y WAC antes de escribir' do
    with_devolucion(fisico: 5, valorizado: 4) do |writer, nota, _detalle, _llamadas|
      error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
        writer.send(:registrar_devoluciones_fisicas!, nota, 9)
      end
      assert_match(/existencia física y el saldo WAC/, error.message)
    end
  end

  test 'el procesamiento toma el lock de inventario antes de CxP' do
    orden = []
    transaction = ->(&bloque) { bloque.call }
    inventario = -> { orden << :inventario }
    cxp = ->(_key) { orden << :cxp; raise 'detener después del lock' }
    ActiveRecord::Base.stub(:transaction, transaction) do
      Inventario::Ledger.stub(:lock!, inventario) do
        Contabilidad::AdvisoryLock.stub(:acquire!, cxp) do
          assert_raises(RuntimeError) do
            Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(nota: nil, usuario_creador_id: 9)
          end
        end
      end
    end
    assert_equal [:inventario, :cxp], orden
  end

  test 'las políticas de origen y promedio se aplican bajo los locks y conservan la fuente' do
    %w[revertir_costo_origen promedio_vigente].each do |politica|
      with_devolucion(politica: politica) do |writer, nota, detalle, llamadas|
        resultados = writer.send(:registrar_devoluciones_fisicas!, nota, 9)
        assert_equal [detalle.id], resultados.keys
        assert_equal [:inventario, :configuracion, :wac, :fisico], llamadas.map(&:first)
        argumentos = llamadas.find { |tipo, _| tipo == :wac }.last
        assert_equal 'devolucion_compra', argumentos[:tipo]
        assert_equal detalle.movimiento_inventario_valorizado.costo_unitario_funcional, argumentos[:costo_unitario_funcional] if politica == 'revertir_costo_origen'
        assert_nil argumentos[:costo_unitario_funcional] if politica == 'promedio_vigente'
        assert_equal resultados[detalle.id], detalle.movimiento_wac_devolucion
      end
    end
  end

  private

  def calcular(saldo, cantidad, costo, valor)
    Inventario::LedgerValorizado.send(:calcular_saldo!, saldo, 'devolucion_compra', 'salida',
      cantidad.to_d, costo.to_d, nil, valor.to_d)
  end

  def with_devolucion(fisico: 4, valorizado: 4, politica: 'revertir_costo_origen')
    llamadas = []
    articulo = Struct.new(:id, :existencia).new(10, fisico)
    factura = Struct.new(:articulo_id).new(10)
    fuente = Struct.new(:tipo, :direccion, :articulo_id, :origen_type, :origen_id,
      :origen_detalle_type, :origen_detalle_id, :cantidad_base, :costo_unitario_funcional)
      .new('compra', 'entrada', 10, 'CabeceraFactura', 12, 'DetalleFactura', 13, 8, 10.to_d)
    detalle = Detail.new(id: 14, naturaleza: 'devolucion_fisica', detalle_factura_id: 13,
      detalle_factura: factura, cantidad_base: 2.to_d, unidad_origen_snapshot: 'Unidad',
      movimiento_inventario_valorizado: fuente)
    nota = Struct.new(:id, :cabecera_factura_id, :fecha_equivalente, :detalles).new(15, 12, Date.new(2026, 5, 1), [detalle])
    config = Struct.new(:devoluciones_compra).new(politica)
    saldo = Struct.new(:cantidad_base).new(valorizado)
    wac = Struct.new(:id).new(16)
    resultado = Struct.new(:movimiento).new(wac)
    respuesta = Struct.new(:status_valid).new(true)
    writer = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new
    lock = -> { llamadas << [:inventario] }
    config_lookup = -> { llamadas << [:configuracion]; config }
    registrar = ->(**args) { llamadas << [:wac, args]; resultado }
    fisico_writer = ->(**_args) { llamadas << [:fisico]; respuesta }
    Inventario::Ledger.stub(:lock!, lock) do
      Inventario::CompraValorizada.stub(:bloquear_configuracion_para_transaccion!, config_lookup) do
        User.stub(:find, Object.new) do
          Articulo.stub(:lock, Lookup.new(articulo)) do
            SaldoInventarioValorizado.stub(:lock, Lookup.new(saldo)) do
              Inventario::LedgerValorizado.stub(:registrar!, registrar) do
                Inventario::MovimientoFisico.stub(:aplicar, fisico_writer) do
                  yield writer, nota, detalle, llamadas
                end
              end
            end
          end
        end
      end
    end
  end
end
