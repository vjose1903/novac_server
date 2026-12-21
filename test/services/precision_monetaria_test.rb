require 'test_helper'
require 'bigdecimal'
require_relative '../support/cobros_helper'

# Precision monetaria: sin Float en el calculo (BigDecimal, half-up a 2 decimales solo al final). Incluye pruebas de
# caracterizacion de las notas (credito resta, debito suma, estado) que deben seguir igual salvo la precision.
class PrecisionMonetariaTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [100.0])
    @tipo_credito = registrar(TipoFactura.new(id: next_id(TipoFactura) + 100_000, key: 'nota_de_credito', serie: 'normal'))
    @tipo_debito  = registrar(TipoFactura.new(id: next_id(TipoFactura) + 100_000, key: 'nota_de_debito', serie: 'normal'))
    @memo = { credito: TiposNotasId.instance_variable_get(:@credito), debito: TiposNotasId.instance_variable_get(:@debito) }
    TiposNotasId.instance_variable_set(:@credito, @tipo_credito.id)
    TiposNotasId.instance_variable_set(:@debito, @tipo_debito.id)
    @factura = @facturas[0]
    @factura.update_columns(condicion: 'Credito')
  end

  teardown do
    TiposNotasId.instance_variable_set(:@credito, @memo[:credito])
    TiposNotasId.instance_variable_set(:@debito, @memo[:debito])
    ids = Nota.where(cliente_id: @cliente.id).pluck(:id)
    FacturaAplicada.where(nota_id: ids).delete_all
    Nota.where(id: ids).delete_all
    limpiar_cobros
  end

  def aplicar(monto, tipo)
    nota = Nota.new(user_id: @user.id, cliente_id: @cliente.id, tipo_factura_id: tipo == :credito ? @tipo_credito.id : @tipo_debito.id, total: monto, estado: true)
    nota.save!(validate: false)
    aplicada = FacturaAplicada.new(nota_id: nota.id, cabecera_factura_id: @factura.id, total: monto, tipo_factura_id: nota.tipo_factura_id)
    aplicada.save!(validate: false)
    res = CabeceraFactura.agregar_nota_a_cabecera_factura(aplicada, nota)
    assert res.status_valid, res.get_msgs.inspect
    [aplicada, nota]
  end

  # --- Caracterizacion (no cambia con la correccion) ---------------------------------------------------------------------------

  test 'credito resta, debito suma, y marca tiene_nota' do
    aplicar(30, :credito)
    assert_equal [70.0, true, true], [@factura.reload.balance, @factura.tiene_nota, @factura.estado]
    aplicar(10, :debito)
    assert_equal 80.0, @factura.reload.balance
  end

  test 'credito por el total de la factura anula la factura (estado false); un credito menor no' do
    aplicar(99.99, :credito)
    assert @factura.reload.estado
    @factura.update_columns(balance: 100.0, estado: true)
    aplicar(100, :credito)
    refute @factura.reload.estado
    assert_equal 0.0, @factura.balance
  end

  test 'el monto se toma en valor absoluto' do
    aplicar(-25, :credito)
    assert_equal 75.0, @factura.reload.balance
  end

  test 'factura de contado: el balance no cambia con la nota (solo tiene_nota)' do
    @factura.update_columns(condicion: 'Contado')
    aplicar(30, :credito)
    assert_equal [100.0, true], [@factura.reload.balance, @factura.tiene_nota]
  end

  test 'retirar la nota restituye el balance y la factura vuelve a estado true' do
    aplicada, = aplicar(100, :credito)
    refute @factura.reload.estado
    assert @factura.retirar_nota_a_cabecera_factura(aplicada.reload).status_valid
    assert_equal [100.0, true], [@factura.reload.balance, @factura.estado]
  end

  # --- Precision: casos que con Float dan ruido binario --------------------------------------------------------------------------

  test 'decimales exactos al aplicar notas (0.1 + 0.2, 33.33, 1e-2)' do
    [[0.1, 0.2, :debito, 0.3, 0.1], [0.0, 33.33, :debito, 33.33, 0.0], [0.03, 0.01, :credito, 0.02, 0.03], [0.3, 0.1, :credito, 0.2, 0.3], [100.0, 33.33, :credito, 66.67, 100.0], [0.07, 0.01, :debito, 0.08, 0.07], [1.1, 2.2, :debito, 3.3, 1.1]].each do |inicial, monto, tipo, esperado, _|
      @factura.update_columns(balance: inicial, estado: true)
      aplicar(monto, tipo)
      assert_equal esperado, @factura.reload.balance, "#{inicial} #{tipo} #{monto}"
    end
  end

  test 'el resultado se redondea half-up a 2 decimales y no queda ruido (x.xx999999)' do
    @factura.update_columns(balance: 10.0)
    aplicar(BigDecimal('0.015'), :credito)
    assert_equal 9.99, @factura.reload.balance # 10 - 0.015 = 9.985 => half-up 9.99
    @factura.update_columns(balance: 9.0)
    aplicar(0.1, :debito)
    aplicar(0.2, :debito)
    assert_equal 9.3, @factura.reload.balance
  end

  test 'serie larga de notas no acumula error binario' do
    @factura.update_columns(balance: 0.0)
    10.times { aplicar(0.1, :debito) }
    assert_equal 1.0, @factura.reload.balance
    10.times { aplicar(0.1, :credito) }
    assert_equal 0.0, @factura.reload.balance
  end

  # --- Cliente.monto_mayor_al_balance? ----------------------------------------------------------------------------------------------

  test 'monto_mayor_al_balance? compara con decimales exactos y respeta ignoreMontoMayor y la operacion' do
    assert Cliente.monto_mayor_al_balance?('-', '100.01', 100.0, false)
    refute Cliente.monto_mayor_al_balance?('-', '100.00', 100.0, false)
    refute Cliente.monto_mayor_al_balance?('-', 100.0, 100.0, false)
    refute Cliente.monto_mayor_al_balance?('-', '100.01', 100.0, true)
    refute Cliente.monto_mayor_al_balance?('+', '100.01', 100.0, false)
    refute Cliente.monto_mayor_al_balance?('-', nil, 100.0, false)
    # 0.1 + 0.2 en Float es 0.30000000000000004: el monto 0.3 no puede considerarse mayor que un balance de 0.1 + 0.2.
    refute Cliente.monto_mayor_al_balance?('-', 0.3, 0.1 + 0.2, false)
    refute Cliente.monto_mayor_al_balance?('-', BigDecimal('0.3'), BigDecimal('0.1') + BigDecimal('0.2'), false)
  end

  test 'calculate_balance_cliente descuenta con decimales exactos y rechaza un monto mayor' do
    @cliente.update_columns(balance: 0.3)
    assert Cliente.calculate_balance_cliente(@cliente.id, '0.1', '-').status_valid
    assert_equal 0.2, @cliente.reload.balance
    refute Cliente.calculate_balance_cliente(@cliente.id, '0.21', '-').status_valid
    assert_equal 0.2, @cliente.reload.balance
  end
end
