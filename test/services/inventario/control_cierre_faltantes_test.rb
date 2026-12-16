require 'test_helper'
require 'minitest/mock'

class InventarioControlCierreFaltantesTest < ActiveSupport::TestCase
  Fila = Struct.new(:id, :tipo, :fecha_efectiva, :cantidad_base, :reversa_de_id, :segmento, keyword_init: true)
  Faltante = Struct.new(:id, :tipo, :cantidad_wac_cubierta_base, :cantidad_faltante_base,
    :tratamiento_cierre_snapshot, :fecha_efectiva, :reversas, :asignaciones_regularizacion,
    :asignaciones_nota_credito, keyword_init: true) do
    def valid? = true
  end

  setup do
    @control = Inventario::ControlCierreFaltantes.new
    @corte = Date.new(2026, 12, 31)
    @faltante = Faltante.new(id: 1, tipo: 'faltante', cantidad_wac_cubierta_base: 2.to_d,
      cantidad_faltante_base: 10.to_d, tratamiento_cierre_snapshot: 'bloquear_cierre_con_faltantes',
      fecha_efectiva: Date.new(2026, 11, 1), reversas: [], asignaciones_regularizacion: [],
      asignaciones_nota_credito: [])
  end

  test 'el saldo al corte ignora regularizaciones y reversas posteriores' do
    regularizacion = fila(2, 'regularizacion', '2026-12-10', 4)
    reversa = fila(3, 'reversa', '2027-01-05', 4, reversa_de_id: 2)
    reversa.define_singleton_method(:reversa_completa_verificada?) { true }
    @faltante.asignaciones_regularizacion = [regularizacion, reversa]

    @control.stub(:verificar_regularizacion!, true) do
      assert_equal 6.to_d, saldo(@corte)
      assert_equal 10.to_d, saldo(Date.new(2027, 1, 5))
    end
  end

  test 'una nota del tramo no entregado y su anulación solo afectan sus fechas efectivas' do
    nc = fila(4, 'asignacion', '2026-12-15', 3, segmento: 'pendiente_no_entregado')
    reversa = fila(5, 'reversa', '2027-01-03', 3, reversa_de_id: 4, segmento: 'pendiente_no_entregado')
    otra = fila(6, 'asignacion', '2026-12-20', 2, segmento: 'cubierto_wac')
    @faltante.asignaciones_nota_credito = [nc, reversa, otra]

    @control.stub(:verificar_nc_pendiente!, true) do
      ReversionAsignacionRegularizacionFaltante.stub(:reversa_total_exacta_para_nc?, true) do
        assert_equal 7.to_d, saldo(@corte)
        assert_equal 10.to_d, saldo(Date.new(2027, 1, 3))
      end
    end
  end

  test 'rechaza reversas sin origen o sin evidencia y saldos negativos' do
    @faltante.asignaciones_regularizacion = [fila(3, 'reversa', '2026-12-10', 4, reversa_de_id: 99)]
    assert_raises(Inventario::ControlCierreFaltantes::Error) { saldo(@corte) }

    @faltante.asignaciones_regularizacion = [fila(2, 'regularizacion', '2026-12-10', 11)]
    @control.stub(:verificar_regularizacion!, true) do
      assert_raises(Inventario::ControlCierreFaltantes::Error) { saldo(@corte) }
    end

    @faltante.asignaciones_regularizacion = []
    @faltante.reversas = [fila(7, 'reversa', '2026-12-10', 1)]
    error = assert_raises(Inventario::ControlCierreFaltantes::Error) { saldo(@corte) }
    assert_includes error.message, 'sin evidencia verificable'
    assert_equal 10.to_d, saldo(Date.new(2026, 12, 1))
  end

  private

  def fila(id, tipo, fecha, cantidad, **otros)
    Fila.new(id: id, tipo: tipo, fecha_efectiva: Date.iso8601(fecha), cantidad_base: cantidad.to_d, **otros)
  end

  def saldo(corte)
    @control.send(:saldo_al_corte!, @faltante, corte)
  end
end
