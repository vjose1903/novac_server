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

  # ---- Matriz de consolidacion (Fase 17): la reversion incremental no cambia; solo se completan casos y mensajes ----

  test 'capital con mora y nota de credito posterior: se devuelve solo el capital (la mora no vuelve al balance)' do
    recibo = cobrar(detalle(@facturas[0], 10_000, 500))
    nota = aplicar_nota(@facturas[0], 1_000, :credito)
    assert_equal [89_000.0, 89_000.0], balances
    notas_antes = [Nota.where(cliente_id: @cliente.id).pluck(:id), FacturaAplicada.where(nota_id: nota.id).pluck(:id)]
    assert anular(recibo).status_valid
    assert_equal [99_000.0, 99_000.0], balances
    assert_equal notas_antes, [Nota.where(cliente_id: @cliente.id).pluck(:id), FacturaAplicada.where(nota_id: nota.id).pluck(:id)], 'las notas se conservan'
  end

  test 'solo mora con nota de debito posterior: el capital no cambia y la nota se conserva' do
    recibo = cobrar(detalle(@facturas[0], 0, 250))
    nota = aplicar_nota(@facturas[0], 300, :debito)
    assert_equal [100_300.0, 100_300.0], balances
    assert anular(recibo).status_valid
    assert_equal [100_300.0, 100_300.0], balances
    assert Nota.exists?(nota.id) && FacturaAplicada.where(nota_id: nota.id).count == 1, 'la nota y su factura aplicada se conservan'
  end

  test 'mora personalizada con condonacion (0 y parcial): anular devuelve solo el capital' do
    [0, 40].each do |mora|
      payload = payload_recibo([detalle(@facturas[0], 1_000, mora)])
      # Condonacion: la mora personalizada aplicable (0 o 40) es menor a la automatica; con capital se cobra toda la aplicable.
      res = RecibosIngreso.create_update_recibo(payload, true)
      assert res.status_valid, res.get_msgs.inspect
      assert_equal [99_000.0, 99_000.0], balances
      assert anular(RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last).status_valid
      assert_equal [100_000.0, 100_000.0], balances
    end
  end

  test 'recibo posterior sobre UNA de las facturas: se rechaza todo con un mensaje claro y sin cambios' do
    r1 = cobrar(detalle(@facturas[0], 1_000), detalle(@facturas[1], 500))
    cobrar(detalle(@facturas[1], 200))
    antes = [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance, RecibosIngreso.count, DetalleRecibo.count]
    res = anular(r1)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_match(/Solo puede anular el último recibo realizado a una factura/, res.get_msgs.join(' '))
    assert_equal antes, [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance, RecibosIngreso.count, DetalleRecibo.count]
  end

  test 'factura anulada por nota de credito total: 409 con mensaje claro, el recibo y los balances quedan intactos' do
    recibo = cobrar(detalle(@facturas[0], 10_000))
    @facturas[0].update_columns(estado: false)
    antes = [balances, RecibosIngreso.count, DetalleRecibo.count]
    res = anular(recibo)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_match(/fue anulada \(nota de crédito total\).*No se realizó ningún cambio/, res.get_msgs.join(' '))
    assert_equal antes, [balances, RecibosIngreso.count, DetalleRecibo.count]
  end

  # Sobrepago historico sintetico: un cobro antiguo aplico un deposito mayor al balance previo de la factura (el cobro actual lo
  # rechaza). La factura quedo en 0 y el cliente se redujo por el deposito completo. min(deposito, balance_anterior) restauraria la
  # factura a su total pero no el exceso que se le descontó al cliente (y con el deposito completo la factura excederia su total):
  # no hay reversion financieramente coherente sin decidir a mano que pasa con el exceso, por eso se conserva el 409.
  test 'sobrepago historico sintetico (deposito 10,000 sobre factura de 5,000): 409 claro, sin cambios y sin forzar el balance' do
    factura = @facturas[0]
    factura.update_columns(total_factura: 5_000.0, balance: 0.0, pagada: true)
    @cliente.update_columns(balance: 90_000.0)
    recibo = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 10_000, bruto: 10_000, mora: 0, fecha_equivalente: Time.zone.now, estado: true)
    recibo.save!(validate: false)
    DetalleRecibo.new(recibos_ingreso_id: recibo.id, cabecera_factura_id: factura.id, deposito: 10_000.0, mora: 0.0, balance_anterior_factura: 5_000.0, balance_factura: 0.0, is_ultimo: true).save!(validate: false)
    antes = [balances, RecibosIngreso.count, DetalleRecibo.count]
    res = anular(recibo)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    mensaje = res.get_msgs.join(' ')
    assert_match(/balance resultante de la factura .* \(10000\.00\) excede el máximo permitido \(5000\.00\)/, mensaje)
    assert_match(/sobrepago/, mensaje)
    assert_match(/No se realizó ningún cambio; solicite la revisión del administrador/, mensaje)
    assert_operator mensaje.length, :<=, 260
    assert_equal antes, [balances, RecibosIngreso.count, DetalleRecibo.count]
    assert RecibosIngreso.exists?(recibo.id)
  end
end
