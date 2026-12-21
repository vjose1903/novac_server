require 'test_helper'
require_relative '../support/cobros_helper'

# Secuencias de documentos propios: se identifican por tipo_factura_id (nunca por el id de la fila), se incrementan con
# FOR UPDATE dentro de la transaccion del documento y una secuencia inexistente es un error controlado sin escrituras.
# Sin fixtures; transacciones y conexiones reales para la concurrencia.
class SecuenciasTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [1000.0])
    [15, 16, 99].each { |id| TipoFactura.find_by(id: id) || registrar(TipoFactura.new(id: id)) }
    @sec_conduce = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 100_000, tipo_factura_id: 15, secuencia: 0))
    @sec_produccion = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 100_000, tipo_factura_id: 16, secuencia: 0))
  end

  teardown do
    CabeceraConduce.where(cliente_id: @cliente.id).delete_all
    Produccion.where(user_id: @user.id).delete_all
    SecuenciaFactura.where(id: @extra_ids).delete_all if @extra_ids
    limpiar_cobros
    SecuenciaFactura.where(tipo_factura_id: [15, 16]).delete_all
    TipoFactura.where(id: [15, 16, 99]).delete_all
  end

  def valor(tipo)
    SecuenciaFactura.por_tipo(tipo).first.secuencia
  end

  # Simula una instalacion LEGADA sin el indice unico (con filas repetidas del tipo) para probar el comportamiento por_tipo (menor id).
  # Al terminar elimina las filas creadas dentro del bloque y restaura el indice unico (estado normal del esquema).
  def con_indice_unico_ausente
    conexion = ActiveRecord::Base.connection
    ids_antes = SecuenciaFactura.pluck(:id)
    conexion.remove_index :secuencia_facturas, name: 'index_secuencia_facturas_on_tipo_factura_id'
    conexion.add_index :secuencia_facturas, :tipo_factura_id, name: 'index_secuencia_facturas_on_tipo_factura_id'
    yield
  ensure
    SecuenciaFactura.where.not(id: ids_antes).delete_all
    conexion.remove_index :secuencia_facturas, name: 'index_secuencia_facturas_on_tipo_factura_id'
    conexion.add_index :secuencia_facturas, :tipo_factura_id, unique: true, name: 'index_secuencia_facturas_on_tipo_factura_id'
  end

  def crear_conduce
    CabeceraConduce.create_update_conduce({ 'cliente_id' => @cliente.id }, true)
  end

  def crear_produccion
    Produccion.create_update_produccion({}, true)
  end

  def en_hilos(cantidad)
    barrera = Queue.new
    hilos = Array.new(cantidad) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Thread.current[:current_user] = { id: @user.id }
          barrera.pop
          yield
        end
      end
    end
    cantidad.times { barrera << :go }
    hilos.map(&:value)
  end

  # Amplia la ventana entre leer el numero y guardar: sin lock previo, los hilos leerian el mismo numero.
  def con_lectura_lenta
    original = SecuenciaFactura.method(:find_secuencia)
    SecuenciaFactura.singleton_class.send(:define_method, :find_secuencia) do |tipo|
      numero = original.call(tipo)
      sleep 0.15
      numero
    end
    yield
  ensure
    SecuenciaFactura.singleton_class.send(:define_method, :find_secuencia, original)
  end

  # --- Resolucion por tipo_factura_id ---------------------------------------------------------------------------------

  test 'las filas de prueba tienen id distinto de tipo_factura_id (el caso que el cambio por id rompia)' do
    [[@secuencia, 17], [@sec_conduce, 15], [@sec_produccion, 16]].each { |fila, tipo| refute_equal tipo, fila.id }
  end

  test 'updateSecuencias incrementa la fila del tipo y no la fila cuyo id coincide con el tipo' do
    # Fila "senuelo": su id es 17 pero es de otro tipo (99). Con una busqueda por id se incrementaria esta.
    refute SecuenciaFactura.exists?(id: 17), 'la BD aislada no debe tener una fila con id 17'
    SecuenciaFactura.new(id: 17, tipo_factura_id: 99, secuencia: 500).save!(validate: false)
    (@extra_ids ||= []) << 17
    antes = valor(17)
    assert updateSecuencias(17).status_valid
    assert_equal antes + 1, valor(17)
    assert_equal 500, SecuenciaFactura.find(17).secuencia
    assert_equal '00001', SecuenciaFactura.find_secuencia(15)
  end

  test 'find_secuencia y updateSecuencias usan la misma fila (menor id) aunque haya filas repetidas del tipo' do
    con_indice_unico_ausente do
      repetida = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 200_000, tipo_factura_id: 15, secuencia: 77))
      assert_equal '00001', SecuenciaFactura.find_secuencia(15)
      assert updateSecuencias(15).status_valid
      assert_equal 1, @sec_conduce.reload.secuencia
      assert_equal 77, repetida.reload.secuencia
    end
  end

  test 'secuencia inexistente: updateSecuencias responde 409 controlado sin excepcion' do
    res = updateSecuencias(98765)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_match(/No existe la secuencia/, res.get_msgs.join(' '))
  end

  test 'secuencia nula en la fila cuenta como 0' do
    @sec_conduce.update_columns(secuencia: nil)
    assert_equal '00001', SecuenciaFactura.find_secuencia(15)
    assert updateSecuencias(15).status_valid
    assert_equal 1, @sec_conduce.reload.secuencia
  end

  test 'sin secuencia: conduce, produccion y recibo responden 409 sin escribir nada' do
    SecuenciaFactura.where(tipo_factura_id: [15, 16, 17]).delete_all
    assert_equal 409, crear_conduce.get_status
    assert_equal 409, crear_produccion.get_status
    antes = [@facturas[0].reload.balance, @cliente.reload.balance]
    res = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 100, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true }]), true)
    assert_equal 409, res.get_status
    assert_match(/secuencia de recibos/, res.get_msgs.join(' '))
    assert_equal 0, CabeceraConduce.where(cliente_id: @cliente.id).count
    assert_equal 0, Produccion.where(user_id: @user.id).count
    assert_equal 0, RecibosIngreso.where(cliente_id: @cliente.id).count
    assert_equal antes, [@facturas[0].reload.balance, @cliente.reload.balance]
  end

  # --- Numeracion secuencial y rollback ---------------------------------------------------------------------------------

  test 'conduce, produccion y recibo consumen numeros consecutivos, cada uno en su secuencia' do
    3.times { assert crear_conduce.status_valid }
    2.times { assert crear_produccion.status_valid }
    assert_equal [1, 2, 3], CabeceraConduce.where(cliente_id: @cliente.id).order(:id).pluck(:numero_conduce)
    assert_equal [1, 2], Produccion.where(user_id: @user.id).order(:id).pluck(:numero)
    assert_equal [3, 2, 0], [valor(15), valor(16), valor(17)]
    2.times do
      res = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 10, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true }]), true)
      assert res.status_valid, res.get_msgs.inspect
    end
    assert_equal [1, 2], RecibosIngreso.where(cliente_id: @cliente.id).order(:id).pluck(:numero_recibo)
    assert_equal 2, valor(17)
  end

  test 'si el documento falla (rollback) el numero no se consume' do
    antes = valor(17)
    res = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 999_999, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true }]), true)
    refute res.status_valid
    assert_equal antes, valor(17)
    assert_equal 0, RecibosIngreso.where(cliente_id: @cliente.id).count
    # El siguiente cobro valido recibe el numero 1: no hay hueco.
    ok = RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: @facturas[0].id, deposito: 10, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true }]), true)
    assert ok.status_valid
    assert_equal [1], RecibosIngreso.where(cliente_id: @cliente.id).pluck(:numero_recibo)
  end

  # --- Concurrencia -------------------------------------------------------------------------------------------------------

  test 'conduces concurrentes: numeros unicos y consecutivos (sin repetir ni saltar)' do
    resultados = con_lectura_lenta { en_hilos(6) { crear_conduce } }
    assert_equal [true] * 6, resultados.map(&:status_valid)
    assert_equal (1..6).to_a, CabeceraConduce.where(cliente_id: @cliente.id).pluck(:numero_conduce).sort
    assert_equal 6, valor(15)
  end

  test 'producciones concurrentes: numeros unicos y consecutivos' do
    resultados = con_lectura_lenta { en_hilos(6) { crear_produccion } }
    assert_equal [true] * 6, resultados.map(&:status_valid)
    assert_equal (1..6).to_a, Produccion.where(user_id: @user.id).pluck(:numero).sort
    assert_equal 6, valor(16)
  end

  test 'recibos concurrentes (facturas distintas): numeros unicos y consecutivos' do
    facturas = [@facturas[0]] + Array.new(3) { |i| registrar(CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: @cliente.id, balance: 1000.0, total_factura: 1000.0, estado: true, pagada: false, tipo: 'venta')) }
    @facturas.concat(facturas[1..])
    indice = Queue.new
    facturas.each { |f| indice << f }
    resultados = con_lectura_lenta do
      en_hilos(4) do
        f = indice.pop
        RecibosIngreso.create_update_recibo(payload_recibo([{ cabecera_factura_id: f.id, deposito: 10, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true }]), true)
      end
    end
    assert_equal [true] * 4, resultados.map(&:status_valid), resultados.map { |r| r.get_msgs.to_a }.inspect
    assert_equal [1, 2, 3, 4], RecibosIngreso.where(cliente_id: @cliente.id).pluck(:numero_recibo).sort
    assert_equal 4, valor(17)
  end
  # Un solo cliente serializa los cobros con el lock del cliente y ocultaria la falta del lock de la secuencia: con clientes
  # distintos solo el lock de SecuenciaFactura (bloquear_para_cobro) evita numeros repetidos.
  test 'recibos concurrentes de CLIENTES DISTINTOS: numeros unicos y consecutivos (lock de secuencia)' do
    clientes = Array.new(4) { |i| registrar(Cliente.new(nombre: "Cliente#{i}", apellido: 'Concurrente', telefono: "80900001#{i}0", sexo: 'M', direccion: 'x', balance: 1000.0, limite_credito: 30, maximo_credito: 100_000, vendedor_id: @user.id, estado: true)) }
    facturas = clientes.map { |c| registrar(CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: c.id, balance: 1000.0, total_factura: 1000.0, estado: true, pagada: false, tipo: 'venta')) }
    pares = Queue.new
    clientes.zip(facturas).each { |par| pares << par }
    resultados = con_lectura_lenta do
      en_hilos(4) do
        cliente, factura = pares.pop
        detalle = { cabecera_factura_id: factura.id, deposito: 10, mora: 0, pago_total: false, descripcion: 'x', pago_a_tiempo: true }
        RecibosIngreso.create_update_recibo(payload_recibo([detalle]).merge(cliente_id: cliente.id), true)
      end
    end
    assert_equal [true] * 4, resultados.map(&:status_valid), resultados.map { |r| r.get_msgs.to_a }.inspect
    ids = clientes.map(&:id)
    assert_equal [1, 2, 3, 4], RecibosIngreso.where(cliente_id: ids).pluck(:numero_recibo).sort
    assert_equal 4, valor(17)
    assert_equal [990.0] * 4, facturas.map { |f| f.reload.balance }
  ensure
    if clientes
      DetalleRecibo.where(cabecera_factura_id: facturas.map(&:id)).delete_all if facturas
      MetodoDePago.where(metodo_de_pago_able_type: 'RecibosIngreso', metodo_de_pago_able_id: RecibosIngreso.where(cliente_id: clientes.map(&:id)).select(:id)).delete_all
      RecibosIngreso.where(cliente_id: clientes.map(&:id)).delete_all
      CabeceraFactura.where(id: facturas.map(&:id)).delete_all if facturas
      Cliente.where(id: clientes.map(&:id)).delete_all
    end
  end

  # --- por_tipo, has_one y Nota.find_secuencias -------------------------------------------------------------------------

  test 'por_tipo devuelve las filas del tipo ordenadas por id (la primera es la de menor id)' do
    con_indice_unico_ausente do
      mayor = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 200_000, tipo_factura_id: 15, secuencia: 9))
      menor = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 10_000, tipo_factura_id: 15, secuencia: 3))
      assert_equal [menor.id, @sec_conduce.id, mayor.id], SecuenciaFactura.por_tipo(15).pluck(:id)
      assert_equal menor.id, SecuenciaFactura.por_tipo(15).first.id
      assert_equal menor.id, SecuenciaFactura.bloquear(15).id
      assert_equal menor.id, TipoFactura.find(15).secuencia_factura.id
      assert_equal '00004', SecuenciaFactura.find_secuencia(15)
    end
  end

  def preparar_nota(tipo)
    contexto = Nota.dgii_creation_context
    contexto[:tipo_de_factura] = TipoFactura.find(tipo)
    original_paquete = SecuenciaComprobante.method(:get_paquete_rnc_by_estado)
    original_formato = Nota.method(:format_comprobante)
    SecuenciaComprobante.singleton_class.send(:define_method, :get_paquete_rnc_by_estado) { |*| Response.new.tap { |r| r.set_data({ secuencia: 1 }) } }
    Nota.singleton_class.send(:define_method, :format_comprobante) { |*| 'B0400000001' }
    yield
  ensure
    SecuenciaComprobante.singleton_class.send(:define_method, :get_paquete_rnc_by_estado, original_paquete) if original_paquete
    Nota.singleton_class.send(:define_method, :format_comprobante, original_formato) if original_formato
    contexto&.clear
  end

  test 'Nota.find_secuencias: sin secuencia => 409 controlado; secuencia nula cuenta como 0' do
    preparar_nota(99) do
      res = Nota.find_secuencias({ tipo_factura_id: 99 })
      refute res.status_valid
      assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
      assert_match(/No existe la secuencia/, res.get_msgs.join(' '))

      fila = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 100_000, tipo_factura_id: 99, secuencia: nil))
      Nota.dgii_creation_context[:tipo_de_factura] = TipoFactura.find(99) # sin asociacion en cache
      res = Nota.find_secuencias({ tipo_factura_id: 99 })
      assert res.status_valid, res.get_msgs.inspect
      assert_equal 1, res.get_data[:numero_documento]
      fila.update_columns(secuencia: 41)
      Nota.dgii_creation_context[:tipo_de_factura] = TipoFactura.find(99)
      assert_equal 42, Nota.find_secuencias({ tipo_factura_id: 99 }).get_data[:numero_documento]
    end
  end

  test 'CabeceraFactura.find_secuencias: sin secuencia => 409; nula cuenta como 0 (igual que la nota)' do
    contexto = CabeceraFactura.dgii_creation_context
    contexto[:tipo_de_factura] = TipoFactura.find(99)
    params = { tipo: 'cotizacion', tipo_factura_id: 99 }
    res = CabeceraFactura.find_secuencias(params)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 100_000, tipo_factura_id: 99, secuencia: nil))
    assert_equal 1, CabeceraFactura.find_secuencias(params).get_data[:numero_factura]
  ensure
    contexto&.clear
  end
end
