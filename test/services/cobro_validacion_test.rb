require 'test_helper'
require_relative '../support/cobros_helper'

# Validación autoritativa del cobro (ver docs/cobros-contrato.md). Transacciones reales, sin fixtures.
class CobroValidacionTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  setup do
    crear_base_cobros(balance_cliente: 100_000.0, balances_facturas: [49_350.0, 5_000.0])
    @facturas[0].update_columns(fecha_vencimiento: Time.zone.local(2026, 12, 2, 12), numero_comprobante: 'E320000021976')
    # Abono previo del caso real: 121,400 a capital el 19/11 (antes del vencimiento).
    previo = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 121_400, fecha_equivalente: Time.zone.local(2026, 11, 19, 10), estado: true)
    previo.save!(validate: false)
    DetalleRecibo.new(recibos_ingreso_id: previo.id, cabecera_factura_id: @facturas[0].id, deposito: 121_400.0, mora: 0.0, balance_anterior_factura: 170_750.0, balance_factura: 49_350.0, is_ultimo: true).save!(validate: false)
  end
  teardown { limpiar_cobros }

  def detalle(factura, deposito, mora, extra = {})
    { cabecera_factura_id: factura.id, deposito: deposito, mora: mora, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true }.merge(extra)
  end

  def automatica(factura, deposito, mora, porcentaje: 2, aplicable: mora, esperado: nil)
    detalle(factura, deposito, mora, modo_mora: 'automatica', porcentaje_mora: porcentaje, mora_aplicable: aplicable, balance_esperado: esperado || factura.reload.balance)
  end

  def estado
    [@facturas.map { |f| f.reload.balance }, @cliente.reload.balance, RecibosIngreso.where(cliente_id: @cliente.id).count, DetalleRecibo.where(cabecera_factura_id: @facturas.map(&:id)).count]
  end

  def cobrar(payload)
    RecibosIngreso.create_update_recibo(payload, true)
  end

  def hoy_caso_real(&bloque)
    travel_to(Time.zone.local(2026, 12, 8, 10), &bloque)
  end

  def assert_rechazado(res, codigo, patron = nil)
    refute res.status_valid, 'debió rechazarse'
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_equal codigo, res.get_data[:codigo], res.get_msgs.inspect
    assert_match(patron, res.get_msgs.join(' ')) if patron
  end

  # --- Paridad FE/BE por la ruta completa -------------------------------------------------------------------------------

  test 'caso real 191.03: la mora automatica del FE coincide con la del servidor y el cobro se registra' do
    hoy_caso_real do
      res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 191.03)], fecha_calculo: '2026-12-08'))
      assert res.status_valid, res.get_msgs.inspect
      assert_equal 48_350.0, @facturas[0].reload.balance
      assert_equal 99_000.0, @cliente.reload.balance
      assert_equal 191.03, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).order(:id).last.mora
    end
  end

  test 'caso real: el calculo anterior (604.94) o cualquier mora distinta es discrepancia con datos del servidor' do
    hoy_caso_real do
      antes = estado
      res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 604.94)], fecha_calculo: '2026-12-08'))
      assert_rechazado(res, 'mora_discrepancia', /difiere/)
      info = res.get_data[:facturas].first
      assert_equal [@facturas[0].id, '191.03', '49350.00', '2026-12-08'], [info[:cabecera_factura_id], info[:mora_servidor], info[:balance_servidor], info[:fecha_calculo]]
      assert_equal antes, estado
    end
  end

  test 'T36 mora automatica manipulada a la baja es rechazada' do
    hoy_caso_real do
      antes = estado
      assert_rechazado(cobrar(payload_recibo([automatica(@facturas[0], 1000, 0)], fecha_calculo: '2026-12-08')), 'mora_discrepancia')
      assert_equal antes, estado
    end
  end

  test 'porcentaje manipulado: mora calculada con 1% enviada como 2% es discrepancia; 1% declarado es valido' do
    hoy_caso_real do
      assert_rechazado(cobrar(payload_recibo([automatica(@facturas[0], 1000, 95.52, porcentaje: 2)], fecha_calculo: '2026-12-08')), 'mora_discrepancia')
      res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 95.52, porcentaje: 1)], fecha_calculo: '2026-12-08'))
      assert res.status_valid, res.get_msgs.inspect
    end
  end

  test 'porcentaje fuera del conjunto permitido es rechazado' do
    hoy_caso_real do
      [3, 5, -1, 'abc', 2.5].each do |pct|
        res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 191.03, porcentaje: pct)], fecha_calculo: '2026-12-08'))
        refute res.status_valid, "pct #{pct.inspect} debió rechazarse"
      end
    end
  end

  # Caracteriza el contrato ACTUAL (docs/cobros-contrato.md): el porcentaje valido es el conjunto fijo {0, 1, 1.5, 2} del selector del FE
  # (CobroValidator::PORCENTAJES_PERMITIDOS), no un valor configurable. Aunque la mora enviada coincida EXACTAMENTE con la calculada con ese
  # porcentaje, el cobro se rechaza como cobro_invalido (y no como mora_discrepancia) y no escribe nada.
  test 'porcentaje fuera del conjunto permitido con la mora coincidente con ese porcentaje es cobro_invalido sin escrituras' do
    hoy_caso_real do
      pagos = MoraCalculator.pagos_desde_detalles(DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).includes(:recibos_ingreso))
      [7, 3, 0.5, 2.5, 10, -1].each do |pct|
        mora = MoraCalculator.call(balance: 49_350, fecha_vencimiento: '2026-12-02', porcentaje: pct, pagos: pagos, fecha_calculo: '2026-12-08').mora
        antes = estado
        res = cobrar(payload_recibo([automatica(@facturas[0], 1000, mora.to_f, porcentaje: pct)], fecha_calculo: '2026-12-08'))
        assert_rechazado(res, 'cobro_invalido', /el porcentaje de mora no es válido \(permitidos: 0, 1, 1\.5 y 2\)/)
        assert_equal antes, estado, "pct #{pct} no debe escribir nada"
      end
      # Contraste: cada porcentaje del conjunto permitido SI se acepta cuando la mora enviada coincide con la calculada.
      [1, 1.5, 2].each_with_index do |pct, i|
        mora = MoraCalculator.call(balance: @facturas[0].reload.balance, fecha_vencimiento: '2026-12-02', porcentaje: pct, fecha_calculo: '2026-12-08',
                                   pagos: MoraCalculator.pagos_desde_detalles(DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).includes(:recibos_ingreso))).mora
        res = cobrar(payload_recibo([automatica(@facturas[0], 100, mora.to_f, porcentaje: pct)], fecha_calculo: '2026-12-08'))
        assert res.status_valid, "pct #{pct} (#{i}): #{res.get_msgs.inspect}"
      end
    end
  end

  test 'porcentaje 0 sin mora es valido' do
    hoy_caso_real do
      res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 0, porcentaje: 0)], fecha_calculo: '2026-12-08'))
      assert res.status_valid, res.get_msgs.inspect
    end
  end

  # --- Mora personalizada y condonación --------------------------------------------------------------------------------

  test 'T37 mora personalizada legitima distinta de la automatica y sin tope' do
    hoy_caso_real do
      assert cobrar(payload_recibo([detalle(@facturas[0], 1000, 200)], fecha_calculo: '2026-12-08')).status_valid
      assert cobrar(payload_recibo([detalle(@facturas[1], 100, 9_999.99)], fecha_calculo: '2026-12-08')).status_valid
    end
  end

  test 'T48 personalizada 0 mas abono a capital condona la mora y se registra' do
    hoy_caso_real do
      res = cobrar(payload_recibo([detalle(@facturas[0], 1000, 0)], fecha_calculo: '2026-12-08'))
      assert res.status_valid, res.get_msgs.inspect
      assert_equal 0.0, DetalleRecibo.where(cabecera_factura_id: @facturas[0].id).order(:id).last.mora
    end
  end

  test 'T32 mora negativa rechazada' do
    antes = estado
    res = cobrar(payload_recibo([detalle(@facturas[0], 100, -5)]))
    refute res.status_valid
    assert_equal antes, estado
  end

  # --- Importes y cabecera ---------------------------------------------------------------------------------------------

  test 'T33 deposito negativo rechazado' do
    antes = estado
    refute cobrar(payload_recibo([detalle(@facturas[0], -100, 0)], total: 100)).status_valid
    assert_equal antes, estado
  end

  test 'T34 total, bruto o mora de cabecera inconsistentes son rechazados' do
    antes = estado
    base = [detalle(@facturas[0], 100, 10)]
    assert_rechazado(cobrar(payload_recibo(base, total: 120)), 'cobro_invalido', /bruto \+ mora/)
    p2 = payload_recibo(base); p2[:bruto] = 99
    assert_rechazado(cobrar(p2), 'cobro_invalido', /bruto/)
    p3 = payload_recibo(base); p3[:mora] = 11
    assert_rechazado(cobrar(p3), 'cobro_invalido', /mora/)
    assert_equal antes, estado
  end

  test 'T35 capital mayor que el balance rechazado' do
    antes = estado
    res = cobrar(payload_recibo([detalle(@facturas[1], 5_000.01, 0)]))
    assert_rechazado(res, 'cobro_invalido', /mayor que el balance/)
    assert_equal antes, estado
  end

  test 'montos con mas de 2 decimales son rechazados en lugar de redondearse' do
    antes = estado
    refute cobrar(payload_recibo([detalle(@facturas[0], 100.005, 0)])).status_valid
    assert_equal antes, estado
  end

  test 'overflow: importes enormes dan error controlado y no excepcion' do
    antes = estado
    ['1e21', 1e21, '999999999999999999999999', 1e300, '1000000000000'].each do |enorme|
      res = nil
      assert_nothing_raised { res = cobrar(payload_recibo([detalle(@facturas[0], enorme, 0)], total: enorme)) }
      refute res.status_valid, "#{enorme.inspect} debió rechazarse"
      assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
      assert_nothing_raised { res = cobrar(payload_recibo([detalle(@facturas[0], 100, enorme)])) }
      refute res.status_valid
    end
    assert_equal antes, estado
  end

  test 'T50 balance cambiado antes de confirmar: discrepancia controlada con el balance del servidor' do
    hoy_caso_real do
      antes = estado
      res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 191.03, esperado: 50_000)], fecha_calculo: '2026-12-08'))
      assert_rechazado(res, 'balance_cambiado', /balance/)
      assert_equal '49350.00', res.get_data[:facturas].first[:balance_servidor]
      assert_equal antes, estado
    end
  end

  test 'fecha_calculo distinta de la fecha actual del servidor es discrepancia (cruce de medianoche)' do
    hoy_caso_real do
      res = cobrar(payload_recibo([automatica(@facturas[0], 1000, 191.03)], fecha_calculo: '2026-12-07'))
      assert_rechazado(res, 'fecha_calculo_discrepancia', /fecha de cálculo/)
      assert_equal '2026-12-08', res.get_data[:fecha_servidor]
    end
  end

  # Mensaje al usuario sin nombres de campos (tecnicismos); el detalle de lo que faltaba va solo al log del servidor.
  def capturar_log
    io = StringIO.new
    anterior = Rails.logger
    Rails.logger = Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = anterior
  end

  test 'contrato incompleto o desactualizado es rechazado con codigo estable, sin tecnicismos en el mensaje y con el detalle en el log' do
    antes = estado
    log = capturar_log do
      assert_rechazado(cobrar(payload_recibo([detalle(@facturas[0], 100, 0)], completar: false)), 'contrato_desactualizado', /desactualizado.*Actualice la aplicación/)
      sin_fecha = payload_recibo([detalle(@facturas[0], 100, 0)]); sin_fecha.delete(:fecha_calculo)
      assert_rechazado(cobrar(sin_fecha), 'contrato_desactualizado')
      [:modo_mora, :mora_aplicable, :balance_esperado].each do |campo|
        p = payload_recibo([detalle(@facturas[0], 100, 0)]); p[:detalle_recibos][0].delete(campo)
        res = cobrar(p)
        assert_rechazado(res, 'contrato_desactualizado')
        refute_match(/#{campo}|fecha_calculo|usa_mora/, res.get_msgs.join(' '), 'el mensaje al usuario no debe nombrar campos tecnicos')
        assert_equal ['La solicitud usa un contrato de cobro desactualizado. Actualice la aplicación.'], res.get_msgs
      end
      p = payload_recibo([detalle(@facturas[0], 100, 0, modo_mora: 'automatica')]); # automática sin porcentaje_mora
      assert_rechazado(cobrar(p), 'contrato_desactualizado')
    end
    assert_match(/modo_mora/, log)
    assert_match(/porcentaje_mora/, log)
    assert_match(/fecha_calculo/, log)
    assert_equal antes, estado
  end

  # --- Identidad y duplicados ------------------------------------------------------------------------------------------

  test 'factura de otro cliente es rechazada' do
    otro = Cliente.new(nombre: 'Otro', apellido: 'Cliente', telefono: '8091', sexo: 'M', direccion: 'x', balance: 500.0, limite_credito: 30, maximo_credito: 1000, vendedor_id: @user.id).tap { |c| c.save!(validate: false) }
    ajena = CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: otro.id, balance: 500.0, total_factura: 500.0, estado: true, pagada: false, tipo: 'venta').tap { |f| f.save!(validate: false) }
    begin
      assert_rechazado(cobrar(payload_recibo([detalle(ajena, 100, 0)])), 'cobro_invalido', /no pertenece al cliente/)
      assert_equal 500.0, ajena.reload.balance
    ensure
      CabeceraFactura.where(id: ajena.id).delete_all
      Cliente.where(id: otro.id).delete_all
    end
  end

  test 'factura duplicada dentro del recibo es rechazada' do
    antes = estado
    assert_rechazado(cobrar(payload_recibo([detalle(@facturas[1], 100, 0), detalle(@facturas[1], 100, 0)])), 'cobro_invalido', /más de una vez/)
    assert_equal antes, estado
  end

  test 'factura inexistente, pagada, inactiva o de otro tipo es rechazada' do
    antes = estado
    assert_rechazado(cobrar(payload_recibo([detalle(@facturas[1], 100, 0, cabecera_factura_id: 999_999_999, balance_esperado: 5000)])), 'cobro_invalido', /no existe/)
    @facturas[1].update_columns(pagada: true)
    refute cobrar(payload_recibo([detalle(@facturas[1], 100, 0)])).status_valid
    @facturas[1].update_columns(pagada: false, estado: false)
    refute cobrar(payload_recibo([detalle(@facturas[1], 100, 0)])).status_valid
    @facturas[1].update_columns(estado: true, tipo: 'compra')
    assert_rechazado(cobrar(payload_recibo([detalle(@facturas[1], 100, 0)])), 'cobro_invalido', /venta o pre-venta/)
    @facturas[1].update_columns(tipo: 'venta')
    assert_equal antes, estado
  end

  # --- Distribución primero mora, luego capital -------------------------------------------------------------------------

  test 'con capital la mora recibida debe ser toda la aplicable; sin capital debe ser positiva y no mayor' do
    hoy_caso_real do
      assert_rechazado(cobrar(payload_recibo([automatica(@facturas[0], 1000, 100, aplicable: 191.03)], fecha_calculo: '2026-12-08')), 'cobro_invalido', /toda la mora aplicable/)
      parcial = detalle(@facturas[0], 1000, 100, modo_mora: 'personalizada', mora_aplicable: 191.03)
      assert_rechazado(cobrar(payload_recibo([parcial], fecha_calculo: '2026-12-08')), 'cobro_invalido', /toda la mora aplicable/)
      assert_rechazado(cobrar(payload_recibo([detalle(@facturas[0], 0, 250, mora_aplicable: 191.03)], fecha_calculo: '2026-12-08')), 'cobro_invalido', /no puede superar/)
      assert_rechazado(cobrar(payload_recibo([detalle(@facturas[0], 0, 0, mora_aplicable: 191.03)], fecha_calculo: '2026-12-08')), 'cobro_invalido', /mayor a 0/)
    end
  end

  test 'pago parcial de la mora automatica sin capital es valido' do
    hoy_caso_real do
      res = cobrar(payload_recibo([detalle(@facturas[0], 0, 100, modo_mora: 'automatica', porcentaje_mora: 2, mora_aplicable: 191.03, balance_esperado: 49_350)], fecha_calculo: '2026-12-08'))
      assert res.status_valid, res.get_msgs.inspect
      assert_equal 49_350.0, @facturas[0].reload.balance
      assert_equal 100_000.0, @cliente.reload.balance
    end
  end

  # --- Identificadores estrictos, estructura del cuerpo y campos que el servidor define -----------------------------------

  test 'ALTO 1: ids de factura no enteros estrictos o duplicados disfrazados se rechazan sin cobrar dos veces' do
    antes = estado
    n = @facturas[1].id
    [[n, n], [n, n.to_s], [n.to_s, n.to_s], [n, "#{n} "], [n, "0#{n}"], [n, n.to_f], [n, "#{n}.0"], ["#{n} ", "#{n} "]].each do |par|
      p = payload_recibo(par.map { |id| detalle(@facturas[1], 100, 20, cabecera_factura_id: id, balance_esperado: 5000) }, completar: false)
      p[:detalle_recibos].each { |d| d.merge!(modo_mora: 'personalizada', mora_aplicable: 20, balance_esperado: 5000) }
      assert_rechazado(cobrar(p), 'cobro_invalido')
    end
    assert_equal antes, estado
  end

  test 'ALTO 1: ids invalidos (nil, vacio, 0, negativo, texto) y cliente_id invalido son cobro_invalido' do
    antes = estado
    [nil, '', 0, -1, '12abc', 'abc', '12.5', '0', '-3', [1], { a: 1 }, true].each do |id|
      p = payload_recibo([detalle(@facturas[1], 100, 0, balance_esperado: 5000)])
      p[:detalle_recibos][0][:cabecera_factura_id] = id
      assert_rechazado(cobrar(p), 'cobro_invalido', /cabecera_factura_id/)
    end
    ['12abc', nil, 0, '', -5, 1.5].each do |cid|
      p = payload_recibo([detalle(@facturas[1], 100, 0)])
      p[:cliente_id] = cid
      assert_rechazado(cobrar(p), 'cobro_invalido', /cliente_id/)
    end
    assert_equal antes, estado
  end

  test 'ALTO 1: id de factura como texto entero valido se acepta y se usa normalizado' do
    p = payload_recibo([detalle(@facturas[1], 100, 0, cabecera_factura_id: @facturas[1].id.to_s, balance_esperado: 5000)])
    p[:cliente_id] = @cliente.id.to_s
    res = cobrar(p)
    assert res.status_valid, res.get_msgs.inspect
    assert_equal 4_900.0, @facturas[1].reload.balance
    assert_equal [@facturas[1].id], DetalleRecibo.where(cabecera_factura_id: @facturas[1].id).pluck(:cabecera_factura_id)
  end

  test 'MEDIO 3 fecha_equivalente enviada por el cliente es rechazada' do
    antes = estado
    ['2099-01-01', '2026-12-08T10:00:00', Time.zone.now.iso8601].each do |fecha|
      p = payload_recibo([detalle(@facturas[1], 100, 0)])
      p[:fecha_equivalente] = fecha
      assert_rechazado(cobrar(p), 'cobro_invalido', /fecha_equivalente/)
    end
    assert_equal antes, estado
    sin_fecha = cobrar(payload_recibo([detalle(@facturas[1], 100, 0)]))
    assert sin_fecha.status_valid, sin_fecha.get_msgs.inspect
  end

  test 'MEDIO 4 id en el recibo o en un detalle (edicion) es rechazado' do
    antes = estado
    p = payload_recibo([detalle(@facturas[1], 100, 0)]); p[:id] = 1
    assert_rechazado(cobrar(p), 'cobro_invalido', /modificar un recibo existente/)
    p = payload_recibo([detalle(@facturas[1], 100, 0, id: 1)])
    assert_rechazado(cobrar(p), 'cobro_invalido', /modificar un recibo existente/)
    assert_equal antes, estado
  end

  test 'BAJO 7 detalle_recibos que no es arreglo de objetos da 409 sin excepcion' do
    antes = estado
    [nil, 'texto', {}, { a: 1 }, 5, []].each do |valor|
      p = payload_recibo([detalle(@facturas[1], 100, 0)])
      p[:detalle_recibos] = valor
      res = nil
      assert_nothing_raised { res = cobrar(p) }
      assert_rechazado(res, 'cobro_invalido', /detalle_recibos/)
    end
    p = payload_recibo([detalle(@facturas[1], 100, 0)]); p[:detalle_recibos] = ['texto', 5]
    assert_rechazado(cobrar(p), 'cobro_invalido', /objeto/)
    assert_equal antes, estado
  end

  # --- Concurrencia, errores y secuencia -------------------------------------------------------------------------------

  test 'un deadlock durante el cobro devuelve 409 controlado' do
    original = RecibosIngreso.method(:bloquear_para_cobro)
    RecibosIngreso.singleton_class.send(:define_method, :bloquear_para_cobro) { |_params, _tipo| raise ActiveRecord::Deadlocked, 'simulado' }
    begin
      res = cobrar(payload_recibo([detalle(@facturas[1], 100, 0)]))
      refute res.status_valid
      assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
      assert_match(/otro proceso/, res.get_msgs.join(' '))
    ensure
      RecibosIngreso.singleton_class.send(:define_method, :bloquear_para_cobro, original)
    end
  end

  test 'la secuencia del recibo se incrementa por tipo_factura_id (no por id de fila)' do
    refute_equal 17, @secuencia.id
    assert_equal 0, @secuencia.reload.secuencia
    assert cobrar(payload_recibo([detalle(@facturas[1], 100, 0)])).status_valid
    assert_equal 1, @secuencia.reload.secuencia
  end
end
