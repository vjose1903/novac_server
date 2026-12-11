require 'test_helper'

class InventarioLedgerTest < ActiveSupport::TestCase
  test 'fingerprint es estable ante orden de llaves y diferencia valores decimales' do
    first = Inventario::Ledger.fingerprint({ articulo_id: 3, costo: BigDecimal('10.2500000000') })
    second = Inventario::Ledger.fingerprint({ costo: BigDecimal('10.2500000000'), articulo_id: 3 })
    same_value = Inventario::Ledger.fingerprint({ articulo_id: 3, costo: BigDecimal('10.25') })
    different = Inventario::Ledger.fingerprint({ articulo_id: 3, costo: BigDecimal('10.2500000001') })

    assert_equal first, second
    assert_equal first, same_value
    refute_equal first, different
  end

  test 'canonicaliza fechas sin precisión de hora y conserva precisión para timestamps' do
    fecha = Date.new(2026, 12, 10)
    fecha_hora = DateTime.new(2026, 12, 10, 12, 30, 0, '-04:00')
    hora = Time.utc(2026, 12, 10, 16, 30, 0, 123456)

    assert_equal '2026-12-10', Inventario::Ledger.send(:canonicalizar, fecha)
    assert_equal fecha_hora.iso8601(6), Inventario::Ledger.send(:canonicalizar, fecha_hora)
    assert_equal hora.iso8601(6), Inventario::Ledger.send(:canonicalizar, hora)
  end

  test 'normaliza fechas ISO datetime y valores zonificados a Date para WAC' do
    fecha = Date.new(2026, 12, 10)
    fecha_hora = Time.zone.parse('2026-12-10T00:00:00-04:00')

    assert_equal fecha, Inventario::LedgerValorizado.send(:parsear_fecha, fecha)
    assert_equal fecha, Inventario::LedgerValorizado.send(:parsear_fecha, '2026-12-10')
    assert_equal fecha, Inventario::LedgerValorizado.send(:parsear_fecha, '2026-12-10T00:00:00-04:00')
    assert_equal fecha, Inventario::LedgerValorizado.send(:parsear_fecha, fecha_hora)
    assert_instance_of Date, Inventario::LedgerValorizado.send(:parsear_fecha, fecha_hora)
  end

  test 'el parser WAC sigue rechazando fechas no ISO y objetos sin to_date' do
    assert_raises(Inventario::LedgerValorizado::Error) do
      Inventario::LedgerValorizado.send(:parsear_fecha, 'Thu, 10 Dec 2026 00:00:00 AST -04:00')
    end
    assert_raises(Inventario::LedgerValorizado::Error) do
      Inventario::LedgerValorizado.send(:parsear_fecha, Object.new)
    end
  end

  test 'reintento devuelve movimiento solo si coincide la huella' do
    movement = Struct.new(:request_fingerprint).new('fingerprint-1')
    lookup = ->(request_key:) { request_key == 'key-1' ? movement : nil }

    connection = Object.new
    def connection.transaction_open? = true

    ActiveRecord::Base.stub(:connection, connection) do
      Inventario::Ledger.stub(:lock!, true) do
        MovimientoInventarioValorizado.stub(:find_by, lookup) do
          assert_same movement, Inventario::Ledger.buscar_reintento!(request_key: 'key-1', fingerprint: 'fingerprint-1')
          assert_nil Inventario::Ledger.buscar_reintento!(request_key: 'key-2', fingerprint: 'fingerprint-1')
          assert_raises(Inventario::Ledger::Error) do
            Inventario::Ledger.buscar_reintento!(request_key: 'key-1', fingerprint: 'different')
          end
        end
      end
    end
  end

  test 'lock requiere transaccion abierta' do
    connection = Object.new
    def connection.transaction_open? = false

    assert_raises(RuntimeError) { Inventario::Ledger.lock!(connection: connection) }
  end
end
