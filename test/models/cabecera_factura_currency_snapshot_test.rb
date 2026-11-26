require 'test_helper'

class CabeceraFacturaCurrencySnapshotTest < ActiveSupport::TestCase
  Currency = Struct.new(:id, :estado, :is_principal, :code, :simbolo, :nombre)
  Rate = Struct.new(:id, :valor)

  class FixedRelation
    def initialize(records)
      @records = records
    end

    def limit(_count)
      self
    end

    def to_a
      @records
    end
  end

  test 'resuelve y conserva una tasa positiva exacta de la fecha efectiva' do
    divisa = Currency.new(7, true, false, 'USD', '$', 'Dólar')
    tasa = Rate.new(12, 58.375)
    params = { tipo: 'compra', divisa_id: 7, fecha_equivalente: '2026-11-26' }

    Divisa.stub(:find_by, divisa) do
      TasaCambio.stub(:where, FixedRelation.new([tasa])) do
        snapshot, error = CabeceraFactura.send(:snapshot_divisa_compra, params)

        assert_nil error
        assert_equal 7, snapshot[:divisa_id]
        assert_equal 12, snapshot[:tasa_cambio_id]
        assert_equal BigDecimal('58.375'), snapshot[:tasa_aplicada]
        assert_equal Date.new(2026, 11, 26), snapshot[:tasa_fecha_aplicada]
        assert_equal 'USD', snapshot[:divisa_codigo_snapshot]
      end
    end
  end

  test 'rechaza la ausencia de tasa y no sustituye current_tasa' do
    divisa = Currency.new(7, true, false, 'USD', '$', 'Dólar')
    params = { tipo: 'compra', divisa_id: 7, fecha_equivalente: '2026-11-26' }

    Divisa.stub(:find_by, divisa) do
      TasaCambio.stub(:where, FixedRelation.new([])) do
        snapshot, error = CabeceraFactura.send(:snapshot_divisa_compra, params)

        assert_nil snapshot
        assert_equal 'No existe una tasa de cambio para la divisa y fecha de la factura.', error
      end
    end
  end

  test 'mantiene la tasa snapshot al editar sin cambiar la divisa ni la fecha' do
    divisa = Currency.new(7, false, false, 'USD', '$', 'Dólar')
    factura = Struct.new(:divisa_id, :tasa_cambio_id, :tasa_aplicada, :tasa_fecha_aplicada, :divisa_codigo_snapshot)
      .new(7, 12, BigDecimal('58.25'), Date.new(2026, 11, 26), 'USD')
    params = { tipo: 'compra', divisa_id: 7, fecha_equivalente: '2026-11-26' }

    Divisa.stub(:find_by, divisa) do
      TasaCambio.stub(:where, ->(*) { flunk 'No debe volver a consultar una tasa histórica al editar el mismo snapshot.' }) do
        snapshot, error = CabeceraFactura.send(:snapshot_divisa_compra, params, factura)

        assert_nil error
        assert_equal BigDecimal('58.25'), snapshot[:tasa_aplicada]
        assert_equal Date.new(2026, 11, 26), snapshot[:tasa_fecha_aplicada]
      end
    end
  end

  test 'limpia el snapshot si una factura de compra cambia a otro tipo' do
    factura = Struct.new(:tipo, :divisa_id).new('compra', 7)
    params = { tipo: 'venta' }

    snapshot, error = CabeceraFactura.send(:snapshot_divisa_compra, params, factura)

    assert_nil error
    assert_equal({ divisa_id: nil, tasa_cambio_id: nil, tasa_aplicada: nil, tasa_fecha_aplicada: nil, divisa_codigo_snapshot: nil }, snapshot)
  end

  test 'rechaza cambiar a una divisa inactiva aunque conserve la fecha anterior' do
    divisa = Currency.new(8, false, false, 'EUR', '€', 'Euro')
    factura = Struct.new(:divisa_id, :tasa_cambio_id, :tasa_aplicada, :tasa_fecha_aplicada, :divisa_codigo_snapshot)
      .new(7, 12, BigDecimal('58.25'), Date.new(2026, 11, 26), 'USD')
    params = { tipo: 'compra', divisa_id: 8, fecha_equivalente: '2026-11-26' }

    Divisa.stub(:find_by, divisa) do
      snapshot, error = CabeceraFactura.send(:snapshot_divisa_compra, params, factura)

      assert_nil snapshot
      assert_equal 'La divisa seleccionada no existe o está inactiva.', error
    end
  end
end
