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
