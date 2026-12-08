require 'test_helper'
require_relative '../support/cobros_helper'

# Anulacion de recibos con movimientos posteriores (notas de credito/debito, otros recibos) y residuos menores a RD$1.
# Las notas modifican el balance de la factura de forma incremental (agregar_nota_a_cabecera_factura); la anulacion debe
# devolver solo lo cobrado sobre el estado ACTUAL. Sin fixtures; transacciones reales.
class AnulacionNotasTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 100_000.0, balances_facturas: [100_000.0, 50_000.0])
    @tipo_credito = registrar(TipoFactura.new(id: next_id(TipoFactura) + 100_000, key: 'nota_de_credito', serie: 'normal'))
    @tipo_debito  = registrar(TipoFactura.new(id: next_id(TipoFactura) + 100_000, key: 'nota_de_debito', serie: 'normal'))
    @memo = { credito: TiposNotasId.instance_variable_get(:@credito), debito: TiposNotasId.instance_variable_get(:@debito) }
    TiposNotasId.instance_variable_set(:@credito, @tipo_credito.id)
    TiposNotasId.instance_variable_set(:@debito, @tipo_debito.id)
  end

  teardown do
    TiposNotasId.instance_variable_set(:@credito, @memo[:credito])
    TiposNotasId.instance_variable_set(:@debito, @memo[:debito])
    ids = Nota.where(cliente_id: @cliente.id).pluck(:id)
    FacturaAplicada.where(nota_id: ids).delete_all
    Nota.where(id: ids).delete_all
    limpiar_cobros
  end

  def detalle(factura, deposito, mora = 0)
    { cabecera_factura_id: factura.id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }
  end

  def cobrar(*detalles)
    res = RecibosIngreso.create_update_recibo(payload_recibo(detalles), true)
    assert res.status_valid, res.get_msgs.inspect
    RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
  end

  def anular(recibo)
    RecibosIngreso.revertirRecibo({ 'tipo' => 'by_id', 'id' => recibo.id.to_s })
  end

  # Misma mecanica que el flujo de notas: balance de la factura incremental (+ debito, - credito) y balance del cliente.
  def aplicar_nota(factura, monto, tipo)
    credito = tipo == :credito
    nota = Nota.new(user_id: @user.id, cliente_id: @cliente.id, tipo_factura_id: credito ? @tipo_credito.id : @tipo_debito.id, total: monto, estado: true)
    nota.save!(validate: false)
    aplicada = FacturaAplicada.new(nota_id: nota.id, cabecera_factura_id: factura.id, total: monto, tipo_factura_id: nota.tipo_factura_id)
    aplicada.save!(validate: false)
    res = CabeceraFactura.agregar_nota_a_cabecera_factura(aplicada, nota)
    assert res.status_valid, res.get_msgs.inspect
    assert Cliente.calculate_balance_cliente(@cliente.id, monto, credito ? '-' : '+', true).status_valid
    nota
  end

  def balances
    [@facturas[0].reload.balance, @cliente.reload.balance]
  end

  test 'A: recibo 10,000, nota de credito 5,000, anular el recibo => 95,000 (la NC se conserva)' do
    recibo = cobrar(detalle(@facturas[0], 10_000))
    assert_equal [90_000.0, 90_000.0], balances
    aplicar_nota(@facturas[0], 5_000, :credito)
    assert_equal [85_000.0, 85_000.0], balances
    res = anular(recibo)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal [95_000.0, 95_000.0], balances
  end

  test 'B: recibo 10,000, nota de debito 5,000, anular el recibo => 105,000' do
    recibo = cobrar(detalle(@facturas[0], 10_000))
    aplicar_nota(@facturas[0], 5_000, :debito)
    assert_equal [95_000.0, 95_000.0], balances
    assert anular(recibo).status_valid
    assert_equal [105_000.0, 105_000.0], balances
  end

  test 'A2: varias notas de ambos tipos despues del recibo' do
    recibo = cobrar(detalle(@facturas[0], 10_000, 300))
    aplicar_nota(@facturas[0], 2_000, :credito)
    aplicar_nota(@facturas[0], 750.25, :debito)
    assert_equal [88_750.25, 88_750.25], balances
    assert anular(recibo).status_valid
    assert_equal [98_750.25, 98_750.25], balances
  end

  test 'C: otro recibo posterior sobre la misma factura => la anulacion del primero se rechaza sin pisar el segundo' do
    r1 = cobrar(detalle(@facturas[0], 10_000))
    r2 = cobrar(detalle(@facturas[0], 20_000))
    assert_equal [70_000.0, 70_000.0], balances
    res = anular(r1)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_equal [70_000.0, 70_000.0], balances
    # El segundo si se puede anular y luego el primero: nunca queda balance > original ni negativo.
    assert anular(r2).status_valid
    assert_equal [90_000.0, 90_000.0], balances
    assert anular(r1).status_valid
    assert_equal [100_000.0, 100_000.0], balances
  end

  test 'el balance resultante nunca excede total - NC + ND: dato inconsistente => 409 y sin cambios' do
    recibo = cobrar(detalle(@facturas[0], 10_000))
    @facturas[0].update_columns(balance: 95_000.0) # inconsistente: 95,000 + 10,000 > 100,000
    antes = [balances, RecibosIngreso.count]
    res = anular(recibo)
    refute res.status_valid
    assert_match(/excede el máximo permitido/, res.get_msgs.join(' '))
    assert_equal antes, [balances, RecibosIngreso.count]
  end

  test 'factura anulada por nota de credito total: no se anula el recibo' do
    recibo = cobrar(detalle(@facturas[0], 10_000))
    @facturas[0].update_columns(estado: false)
    antes = balances
    res = anular(recibo)
    refute res.status_valid
    assert_match(/fue anulada/, res.get_msgs.join(' '))
    assert_equal antes, balances
    assert RecibosIngreso.exists?(recibo.id)
  end

  # Regla de saldos menores a RD$1 (payFactura deja balance 0 si el resultado es < 1; origen sin evidencia, se conserva):
  # al anular se devuelve el capital MAS el residuo perdonado, de modo que la factura vuelve exactamente a su balance previo.
  { '0.00' => 0.0, '0.01' => 0.01, '0.40' => 0.4, '0.99' => 0.99, '1.00' => 1.0, '1.01' => 1.01 }.each do |etiqueta, residuo|
    test "residuo #{etiqueta}: cobro que deja #{etiqueta} y anulacion restauran balance de factura y cliente exactamente" do
      inicial = (BigDecimal('1000') + BigDecimal(residuo.to_s)).to_f
      @facturas[0].update_columns(balance: inicial, total_factura: inicial)
      @cliente.update_columns(balance: inicial)
      recibo = cobrar(detalle(@facturas[0], 1000))
      esperado_factura = residuo >= 1 ? residuo : 0.0
      assert_equal esperado_factura, @facturas[0].reload.balance
      assert_equal residuo, @cliente.reload.balance
      assert anular(recibo).status_valid
      assert_equal [inicial, inicial], balances
      refute @facturas[0].pagada
    end
  end

  test 'residuo 0.40 con nota de debito posterior: se conserva la nota y se devuelve el residuo' do
    @facturas[0].update_columns(balance: 1000.4, total_factura: 1000.4)
    @cliente.update_columns(balance: 1000.4)
    recibo = cobrar(detalle(@facturas[0], 1000))
    assert_equal 0.0, @facturas[0].reload.balance
    aplicar_nota(@facturas[0], 50, :debito)
    assert anular(recibo).status_valid
    assert_equal [1050.4, 1050.4], balances
  end

  test 'multi-factura con nota en una: cada factura recupera lo suyo y el cliente solo el capital' do
    recibo = cobrar(detalle(@facturas[0], 1000, 10), detalle(@facturas[1], 500))
    aplicar_nota(@facturas[1], 100, :credito)
    assert anular(recibo).status_valid
    assert_equal [100_000.0, 49_900.0], @facturas.map { |f| f.reload.balance }
    assert_equal 99_900.0, @cliente.reload.balance
  end

  test 'fallo en la segunda factura revierte toda la anulacion (nota en una, rechazo en otra)' do
    recibo = cobrar(detalle(@facturas[0], 1000), detalle(@facturas[1], 500))
    @facturas[1].update_columns(balance: 49_999.0) # inconsistente: excede el maximo al devolver 500
    antes = [balances, @facturas[1].reload.balance, RecibosIngreso.count, DetalleRecibo.count]
    refute anular(recibo).status_valid
    assert_equal antes, [balances, @facturas[1].reload.balance, RecibosIngreso.count, DetalleRecibo.count]
  end
end
