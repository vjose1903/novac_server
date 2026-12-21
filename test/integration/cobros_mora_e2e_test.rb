require 'test_helper'
require 'bigdecimal'
require_relative '../support/cobros_helper'

# Flujo financiero completo por HTTP contra la aplicacion real (rutas, autenticacion con token, autorizacion por permiso,
# validacion autoritativa y reporte), con Firebase simulado (proveedor inyectado) y datos sinteticos. Sin fixtures y con
# transacciones reales: cada paso verifica los balances de facturas y cliente. Ver docs/testing.md.
#
# La nota de credito se aplica con la misma mecanica del flujo de notas (agregar_nota_a_cabecera_factura) y no por
# POST /notas, porque ese endpoint depende de DGII/e-CF (secuencias fiscales y firma), que no se simulan aqui.
class CobrosMoraE2eTest < ActionDispatch::IntegrationTest
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  HOY = Time.zone.local(2026, 12, 8, 10)

  setup do
    crear_base_cobros(balance_cliente: 79_350.0, balances_facturas: [49_350.0, 10_000.0, 20_000.0])
    @cliente.update_columns(estado: true)
    @facturas.each_with_index { |f, i| f.update_columns(fecha_equivalente: Time.zone.local(2026, 11, 1, 10), fecha_vencimiento: Time.zone.local(2026, 12, 2, 12), numero_comprobante: i.zero? ? 'E320000021976' : "E32SINT#{i}") }
    previo = RecibosIngreso.new(user_id: @user.id, tipo_factura_id: 17, cliente_id: @cliente.id, total: 121_400, fecha_equivalente: Time.zone.local(2026, 11, 19, 10), estado: true)
    previo.save!(validate: false)
    DetalleRecibo.new(recibos_ingreso_id: previo.id, cabecera_factura_id: @facturas[0].id, deposito: 121_400.0, mora: 0.0, balance_anterior_factura: 170_750.0, balance_factura: 49_350.0, is_ultimo: true).save!(validate: false)
    @previo_id = previo.id
    @tipo_credito = registrar(TipoFactura.new(id: next_id(TipoFactura) + 100_000, key: 'nota_de_credito', serie: 'normal'))
    @memo = TiposNotasId.instance_variable_get(:@credito)
    TiposNotasId.instance_variable_set(:@credito, @tipo_credito.id)
    @headers = @user.create_new_auth_token.merge('X-Empresa-Id' => EMPRESA_PRUEBA, 'Content-Type' => 'application/json')
    conceder_permisos('recibo_ingreso', 'create', 'revertir_recibo')
    configurar_mora(true)
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
  end

  teardown do
    TiposNotasId.instance_variable_set(:@credito, @memo)
    ids = Nota.where(cliente_id: @cliente.id).pluck(:id)
    FacturaAplicada.where(nota_id: ids).delete_all
    Nota.where(id: ids).delete_all
    ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE user_id = #{@user.id}")
    RolPermisoAccion.where(role_id: @role.id).delete_all
    Role.where(id: @role.id).delete_all
    PermisoAccion.where(id: @pa_ids).delete_all
    Permiso.where(id: @permiso.id).delete_all
    Accion.where(id: @accion_ids).delete_all
    limpiar_cobros
  end

  def conceder_permisos(nombre, *acciones)
    @permiso = Permiso.new(nombre: nombre, descripcion: nombre)
    @permiso.save!(validate: false)
    @role = Role.new(nombre: 'rol-e2e', descripcion: 'x', estado: true)
    @role.save!(validate: false)
    @accion_ids = []
    @pa_ids = []
    acciones.each do |d|
      accion = Accion.new(nombre: d, descripcion: d)
      accion.save!(validate: false)
      pa = PermisoAccion.new(permiso_id: @permiso.id, accion_id: accion.id)
      pa.save!(validate: false)
      @accion_ids << accion.id
      @pa_ids << pa.id
      RolPermisoAccion.new(role_id: @role.id, permiso_accion_id: pa.id).save!(validate: false)
    end
    ActiveRecord::Base.connection.execute("INSERT INTO users_roles (user_id, role_id) VALUES (#{@user.id}, #{@role.id})")
  end

  # Oraculo independiente de la aplicacion: saldo * pct / 100 * dias / dias_del_mes, half-up a 2 decimales.
  def mora(saldo, dias, dias_mes, pct = 2)
    (BigDecimal(saldo.to_s) * BigDecimal(pct.to_s) / 100 * dias / dias_mes).round(2, BigDecimal::ROUND_HALF_UP).to_f
  end

  def detalle(factura, deposito, mora_monto, modo: 'automatica', pct: 2)
    d = { cabecera_factura_id: factura.id, deposito: deposito, mora: mora_monto, pago_total: false, descripcion: 'Abono', pago_a_tiempo: true,
          modo_mora: modo, mora_aplicable: mora_monto, balance_esperado: factura.reload.balance }
    d[:porcentaje_mora] = pct if modo == 'automatica'
    d
  end

  def cobrar(detalles)
    post '/recibos_ingresos', params: payload_recibo(detalles, fecha_calculo: '2026-12-08').to_json, headers: @headers
    RecibosIngreso.where(cliente_id: @cliente.id).where.not(id: @previo_id).order(:id).last
  end

  def balances
    [*@facturas.map { |f| f.reload.balance }, @cliente.reload.balance]
  end

  def aplicar_nota_credito(factura, monto)
    nota = Nota.new(user_id: @user.id, cliente_id: @cliente.id, tipo_factura_id: @tipo_credito.id, total: monto, estado: true)
    nota.save!(validate: false)
    aplicada = FacturaAplicada.new(nota_id: nota.id, cabecera_factura_id: factura.id, total: monto, tipo_factura_id: nota.tipo_factura_id)
    aplicada.save!(validate: false)
    assert CabeceraFactura.agregar_nota_a_cabecera_factura(aplicada, nota).status_valid
    assert Cliente.calculate_balance_cliente(@cliente.id, monto, '-', true).status_valid
  end

  def reporte(extra = {})
    get '/reportes/custom/cuentas_cobrar', params: { tipo_reporte: 'cuentas_cobrar', tipo: Report::CxC.por_cliente, cliente_id: @cliente.id, include_mora: 'true', include_pagadas: 'true',
                                                    desde: '2026-11-01', hasta: '2026-11-01' }.merge(extra), headers: @headers
    assert_response :success, response.body
    JSON.parse(response.body)
  end

  def filas(json)
    json['contenido_reporte']
  end

  test 'flujo completo: cobro automatico, solo mora, capital, mora personalizada, anulacion con nota posterior y reporte CxC' do
    travel_to(HOY) do
      assert_equal [49_350.0, 10_000.0, 20_000.0, 79_350.0], balances

      # 1. Caso permanente: mora automatica 191.03 sobre 49,350 (total 49,541.03) + abono a capital de 1,000.
      assert_equal 191.03, mora(49_350, 6, 31)
      r1 = cobrar([detalle(@facturas[0], 1000, 191.03)])
      assert_response :success, response.body
      assert_equal [48_350.0, 10_000.0, 20_000.0, 78_350.0], balances
      assert_equal 191.03, r1.detalle_recibos.first.mora
      assert_equal 1191.03, r1.total

      # 2. Solo mora: no toca capital de factura ni de cliente.
      m2 = mora(10_000, 6, 31)
      assert_equal 38.71, m2
      cobrar([detalle(@facturas[1], 0, m2)])
      assert_response :success, response.body
      assert_equal [48_350.0, 10_000.0, 20_000.0, 78_350.0], balances

      # 3. Pago de capital con su mora automatica.
      m3 = mora(20_000, 6, 31)
      r3 = cobrar([detalle(@facturas[2], 5000, m3)])
      assert_response :success, response.body
      assert_equal [48_350.0, 10_000.0, 15_000.0, 73_350.0], balances

      # 4. Mora personalizada 0 (condonacion) con abono a capital.
      cobrar([detalle(@facturas[0], 500, 0, modo: 'personalizada')])
      assert_response :success, response.body
      assert_equal [47_850.0, 10_000.0, 15_000.0, 72_850.0], balances

      # 5. Mora automatica incorrecta (un dia de mas): rechazada con 409 y sin cambios.
      antes = balances
      cobrar([detalle(@facturas[1], 100, mora(10_000, 7, 31))])
      assert_response :conflict
      assert_equal 'mora_discrepancia', JSON.parse(response.body).dig('data', 'codigo')
      assert_equal antes, balances

      # 6. Nota de credito posterior sobre la factura 3 y anulacion del recibo del paso 3 (solo se devuelve el capital cobrado).
      aplicar_nota_credito(@facturas[2], 1_000)
      assert_equal [47_850.0, 10_000.0, 14_000.0, 71_850.0], balances
      get "/recibos_ingresos/revertir/by_id/#{r3.id}", headers: @headers
      assert_response :success, response.body
      assert_equal [47_850.0, 10_000.0, 19_000.0, 76_850.0], balances
      refute RecibosIngreso.where(id: r3.id, estado: true).exists?

      # 7. Reporte CxC por HTTP: la mora la calcula el servidor con el balance actual y los pagos vigentes.
      rows = filas(reporte)
      por_id = rows.to_h { |f| [f['id'], f] }
      assert_equal 0.0, por_id[@facturas[0].id]['total_mora'].to_f, 'capital pagado hoy: base = hoy, 0 dias'
      assert_equal 0.0, por_id[@facturas[1].id]['total_mora'].to_f, 'la mora de 38.71 ya fue pagada (solo mora)'
      assert_equal mora(19_000, 6, 31), por_id[@facturas[2].id]['total_mora'].to_f, 'tras anular, vuelve a contar desde el vencimiento'
      assert_equal 19_000.0 + mora(19_000, 6, 31), por_id[@facturas[2].id]['total_calculado'].to_f
    end
  end

  test 'caso permanente 191.03 / 49,541.03 en el reporte HTTP antes de cobrar' do
    travel_to(HOY) do
      f = filas(reporte).find { |x| x['id'] == @facturas[0].id }
      assert_equal 191.03, f['total_mora'].to_f
      assert_equal 49_541.03, f['total_calculado'].to_f
    end
  end

  test 'caso original por HTTP: la mora 604.94 se RECHAZA (409 mora_discrepancia, nada escrito) y 191.03 liquida la factura con total 49,541.03' do
    travel_to(HOY) do
      assert_equal 191.03, mora(49_350, 6, 31)
      antes = balances
      recibos_antes = RecibosIngreso.where(cliente_id: @cliente.id).count
      cobrar([detalle(@facturas[0], 49_350, 604.94)])
      assert_response :conflict
      assert_equal 'mora_discrepancia', JSON.parse(response.body).dig('data', 'codigo')
      assert_equal antes, balances
      assert_equal recibos_antes, RecibosIngreso.where(cliente_id: @cliente.id).count

      r = cobrar([detalle(@facturas[0], 49_350, 191.03)])
      assert_response :success, response.body
      assert_equal 49_541.03, r.total
      assert_equal [0.0, 10_000.0, 20_000.0, 30_000.0], balances
    end
  end

  test 'sin permiso create el cobro es 403 y no cambia balances (control negativo del flujo)' do
    travel_to(HOY) do
      ActiveRecord::Base.connection.execute("DELETE FROM users_roles WHERE user_id = #{@user.id}")
      antes = balances
      cobrar([detalle(@facturas[0], 1000, 191.03)])
      assert_response :forbidden
      assert_equal antes, balances
    end
  end
end
