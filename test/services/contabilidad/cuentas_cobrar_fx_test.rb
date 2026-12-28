require 'test_helper'
require 'minitest/mock'

class CuentasCobrarFxTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    travel_to Time.zone.local(2026, 12, 11, 12)
    @empresa_previa = ENV['FIREBASE_EMPRESA_ID']
    @proveedor_mora_previo = MoraConfiguracion.proveedor
    ENV['FIREBASE_EMPRESA_ID'] = 'empresa-prueba'
    MoraConfiguracion.reiniciar!
    MoraConfiguracion.proveedor = ->(_empresa) { true }
    qa_assert_database_contable! if name.include?('QA')
    uid = SecureRandom.uuid
    @actor = User.create!(
      uid: uid, provider: 'email', email: "cxc-fx-#{uid}@example.test", usuario: "cxc-fx-#{uid}",
      nombre: 'CxC', apellido: 'FX', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    monedas_funcionales = Divisa.where(estado: true, is_principal: true).limit(2).to_a
    raise 'El fixture CxC FX requiere como máximo una moneda funcional activa previa.' if monedas_funcionales.length > 1
    @moneda_funcional = monedas_funcionales.first || insert_test_row(Divisa,
      nombre: "DOP CxC #{uid}", simbolo: 'RD$', code: "DOP#{uid.first(6).upcase}",
      estado: true, is_principal: true, current_tasa: 1)
    @divisa = insert_test_row(Divisa,
      nombre: "USD CxC #{uid}", simbolo: 'US$', code: "USD#{uid.first(6).upcase}", estado: true,
      is_principal: false)
    @cliente = insert_test_row(Cliente,
      nombre: "Cliente CxC FX #{uid.first(6)}", apellido: 'Test', telefono: '0000000000',
      direccion: 'Dirección de prueba', sexo: 'i', limite_credito: 30, maximo_credito: 100_000,
      vendedor_id: @actor.id, estado: true, balance: 0)
    @period = insert_test_row(PeriodoFiscal,
      fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true)
    insert_test_row(DetallePeriodoFiscal,
      periodo_fiscal_id: @period.id, enero: true, febrero: true, marzo: true, abril: true,
      mayo: true, junio: true, julio: true, agosto: true, septiembre: true,
      octubre: true, noviembre: true, diciembre: true)
    @tipo_venta = tipo_factura!(TiposFacturasKey.venta_credito, TiposFacturasDescripcion.venta_credito)
    @tipo_recibo = tipo_factura!(TiposFacturasKey.recibo_ingreso, TiposFacturasDescripcion.recibo_ingreso)
    preparar_paquete_ncf_venta!
    @article_type = insert_test_row(TipoArticulo,
      descripcion: "Servicio CxC FX #{uid.first(6)}", tipo: TipoArticuloType.servicio)
    @article = insert_test_row(Articulo,
      tipo_articulo_id: @article_type.id, nombre: "Servicio CxC FX #{uid.first(6)}", estado: true,
      existencia: 0, costo_principal: 0, precio_principal: 100, medida: 'Unidad', vendido_en: 'Unidad')
    preparar_cuentas_y_politica!
    preparar_plantillas!
  end

  teardown do
    travel_back
    MoraConfiguracion.reiniciar!
    MoraConfiguracion.proveedor = @proveedor_mora_previo
    ENV['FIREBASE_EMPRESA_ID'] = @empresa_previa
  end

  test 'gate off bloquea venta y recibo FX sin persistencia parcial' do
    gates = Contabilidad::FeatureGateMonedaExtranjera
    skip 'Uno o más gates de venta/recibo/subledger CxC FX están habilitados en este entorno.' if
      gates::VENTAS_FX_HABILITADAS || gates::PARTIDAS_CXC_FACTURAS_FX_HABILITADAS ||
      gates::RECIBOS_FX_HABILITADOS || gates::PARTIDAS_CXC_COBROS_FX_HABILITADAS

    request_key = SecureRandom.uuid
    facturas_antes = CabeceraFactura.count
    postings_venta_antes = ContabilizacionAutomatica.where(evento_key: 'factura_venta_credito').count
    partidas_venta_antes = PartidaCuentaCobrarDivisa.where(evento: 'factura').count
    venta_response = with_actor do
      CabeceraFactura.create_factura(venta_params(request_key), true)
    end
    refute venta_response.status_valid
    assert_equal facturas_antes, CabeceraFactura.count
    assert_not Inventario::IdempotencyRequest.exists?(entity_type: 'cabecera_factura', action: 'create', idempotency_key: request_key)
    assert_equal postings_venta_antes, ContabilizacionAutomatica.where(evento_key: 'factura_venta_credito').count
    assert_equal partidas_venta_antes, PartidaCuentaCobrarDivisa.where(evento: 'factura').count

    invoice = insert_test_row(CabeceraFactura,
      tipo_factura_id: @tipo_venta.id, user_id: @actor.id, cliente_id: @cliente.id,
      numero_factura: 970_000 + rand(10_000), numero_comprobante: "GATE-CXC-#{SecureRandom.hex(4)}",
      condicion: 'Crédito', estado: true, tipo: 'venta', divisa_id: @divisa.id,
      fecha_equivalente: Time.zone.parse('2026-12-10 12:00:00'), total_factura: 100, balance: 100,
      created_at: Time.current, updated_at: Time.current)
    recibos_antes = RecibosIngreso.count
    partidas_antes = PartidaCuentaCobrarDivisa.count
    postings_recibo_antes = ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    response = with_actor do
      with_open_period do
        RecibosIngreso.create_update_recibo(recibo_params(invoice, importe: 20), true)
      end
    end
    refute response.status_valid
    assert_equal recibos_antes, RecibosIngreso.count
    assert_equal partidas_antes, PartidaCuentaCobrarDivisa.count
    assert_equal postings_recibo_antes, ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('0'), @cliente.reload.balance.to_d
  end

  test 'QA nota de crédito FX libera el valor histórico y revierte el auxiliar' do
    qa_assert_database_contable!
    gates = Contabilidad::FeatureGateMonedaExtranjera
    keys = %i[VENTAS_FX_HABILITADAS PARTIDAS_CXC_FX_HABILITADAS PARTIDAS_CXC_FACTURAS_FX_HABILITADAS
      PARTIDAS_CXC_COBROS_FX_HABILITADAS RECIBOS_FX_HABILITADOS]
    anteriores = keys.to_h { |key| [key, gates.const_get(key)] }
    begin
      keys.each { |key| gates.send(:remove_const, key); gates.const_set(key, true) }
      tipo = tipo_factura!('nota_de_credito', 'Nota crédito QA')
      tipo.update_columns(serie: 'normal', referencia: '04')
      insert_test_row(SecuenciaComprobante, tipo_factura_id: tipo.id, secuencia: 90_000_000, referencia: '04',
        desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1),
        fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
      create_template!('nota_credito_venta', [
        { orden: 1, concepto: 'Ingreso', lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle',
          selector_tipo: 'cuenta_origen', selector_key: 'ingreso_ventas', omitir_si_cero: false },
        { orden: 2, concepto: 'CxC', lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle',
          selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: false }
      ]).validar_completa!
      venta = with_actor { with_open_period { CabeceraFactura.create_factura(venta_params(SecureRandom.uuid), true) } }
      assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
      factura = CabeceraFactura.find(venta.get_data[:id] || venta.get_data['id'])
      detalle = factura.detalle_facturas.sole
      params = ActionController::Parameters.new(
        idempotency_key: SecureRandom.uuid, cliente_id: factura.cliente_id, tipo_factura_id: tipo.id,
        serie: 'normal', fecha_equivalente: '2026-12-11', bruto: 10, itbis: 0, total: 10,
        facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 10, detalles_facturas_notas: [{
          articulo_id: detalle.articulo_id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad',
          cantidad: 0, cantidad_origin: 0, cantidad_en_unidades: 0, itbis: 0, itbis_real: 0,
          descuento: 0, descuento_real: 0, precio: 10, precio_real: 10, costo: 0, total: 10
        }] }]
      )
      respuesta = with_actor { with_open_period { Nota.create_nota(params) } }
      assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
      nota = Nota.find(respuesta.get_data[:id] || respuesta.get_data['id'])
      gl = ContabilizacionAutomatica.find_by!(evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: nota.id)
        .cabeza_asiento_contable.detalles_asientos_contables
      assert_equal [580, 580], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)]
      assert gl.all? { |linea| linea.evidencia_moneda_detalle_asiento&.fuente_tasa == 'valor_en_libros' }
      assert_equal 90, factura.reload.balance.to_d
      assert_equal [90, 5220], [saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      cancel = ActionController::Parameters.new(id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')
      reversa = with_actor { with_open_period { Nota.anular_nota(cancel) } }
      assert reversa.status_valid, reversa.get_msgs.to_a.join(' | ')
      assert_equal [100, 100, 5800], [factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      rev_gl = ContabilizacionAutomatica.find_by!(evento_key: 'nota_credito_venta_reversion', origen_type: 'Nota', origen_id: nota.id)
        .cabeza_asiento_contable.detalles_asientos_contables
      assert_equal 580, rev_gl.sum(:valor_debito_decimal)
      assert with_actor { with_open_period { Nota.anular_nota(cancel).status_valid } }
      assert_equal 2, PartidaCuentaCobrarDivisa.where(origen_type: 'Nota', origen_id: nota.id).count
    ensure
      anteriores.each { |key, value| gates.send(:remove_const, key); gates.const_set(key, value) }
    end
  end

  test 'QA notas FX parciales conservan el residual y revierten en orden inverso' do
    qa_assert_database_contable!
    %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    gates = Contabilidad::FeatureGateMonedaExtranjera
    keys = %i[VENTAS_FX_HABILITADAS PARTIDAS_CXC_FX_HABILITADAS PARTIDAS_CXC_FACTURAS_FX_HABILITADAS
      PARTIDAS_CXC_COBROS_FX_HABILITADAS RECIBOS_FX_HABILITADOS]
    anteriores = keys.to_h { |key| [key, gates.const_get(key)] }
    begin
      keys.each { |key| gates.send(:remove_const, key); gates.const_set(key, true) }
      tipo = tipo_factura!('nota_de_credito', 'Nota crédito QA')
      tipo.update_columns(serie: 'normal', referencia: '04')
      insert_test_row(SecuenciaComprobante, tipo_factura_id: tipo.id, secuencia: 90_000_000, referencia: '04',
        desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1),
        fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
      create_template!('nota_credito_venta', [
        { orden: 1, concepto: 'Ingreso', lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle',
          selector_tipo: 'cuenta_origen', selector_key: 'ingreso_ventas', omitir_si_cero: false },
        { orden: 2, concepto: 'CxC', lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle',
          selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: false }
      ]).validar_completa!
      venta_payload = venta_params(SecureRandom.uuid)
      venta_payload[:tasa_manual] = '58.1234567'
      venta = with_actor { with_open_period { CabeceraFactura.create_factura(venta_payload, true) } }
      assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
      factura = CabeceraFactura.find(venta.get_data[:id] || venta.get_data['id'])
      detalle = factura.detalle_facturas.sole
      crear_nota = lambda do |monto, key = SecureRandom.uuid, fecha = '2026-12-11'|
        params = ActionController::Parameters.new(
          idempotency_key: key, cliente_id: factura.cliente_id, tipo_factura_id: tipo.id,
          serie: 'normal', fecha_equivalente: fecha, bruto: monto, itbis: 0, total: monto,
          facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: monto, detalles_facturas_notas: [{
            articulo_id: detalle.articulo_id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad',
            cantidad: 0, cantidad_origin: 0, cantidad_en_unidades: 0, itbis: 0, itbis_real: 0,
            descuento: 0, descuento_real: 0, precio: monto, precio_real: monto, costo: 0, total: monto
          }] }])
        with_actor { with_open_period { Nota.create_nota(params) } }
      end
      keys_notas = Array.new(3) { SecureRandom.uuid }
      notas = %w[33.33 33.33 33.34].map.with_index do |monto, index|
        respuesta = crear_nota.call(monto, keys_notas[index])
        assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
        Nota.find(respuesta.get_data[:id] || respuesta.get_data['id'])
      end
      replay = crear_nota.call('33.33', keys_notas.first)
      assert replay.status_valid, replay.get_msgs.to_a.join(' | ')
      assert_equal notas.first.id, replay.get_data[:id] || replay.get_data['id']
      refute crear_nota.call('33.34', keys_notas.first).status_valid
      assert_equal [0, 0, 0], [factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      notas.each do |nota|
        gl = ContabilizacionAutomatica.find_by!(evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: nota.id)
          .cabeza_asiento_contable.detalles_asientos_contables
        assert_equal gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)
        assert gl.all? { |linea| linea.evidencia_moneda_detalle_asiento&.fuente_tasa == 'valor_en_libros' }
      end
      anular = lambda do |nota|
        params = ActionController::Parameters.new(id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')
        with_actor { with_open_period { Nota.anular_nota(params) } }
      end
      fuera_de_orden = anular.call(notas.first)
      refute fuera_de_orden.status_valid
      notas.reverse_each do |nota|
        respuesta = anular.call(nota)
        assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
      end
      assert_equal [100, 100, BigDecimal('5812.345670')], [factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      assert_equal 7, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id).count
      exceso = crear_nota.call('100.01')
      refute exceso.status_valid
      refute crear_nota.call('1', SecureRandom.uuid, '2026-12-09').status_valid
      assert_equal [100, 100, BigDecimal('5812.345670')], [factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
    ensure
      anteriores.each { |key, value| gates.send(:remove_const, key); gates.const_set(key, value) }
      %i[@credito @credito_electronica @debito @debito_electronica].each do |ivar|
        TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
      end
    end
  end

  test 'QA NC FX física tras cobro conserva WAC y GL y revierte en orden' do
    qa_assert_database_contable!
    travel_to Time.zone.local(2026, 12, 10, 12)
    tipos_cache = %i[@credito @credito_electronica @debito @debito_electronica]
    tipos_cache.each { |v| TiposNotasId.remove_instance_variable(v) if TiposNotasId.instance_variable_defined?(v) }
    gates = Contabilidad::FeatureGateMonedaExtranjera
    keys = %i[VENTAS_FX_HABILITADAS PARTIDAS_CXC_FX_HABILITADAS PARTIDAS_CXC_FACTURAS_FX_HABILITADAS
      PARTIDAS_CXC_COBROS_FX_HABILITADAS RECIBOS_FX_HABILITADOS]
    anteriores = keys.to_h { |key| [key, gates.const_get(key)] }
    begin
      keys.each { |key| gates.send(:remove_const, key); gates.const_set(key, true) }
      tipo = tipo_factura!('nota_de_credito', 'Nota crédito QA')
      tipo.update_columns(serie: 'normal', referencia: '04')
      insert_test_row(SecuenciaComprobante, tipo_factura_id: tipo.id, secuencia: 90_000_000, referencia: '04',
        desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1),
        fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
      tipo_bien = insert_test_row(TipoArticulo, descripcion: 'Bien NC FX QA', tipo: TipoArticuloType.venta_normal)
      @article.update_columns(tipo_articulo_id: tipo_bien.id, existencia: 0, costo_principal: 10,
        created_at: Time.zone.local(2026, 12, 9, 12), updated_at: Time.zone.local(2026, 12, 9, 12))
      activo = CuentaContable.find(@cxc_config.cuenta_contable_id).grupo_cuenta_id
      nominal = insert_test_row(GrupoCuenta, descripcion: 'Costo NC FX', grupo: 5, origen: 'D', tipo: 'N', estado: true)
      cuentas = {}
      { 'inventario' => [activo, 'D', 'R'], 'costo_ventas' => [nominal.id, 'D', 'N'] }.each do |key, (grupo, origen, clase)|
        control = insert_test_row(CuentaContable, grupo_cuenta_id: grupo, descripcion: "Control #{key}",
          codigo: "C#{key}-#{SecureRandom.hex(3)}", nivel: 2, origen: origen, tipo: clase, is_control: true, estado: true)
        cuenta = insert_test_row(CuentaContable, grupo_cuenta_id: grupo, descripcion: "Aux #{key}",
          codigo: "A#{key}-#{SecureRandom.hex(3)}", nivel: 3, origen: origen, tipo: clase, is_control: false,
          estado: true, cuenta_control_id: control.id)
        cfg = insert_test_row(ConfiguracionEntidadCuenta, entidad: 'articulo', key: key, descripcion: key,
          cuenta_contable_id: control.id, has_individual: true, has_comun: false)
        insert_test_row(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg.id, origen_entidad_type: 'Articulo',
          origen_entidad_id: @article.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta.id, key: key, is_comun: false)
        cuentas[key] = [cuenta.id, cfg.id]
      end
      insert_test_row(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1,
        itbis_recuperable: 'separar_credito_fiscal', cargos_indirectos: 'registrar_como_gasto',
        devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
        compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
        evento_salida_factura_adelantada: 'al_facturar')
      create_template!('factura_venta_costo_ventas', cuentas.map.with_index do |(key, (_, cfg)), i|
        { orden: i + 1, concepto: key, lado: key == 'costo_ventas' ? 'debito' : 'credito', importe_key: 'valor_funcional',
          ambito: 'detalle', selector_tipo: 'entidad_configurada', selector_entidad: 'articulo', selector_key: key,
          configuracion_entidad_cuenta_id: cfg, omitir_si_cero: false }
      end).validar_completa!
      create_template!('nota_credito_venta', %w[ingreso_ventas cuenta_por_cobrar costo_ventas inventario].map.with_index do |key, i|
        { orden: i + 1, concepto: key, lado: %w[cuenta_por_cobrar costo_ventas].include?(key) ? 'credito' : 'debito',
          importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: key,
          omitir_si_cero: %w[costo_ventas inventario].include?(key) }
      end).validar_completa!
      apertura = Inventario::Apertura.new
      lote = apertura.crear!(atributos: { fecha_corte: '2026-12-10', request_key: SecureRandom.uuid, detalles: [{
        articulo_id: @article.id, cantidad_base: '10', costo_unitario_funcional: '10', existencia_snapshot: '0',
        articulo_updated_at_snapshot: @article.reload.updated_at.iso8601(6) }] }, actor: @actor)
      with_actor { apertura.aprobar!(apertura: lote, request_key: SecureRandom.uuid, actor: @actor) }
      venta_params_fx = venta_params(SecureRandom.uuid)
      venta_params_fx[:total_factura] = venta_params_fx[:Bruto] = venta_params_fx[:balance] = 400
      linea = venta_params_fx[:detalle_facturas].first
      linea[:cantidad] = linea[:cantidad_en_unidades] = 4
      linea[:total] = 400
      venta = with_actor { with_open_period { CabeceraFactura.create_factura(venta_params_fx, true) } }
      assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
      factura = CabeceraFactura.find(venta.get_data[:id] || venta.get_data['id'])
      detalle = factura.detalle_facturas.sole
      cuentas.each do |key, (historica, cfg)|
        cuenta = CuentaContable.find(historica)
        sustituta = insert_test_row(CuentaContable, grupo_cuenta_id: cuenta.grupo_cuenta_id,
          descripcion: "Nueva #{key}", codigo: "N#{key}-#{SecureRandom.hex(3)}", nivel: 3,
          origen: cuenta.origen, tipo: cuenta.tipo, is_control: false, estado: true, cuenta_control_id: cuenta.cuenta_control_id)
        EntidadCuentaContable.where(configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Articulo',
          origen_entidad_id: @article.id).update_all(cuenta_contable_id: sustituta.id)
      end
      recibo_params_fx = recibo_params(factura, importe: 100)
      recibo_params_fx[:fecha_esperada_fx] = '2026-12-10'
      recibo = with_actor { with_open_period { RecibosIngreso.create_update_recibo(recibo_params_fx, true) } }
      assert recibo.status_valid, recibo.get_msgs.to_a.join(' | ')
      recibo_id = DetalleRecibo.find_by!(cabecera_factura_id: factura.id).recibos_ingreso_id
      crear = lambda do |cantidad, monto, fecha, key = SecureRandom.uuid|
        p = ActionController::Parameters.new(idempotency_key: key, cliente_id: @cliente.id, tipo_factura_id: tipo.id,
          serie: 'normal', fecha_equivalente: fecha, bruto: monto, itbis: 0, total: monto,
          facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: monto, detalles_facturas_notas: [{
            articulo_id: @article.id, detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad',
            cantidad: cantidad, cantidad_origin: 4, cantidad_en_unidades: cantidad, itbis: 0, itbis_real: 0,
            descuento: 0, descuento_real: 0, precio: 100, precio_real: 100, costo: 10, total: monto }] }])
        with_actor { with_open_period { Nota.create_nota(p) } }
      end
      ids = [1, 2].map.with_index do |cantidad, i|
        key = SecureRandom.uuid
        r = crear.call(cantidad, cantidad * 100, '2026-12-10', key)
        assert r.status_valid, r.get_msgs.to_a.join(' | ')
        id = r.get_data[:id] || r.get_data['id']
        replay = crear.call(cantidad, cantidad * 100, '2026-12-10', key)
        assert replay.status_valid, replay.get_msgs.to_a.join(' | ')
        assert_equal id, replay.get_data[:id] || replay.get_data['id']
        id
      end
      saldo = SaldoInventarioValorizado.find(@article.id)
      assert_equal [9, 90, 0, 0, 0], [@article.reload.existencia, saldo.reload.valor_funcional,
        factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      ids.each_with_index do |id, i|
        gl = ContabilizacionAutomatica.find_by!(evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: id)
          .cabeza_asiento_contable.detalles_asientos_contables
        assert_equal (i + 1) * 10, gl.find_by!(rol_contable: 'inventario').valor_debito_decimal
        assert_equal (i + 1) * 10, gl.find_by!(rol_contable: 'costo_ventas').valor_credito_decimal
        assert_equal cuentas.fetch('inventario').first, gl.find_by!(rol_contable: 'inventario').cuenta_contable_auxiliar_id
        assert_equal cuentas.fetch('costo_ventas').first, gl.find_by!(rol_contable: 'costo_ventas').cuenta_contable_auxiliar_id
        assert_equal gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)
      end
      refute crear.call(1, 100, '2026-12-14').status_valid
      revertir_recibo = lambda do |key|
        with_actor do
          with_open_period do
            Contabilidad::AsientosAutomaticos::ReversorRecibo.new.revertir!(recibo_id: recibo_id, tipo: 'by_id',
              fecha_efectiva: '2026-12-10', motivo: 'QA', request_key: key, actor: @actor)
          end
        end
      end
      error = assert_raises(Contabilidad::AsientosAutomaticos::ReversorRecibo::Error) { revertir_recibo.call(SecureRandom.uuid) }
      assert_match(/nota|posterior|últim/i, error.message)
      cancelar = ->(id) { with_actor { with_open_period { Nota.anular_nota(ActionController::Parameters.new(
        id: id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')) } } }
      refute cancelar.call(ids.first).status_valid
      ids.reverse_each do |id|
        r = cancelar.call(id)
        assert r.status_valid, r.get_msgs.to_a.join(' | ')
      end
      assert_equal [6, 60, 300, 300, 17_400], [@article.reload.existencia, saldo.reload.valor_funcional,
        factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      key_reversa = SecureRandom.uuid
      reversa = revertir_recibo.call(key_reversa)
      assert_equal reversa.id, revertir_recibo.call(key_reversa).id
      assert_equal [400, 400, 23_200], [factura.reload.balance.to_d, saldo_cxc_divisa(factura), saldo_cxc_funcional(factura)]
      total = crear.call(4, 400, '2026-12-10')
      assert total.status_valid, total.get_msgs.to_a.join(' | ')
      assert_equal [10, 100, 0, 0], [@article.reload.existencia, saldo.reload.valor_funcional,
        factura.reload.balance.to_d, saldo_cxc_funcional(factura)]
    ensure
      anteriores.each { |key, value| gates.send(:remove_const, key); gates.const_set(key, value) }
      tipos_cache.each { |v| TiposNotasId.remove_instance_variable(v) if TiposNotasId.instance_variable_defined?(v) }
      travel_back
    end
  end

  test 'QA cobro FX múltiple conserva ganancias y pérdidas y revierte cada línea' do
    qa_assert_database_contable!
    gates = Contabilidad::FeatureGateMonedaExtranjera
    keys = %i[VENTAS_FX_HABILITADAS PARTIDAS_CXC_FX_HABILITADAS PARTIDAS_CXC_FACTURAS_FX_HABILITADAS
      PARTIDAS_CXC_COBROS_FX_HABILITADAS RECIBOS_FX_HABILITADOS]
    anteriores = keys.to_h { |key| [key, gates.const_get(key)] }
    begin
      keys.each { |key| gates.send(:remove_const, key); gates.const_set(key, true) }
      facturas = [58, 62].map do |tasa|
        params = venta_params(SecureRandom.uuid)
        params[:tasa_manual] = tasa.to_s
        respuesta = with_actor { with_open_period { CabeceraFactura.create_factura(params, true) } }
        assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
        solicitud = Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: params[:idempotency_key])
        CabeceraFactura.find(solicitud.record_id)
      end
      params = recibo_params(facturas.first, importe: 100)
      params[:metodos_de_pago] = [
        { forma_pago: 'Transferencia', monto: 55, divisa_id: @divisa.id, tasa_aplicada: '60', cuenta_bancaria_id: @bank_account.id },
        { forma_pago: 'Tarjeta', monto: 45, divisa_id: @divisa.id, tasa_aplicada: '61', cuenta_bancaria_id: @bank_account.id }
      ]
      params[:detalle_recibos] = facturas.zip([40, 60]).map do |f, monto|
        { cabecera_factura_id: f.id, deposito: monto, mora: 0, pago_total: false,
          modo_mora: 'personalizada', mora_aplicable: 0, balance_esperado: f.reload.balance }
      end
      params[:distribuciones_fx] = [[0, 0, 20], [0, 1, 20], [1, 0, 35], [1, 1, 25]].map do |f, t, monto|
        { cabecera_factura_id: facturas[f].id, metodo_pago_indice: t, importe_divisa: monto }
      end
      antes = [RecibosIngreso.count, CabezaAsientoContable.count, @cliente.reload.balance]
      preview = with_actor do
        with_open_period do
          Contabilidad::AsientosAutomaticos::Previsualizador.new.previsualizar_borrador_recibo(
            plantilla: PlantillaAsientoAutomatico.vigente('recibo_ingreso', Date.new(2026, 12, 11)).first,
            atributos: params.to_unsafe_h.deep_symbolize_keys, fecha: Date.new(2026, 12, 11))
        end
      end
      assert_equal antes, [RecibosIngreso.count, CabezaAsientoContable.count, @cliente.reload.balance]
      assert_equal BigDecimal('6140'), preview[:total_debito].to_d
      assert_equal BigDecimal('6140'), preview[:total_credito].to_d
      respuesta = with_actor { with_open_period { RecibosIngreso.create_update_recibo(params, true) } }
      assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
      recibo = RecibosIngreso.order(:id).last
      asiento = ContabilizacionAutomatica.find_by!(evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada').cabeza_asiento_contable
      lineas = asiento.detalles_asientos_contables
      assert_equal BigDecimal('6045'), lineas.where(rol_contable: 'banco_recibo_fx').sum(:valor_debito_decimal).to_d
      assert_equal BigDecimal('6040'), lineas.where(rol_contable: 'cuenta_por_cobrar').sum(:valor_credito_decimal).to_d
      assert_equal BigDecimal('100'), lineas.where(rol_contable: 'ganancia_realizada').sum(:valor_credito_decimal).to_d
      assert_equal BigDecimal('95'), lineas.where(rol_contable: 'perdida_realizada').sum(:valor_debito_decimal).to_d
      assert_equal 4, recibo.distribuciones_tenders_aplicaciones_divisas.count
      args = { recibo_id: recibo.id, tipo: 'by_id', fecha_efectiva: '2026-12-11', motivo: 'QA', request_key: SecureRandom.uuid, actor: @actor }
      reversa, repetida = with_actor do
        with_open_period do
          writer = Contabilidad::AsientosAutomaticos::ReversorRecibo.new
          [writer.revertir!(**args), writer.revertir!(**args)]
        end
      end
      assert_equal reversa.id, repetida.id
      lineas_reversa = reversa.cabeza_asiento_reverso.detalles_asientos_contables
      assert_equal BigDecimal('100'), lineas_reversa.where(rol_contable: 'ganancia_realizada').sum(:valor_debito_decimal).to_d
      assert_equal BigDecimal('95'), lineas_reversa.where(rol_contable: 'perdida_realizada').sum(:valor_credito_decimal).to_d
      assert_equal [BigDecimal('100'), BigDecimal('100')], facturas.map { |f| f.reload.balance.to_d }
    ensure
      anteriores.each { |key, value| gates.send(:remove_const, key); gates.const_set(key, value) }
    end
  end

  test 'QA venta local fallida conserva solicitud y reprocesa una sola vez' do
    qa_assert_database_contable!
    actor = @actor
    permiso = Permiso.find_or_create_by!(descripcion: 'factura_venta') { |p| p.nombre = 'Ventas'; p.controlador = 'CabeceraFactura'; p.mostrar_front = true }
    accion = Accion.find_or_create_by!(descripcion: 'create') { |a| a.nombre = 'Crear'; a.metodo = 'create'; a.mostrar_front = true }
    rol = actor.roles.create!(nombre: 'QA', key: "qa-#{SecureRandom.hex(5)}", descripcion: 'QA', estado: true)
    rol.roles_permisos_acciones.create!(permiso_accion: PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion))
    @tipo_venta.update_columns(serie: 'normal')
    comprobante = TipoFactura.create!(descripcion: 'Crédito fiscal QA', key: 'factura_de_credito_fiscal', referencia: '01', serie: 'normal')
    ncf = SecuenciaComprobante.create_update_ncf(ActionController::Parameters.new(action: 'create', tipo_factura_id: comprobante.id,
      secuencia: 91_000_000, referencia: '01', desde: 91_000_000, hasta: 91_000_010,
      fecha_compra: '2026-01-01', fecha_valida: '2027-12-31', estado: true, usado: false), true)
    assert ncf.status_valid, ncf.get_msgs.to_a.join(' | ')
    params = venta_params(SecureRandom.uuid)
    params.delete(:divisa_id); params.delete(:tasa_manual)
    params[:fecha_equivalente] = nil; params[:serie] = 'normal'; params[:metodos_de_pago] = []
    params[:tipo_factura_id] = comprobante.id
    plantilla = PlantillaAsientoAutomatico.find_by!(key: 'factura_venta_credito')
    plantilla.update_columns(estado: false)
    antes = [CabeceraFactura.count, CabezaAsientoContable.count]
    respuesta = with_actor { with_open_period { CabeceraFactura.create_factura(params, true) } }
    refute respuesta.status_valid
    assert_equal antes, [CabeceraFactura.count, CabezaAsientoContable.count]
    solicitud = SolicitudContablePendiente.find_by!(idempotency_key: params[:idempotency_key])
    assert_equal @moneda_funcional.id, solicitud.payload['divisa_id']
    assert solicitud.payload['fecha_equivalente'].present?
    plantilla.update_columns(estado: true)
    primera, repetida = with_actor do
      with_open_period do
        servicio = Contabilidad::SolicitudesContablesPendientes.new
        [servicio.reprocesar!(id: solicitud.id, actor: actor), servicio.reprocesar!(id: solicitud.id, actor: actor)]
      end
    end
    assert_equal primera.id, repetida.id
    assert_equal 'resuelta', solicitud.reload.estado
    assert_equal 1, ContabilizacionAutomatica.where(origen_type: 'CabeceraFactura', origen_id: primera.id, estado: 'procesada').count
    assert_equal 1, IntentoReprocesoContable.where(solicitud_contable_pendiente_id: solicitud.id, resultado: 'procesado').count
    cambiado = ActionController::Parameters.new(params.to_unsafe_h)
    cambiado[:total_factura] = '101'
    conflicto = with_actor { with_open_period { CabeceraFactura.create_factura(cambiado, true) } }
    refute conflicto.status_valid
  end

  test 'QA evento de venta local fallido reconstruye la huella y contabiliza una sola vez' do
    qa_assert_database_contable!
    @tipo_venta.update_columns(serie: 'normal')
    comprobante = TipoFactura.create!(descripcion: 'Crédito fiscal QA', key: 'factura_de_credito_fiscal', referencia: '01', serie: 'normal')
    ncf = SecuenciaComprobante.create_update_ncf(ActionController::Parameters.new(action: 'create', tipo_factura_id: comprobante.id,
      secuencia: 91_000_000, referencia: '01', desde: 91_000_000, hasta: 91_000_010,
      fecha_compra: '2026-01-01', fecha_valida: '2027-12-31', estado: true, usado: false), true)
    assert ncf.status_valid, ncf.get_msgs.to_a.join(' | ')
    params = venta_params(SecureRandom.uuid)
    params[:divisa_id] = @moneda_funcional.id; params.delete(:tasa_manual)
    params[:fecha_equivalente] = nil; params[:serie] = 'normal'; params[:metodos_de_pago] = []
    params[:tipo_factura_id] = comprobante.id
    respuesta = with_actor do
      Thread.current[:has_contabilidad] = false
      CabeceraFactura.create_factura(params, true)
    end
    assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
    factura = CabeceraFactura.find(respuesta.get_data[:id] || respuesta.get_data['id'])
    fecha = factura.fecha_equivalente.to_date
    plantilla = PlantillaAsientoAutomatico.vigente('factura_venta_credito', fecha).sole
    propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha,
      evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1,
      importes: { total: factura.total_factura, itbis: factura.itbis, descuento_valor: factura.descuento },
      contexto: { tercero: factura.cliente, entidad: factura.cliente, detalles: factura.detalle_facturas.includes(:articulo).order(:id).to_a,
        pagos: factura.metodos_de_pago.order(:id).to_a })
    evento = ContabilizacionAutomatica.create!(propuesta.slice(:idempotency_key, :evento_key, :origen_type, :origen_id,
      :revision, :fingerprint, :plantilla_key, :plantilla_version, :fecha).merge(estado: 'fallida', ultimo_error: 'QA'))
    servicio = Contabilidad::ReprocesoContabilizacion.new
    assert_nil servicio.diagnostico(evento, factura: factura)
    asientos = with_actor do
      with_open_period { 2.times.map { servicio.ejecutar!(id: evento.id, actor: @actor).id } }
    end
    assert_equal 1, asientos.uniq.size
    assert_equal 'procesada', evento.reload.estado
    assert_equal 1, IntentoReprocesoContable.where(contabilizacion_automatica_id: evento.id, resultado: 'procesado').count
  end

  test 'QA recibo local fallido conserva solicitud y reprocesa una sola vez' do
    qa_assert_database_contable!
    permiso = Permiso.find_or_create_by!(descripcion: 'recibo_ingreso') { |p| p.nombre = 'Recibos'; p.controlador = 'RecibosIngreso'; p.mostrar_front = true }
    accion = Accion.find_or_create_by!(descripcion: 'create') { |a| a.nombre = 'Crear'; a.metodo = 'create'; a.mostrar_front = true }
    rol = @actor.roles.create!(nombre: 'QA', key: "qa-#{SecureRandom.hex(5)}", descripcion: 'QA', estado: true)
    rol.roles_permisos_acciones.create!(permiso_accion: PermisoAccion.find_or_create_by!(permiso: permiso, accion: accion))
    @tipo_venta.update_columns(serie: 'normal')
    comprobante = TipoFactura.create!(descripcion: 'Crédito fiscal QA', key: 'factura_de_credito_fiscal', referencia: '01', serie: 'normal')
    ncf = SecuenciaComprobante.create_update_ncf(ActionController::Parameters.new(action: 'create', tipo_factura_id: comprobante.id,
      secuencia: 91_000_000, referencia: '01', desde: 91_000_000, hasta: 91_000_010,
      fecha_compra: '2026-01-01', fecha_valida: '2027-12-31', estado: true, usado: false), true)
    assert ncf.status_valid, ncf.get_msgs.to_a.join(' | ')
    venta = venta_params(SecureRandom.uuid)
    venta[:divisa_id] = @moneda_funcional.id; venta.delete(:tasa_manual)
    venta[:fecha_equivalente] = nil; venta[:serie] = 'normal'; venta[:metodos_de_pago] = []; venta[:tipo_factura_id] = comprobante.id
    r = with_actor { with_open_period { CabeceraFactura.create_factura(venta, true) } }
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    factura = CabeceraFactura.find(r.get_data[:id] || r.get_data['id'])
    params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      fecha_calculo: Date.current.iso8601, usa_mora: true, estado: true, bruto: 20, mora: 0, total: 20, devuelta: 0,
      forma_pago: 'Efectivo', metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 20 }],
      detalle_recibos: [{ cabecera_factura_id: factura.id, deposito: 20, mora: 0, pago_total: false,
        modo_mora: 'personalizada', mora_aplicable: 0, balance_esperado: factura.reload.balance }])
    plantilla = PlantillaAsientoAutomatico.find_by!(key: 'recibo_ingreso')
    plantilla.update_columns(estado: false)
    antes = [RecibosIngreso.count, CabezaAsientoContable.count, factura.reload.balance]
    respuesta = with_actor { with_open_period { RecibosIngreso.create_update_recibo(params, true) } }
    refute respuesta.status_valid
    assert_equal antes, [RecibosIngreso.count, CabezaAsientoContable.count, factura.reload.balance]
    solicitud = SolicitudContablePendiente.find_by!(idempotency_key: params[:idempotency_key], tipo_origen: 'recibo')
    plantilla.update_columns(estado: true)
    servicio = Contabilidad::SolicitudesRecibosPendientes.new
    primero, segundo = with_actor { with_open_period { [servicio.reprocesar!(id: solicitud.id, actor: @actor), servicio.reprocesar!(id: solicitud.id, actor: @actor)] } }
    assert_equal primero.id, segundo.id
    assert_equal 'resuelta', solicitud.reload.estado
    assert_equal 80, factura.reload.balance.to_i
    assert_equal 1, ContabilizacionAutomatica.where(origen_type: 'RecibosIngreso', origen_id: primero.id, estado: 'procesada').count
  end

  test 'QA cuadre contabiliza sobrante y faltante con reversas y rechaza fuentes cambiadas' do
    qa_assert_database_contable!
    @moneda_funcional.update_columns(code: 'DOP')
    caja = @bank_account.cuenta_contable
    plantilla = PlantillaAsientoAutomatico.find_by!(key: 'recibo_ingreso')
    plantilla.lineas_plantillas_asientos_automaticos.where(orden: 3..6).delete_all
    insert_test_row(LineaPlantillaAsientoAutomatico, plantilla_asiento_automatico_id: plantilla.id,
      orden: 7, concepto: 'Efectivo', lado: 'debito', importe_key: 'monto_pago', ambito: 'pago',
      selector_tipo: 'cuenta_forma_pago', selector_key: 'Efectivo', cuenta_contable_id: caja.id, omitir_si_cero: true)
    create_template!('cuadre_caja_diferencia', [
      ['debito', 'sobrante_caja', caja], ['credito', 'sobrante_caja', @sales_account],
      ['debito', 'faltante_caja', @fx_loss_account], ['credito', 'faltante_caja', caja]
    ].map.with_index { |(lado, importe, cuenta), i| { orden: i + 1, concepto: 'QA', lado: lado, importe_key: importe,
      ambito: 'documento', selector_tipo: 'cuenta_fija', selector_key: 'fija', cuenta_contable_id: cuenta.id, omitir_si_cero: true } }).validar_completa!
    params = venta_params(SecureRandom.uuid)
    params[:divisa_id] = @moneda_funcional.id
    params.delete(:tasa_manual)
    venta = with_actor { with_open_period { CabeceraFactura.create_factura(params, true) } }
    assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
    factura = CabeceraFactura.order(:id).last
    recibo = recibo_params(factura, importe: 40)
    recibo[:metodos_de_pago] = [{ forma_pago: 'Efectivo', monto: 40 }]
    respuesta = with_actor { with_open_period { RecibosIngreso.create_update_recibo(recibo, true) } }
    assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
    assert_equal Date.new(2026, 12, 10), factura.reload.fecha_equivalente.to_date
    fecha = Date.new(2026, 12, 11)
    assert_equal fecha, RecibosIngreso.order(:id).last.fecha_equivalente.to_date
    snapshot = CuadreCajas::SystemIncomeCalculator.call(fecha)
    assert_equal 40, snapshot[:system_income_total].to_d
    cuadre = CuadreCaja.create!(user: @actor, closing_date: fecha, fecha_equivalente: FechaOperativa.en_zona(fecha),
      status: 'submitted', closing_version: 'detailed', currency_code: 'DOP', system_income_details: snapshot,
      system_income_total: 40, physical_cash_total: 45, difference_amount: 5)
    denominacion = cuadre.denominaciones.create!(denomination_type: 'bill', divisa: @moneda_funcional,
      currency_code: 'DOP', denomination_value: 5, quantity: 9, exchange_rate: 1)
    transition = ->(status, reason = nil, date = nil) do
      with_actor { with_open_period { cuadre.reload.transition_to!(status, @actor, reason, fecha_efectiva: date) } }
    end
    pago = MetodoDePago.order(:id).last
    pago.update_columns(monto: 41)
    refute transition.call('approved').status_valid
    pago.update_columns(monto: 40)
    assert transition.call('approved').status_valid
    original = DiferenciaCuadreCaja.find_by!(clase: 'aprobacion')
    asiento = ContabilizacionAutomatica.find_by!(evento_key: 'cuadre_caja_diferencia', origen_type: 'DiferenciaCuadreCaja', origen_id: original.id).cabeza_asiento_contable
    assert_equal 5, asiento.detalles_asientos_contables.find_by!(rol_contable: 'caja_sobrante').valor_debito
    assert_raises(ActiveRecord::StatementInvalid) do
      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute("UPDATE diferencias_cuadre_caja SET motivo = 'changed' WHERE id = #{original.id}")
      end
    end
    refute transition.call('approved').status_valid
    assert transition.call('reopened', 'QA', fecha).status_valid
    opciones = Contabilidad::ConfiguracionFlujoEfectivo.new.send(:opciones_selectores_evento)
    assert opciones.any? { |o| o[:fuente] == 'DiferenciaCuadreCaja' && o[:evento] == 'reversa_cuadre_caja_diferencia' && o[:rol] == 'caja_sobrante' && o[:plantilla_key] == 'cuadre_caja_diferencia' && o[:plantilla_version] == 1 }
    assert transition.call('submitted').status_valid
    assert transition.call('approved').status_valid
    assert transition.call('reopened', 'QA', fecha).status_valid
    cuadre.reload.update!(physical_cash_total: 35, difference_amount: -5)
    denominacion.update!(quantity: 7)
    assert transition.call('submitted').status_valid
    assert transition.call('approved').status_valid
    ultimo = DiferenciaCuadreCaja.where(clase: 'aprobacion').order(:revision).last
    gl = ContabilizacionAutomatica.find_by!(evento_key: 'cuadre_caja_diferencia', origen_type: 'DiferenciaCuadreCaja', origen_id: ultimo.id).cabeza_asiento_contable.detalles_asientos_contables
    assert_equal 5, gl.find_by!(rol_contable: 'caja_faltante').valor_credito
    assert_equal 5, gl.find_by!(rol_contable: 'contrapartida_faltante').valor_debito
    refute transition.call('reopened', nil, fecha).status_valid
  end

  test 'el resolver de tasa FX consulta el modelo global de configuracion' do
    snapshot = Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.resolver!(
      divisa: @divisa, fecha: Date.new(2026, 12, 10), tasa_manual: '58'
    )

    assert_equal @fx_configuration.id, snapshot[:configuracion_moneda_extranjera_id]
    assert_equal @fx_configuration.version, snapshot[:configuracion_moneda_extranjera_version]
  end

  test 'venta FX a crédito, cobro y reversa mantienen CxC GL, subledger y saldo de cliente' do
    gates = Contabilidad::FeatureGateMonedaExtranjera
    skip 'El piloto requiere gates de venta FX y recibo/subledger CxC habilitados por QA.' unless
      gates::VENTAS_FX_HABILITADAS && gates::PARTIDAS_CXC_FACTURAS_FX_HABILITADAS &&
      gates::RECIBOS_FX_HABILITADOS && gates::PARTIDAS_CXC_COBROS_FX_HABILITADAS

    verificar_snapshot_tasa_venta_fixture!
    params = venta_params(SecureRandom.uuid)
    venta, replay = with_actor do
      with_open_period do
        [CabeceraFactura.create_factura(params, true), CabeceraFactura.create_factura(params, true)]
      end
    end
    assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
    assert replay.status_valid, replay.get_msgs.to_a.join(' | ')
    request = Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create',
      idempotency_key: params[:idempotency_key])
    invoice = CabeceraFactura.find(request.record_id)
    detail = invoice.detalle_facturas.sole
    assert_equal BigDecimal('100'), invoice.total_divisa_decimal
    assert_equal BigDecimal('5800'), invoice.total_funcional_decimal
    assert_equal BigDecimal('100'), detail.total_divisa_decimal
    assert_equal BigDecimal('5800'), detail.total_funcional_decimal
    source_line = DetalleAsientoContable.joins(cabeza_asiento_contable: :contabilizacion_automatica)
      .find_by!(contabilizaciones_automaticas: { evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: invoice.id, estado: 'procesada' }, rol_contable: 'cuenta_por_cobrar')
    source = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'factura')
    assert_equal BigDecimal('5800'), source_line.valor_debito.to_d
    assert_equal BigDecimal('0'), source_line.valor_credito.to_d
    assert_equal source_line.id, source.detalle_asiento_contable_id
    assert_equal BigDecimal('100'), source.importe_divisa
    assert_equal BigDecimal('5800'), source.importe_funcional
    assert_equal ['Cliente', @cliente.id], [source_line.tercero_type, source_line.tercero_id]
    assert_equal ['Cliente', @cliente.id], [source_line.entidad_type, source_line.entidad_id]
    assert_equal 'tasa_documento', source_line.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal BigDecimal('100'), source_line.evidencia_moneda_detalle_asiento.importe_divisa
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('5800'), saldo_gl_cxc_neto(invoice)
    assert_equal 1, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id, evento: 'factura').count
    assert_equal 1, ContabilizacionAutomatica.where(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
      origen_id: invoice.id, estado: 'procesada').count

    validacion_cxc = RecibosIngreso.send(:bloquear_facturas_recibo!,
      [{ cabecera_factura_id: invoice.id }], @cliente.id)
    assert validacion_cxc.status_valid, validacion_cxc.get_msgs.to_a.join(' | ')

    receipt_params = recibo_params(invoice, importe: 40)
    recibos_antes = RecibosIngreso.count
    partidas_antes = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    aplicaciones_antes = AplicacionReciboDivisa.count
    tenders_antes = TenderReciboDivisa.count
    distribuciones_antes = DistribucionTenderAplicacionDivisa.count
    postings_recibo_antes = ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    respuesta_fallida = nil
    balance_fallido = Response.new
    balance_fallido.add_msg('Fallo de prueba al ajustar el cliente.')
    balance_fallido.set_status(HTTP_STATUS_CODE[:conflict])
    with_actor do
      with_open_period do
        Cliente.stub(:calculate_balance_cliente, ->(*) { balance_fallido }) do
          respuesta_fallida = RecibosIngreso.create_update_recibo(receipt_params, true)
        end
      end
    end
    refute respuesta_fallida.status_valid
    assert_equal recibos_antes, RecibosIngreso.count
    assert_equal partidas_antes, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    assert_equal aplicaciones_antes, AplicacionReciboDivisa.count
    assert_equal tenders_antes, TenderReciboDivisa.count
    assert_equal distribuciones_antes, DistribucionTenderAplicacionDivisa.count
    assert_equal postings_recibo_antes, ContabilizacionAutomatica.where(evento_key: 'recibo_ingreso').count
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d

    response = with_actor do
      with_open_period { RecibosIngreso.create_update_recibo(receipt_params, true) }
    end
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    receipt = RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
    cobro = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'cobro', origen_id: receipt.id)
    application = AplicacionReciboDivisa.find_by!(recibos_ingreso_id: receipt.id)
    tender = TenderReciboDivisa.find_by!(recibos_ingreso_id: receipt.id)
    distribution = DistribucionTenderAplicacionDivisa.find_by!(recibos_ingreso_id: receipt.id)
    posting = ContabilizacionAutomatica.find_by!(evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso',
      origen_id: receipt.id, estado: 'procesada').cabeza_asiento_contable
    line_cxc = posting.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
    line_bank = posting.detalles_asientos_contables.find_by!(rol_contable: 'banco_recibo_fx')
    line_gain = posting.detalles_asientos_contables.find_by!(rol_contable: 'ganancia_realizada')
    assert_equal BigDecimal('40'), cobro.importe_divisa
    assert_equal BigDecimal('2320'), cobro.importe_funcional
    assert_equal BigDecimal('2320'), application.importe_funcional_liberado
    assert_equal BigDecimal('2400'), tender.importe_funcional
    assert_equal BigDecimal('40'), distribution.importe_tender_divisa
    assert_equal BigDecimal('2320'), line_cxc.valor_credito.to_d
    assert_equal source_line.cuenta_contable_auxiliar_id, line_cxc.cuenta_contable_auxiliar_id
    assert_equal ['Cliente', @cliente.id], [line_cxc.tercero_type, line_cxc.tercero_id]
    assert_equal ['Cliente', @cliente.id], [line_cxc.entidad_type, line_cxc.entidad_id]
    assert_equal BigDecimal('2400'), line_bank.valor_debito.to_d
    assert_equal ['CuentaBancaria', tender.cuenta_bancaria_id], [line_bank.entidad_type, line_bank.entidad_id]
    assert_equal BigDecimal('80'), line_gain.valor_credito.to_d
    assert_equal 'valor_en_libros', line_cxc.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal BigDecimal('40'), line_cxc.evidencia_moneda_detalle_asiento.importe_divisa
    assert_equal 'recibo_fx', line_bank.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal BigDecimal('60'), line_bank.evidencia_moneda_detalle_asiento.tasa_aplicada
    assert_equal BigDecimal('60'), invoice.reload.balance.to_d
    assert_nil invoice.pagada
    assert_equal BigDecimal('3480'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('60'), saldo_cxc_divisa(invoice)
    assert_equal BigDecimal('3480'), saldo_cxc_funcional(invoice)
    assert_equal BigDecimal('3480'), saldo_gl_cxc_neto(invoice)

    detalle_fx = receipt.detalle_recibos.sole
    detalle_attrs_before_reversa = detalle_fx.attributes.except('is_ultimo', 'updated_at')
    aplicacion_attrs_before_reversa = application.attributes
    tender_attrs_before_reversa = tender.attributes
    assert_not receipt.update(total: receipt.total.to_d + 1)
    assert_equal BigDecimal('40'), receipt.reload.total.to_d
    assert_not tender.update(tasa_aplicada: BigDecimal('61'))
    assert_equal tender_attrs_before_reversa, tender.reload.attributes
    assert_not detalle_fx.update(deposito: BigDecimal('41'))
    detalle_fx.reload
    assert_equal BigDecimal('40'), detalle_fx.deposito.to_d

    reversal_args = { recibo_id: receipt.id, tipo: 'by_id', fecha_efectiva: '2026-12-11',
      motivo: 'Reversa FX piloto', request_key: SecureRandom.uuid, actor: @actor }
    reversal, replay_reversal = with_actor do
      with_open_period do
        writer = Contabilidad::AsientosAutomaticos::ReversorRecibo.new
        [writer.revertir!(**reversal_args), writer.revertir!(**reversal_args)]
      end
    end
    assert_equal reversal.id, replay_reversal.id
    reversal_entry = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'reversa',
      origen_type: 'ReversionReciboIngreso', origen_id: reversal.id)
    reversal_line = reversal.cabeza_asiento_reverso.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
    reversal_bank_line = reversal.cabeza_asiento_reverso.detalles_asientos_contables.find_by!(rol_contable: 'banco_recibo_fx')
    assert_equal BigDecimal('40'), reversal_entry.importe_divisa
    assert_equal BigDecimal('2320'), reversal_entry.importe_funcional
    assert_equal BigDecimal('2320'), reversal_line.valor_debito.to_d
    assert_equal source_line.cuenta_contable_auxiliar_id, reversal_line.cuenta_contable_auxiliar_id
    assert_equal ['ReversionReciboIngreso', reversal.id], [reversal_line.origen_type, reversal_line.origen_id]
    assert_equal ['ReversionReciboIngreso', reversal.id], [reversal_bank_line.origen_type, reversal_bank_line.origen_id]
    assert_equal false, receipt.reload.estado
    assert_not receipt.update(estado: true)
    assert_equal false, receipt.reload.estado
    detalle_fx.reload
    assert_equal false, detalle_fx.is_ultimo
    assert_equal detalle_attrs_before_reversa, detalle_fx.attributes.except('is_ultimo', 'updated_at')
    assert_equal aplicacion_attrs_before_reversa, application.reload.attributes
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('100'), saldo_cxc_divisa(invoice)
    assert_equal BigDecimal('5800'), saldo_cxc_funcional(invoice)
    assert_equal BigDecimal('5800'), saldo_gl_cxc_neto(invoice)
    assert_equal 1, ReversionReciboIngreso.where(recibos_ingreso_id: receipt.id).count
    assert_equal 1, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id, evento: 'reversa').count
  end

  test 'la reversa admite pagada nil con saldo parcial y detecta drift a pagada true' do
    factura = Struct.new(:id, :balance, :pagada).new(77, BigDecimal('60'), nil)
    detalle = Struct.new(:cabecera_factura, :balance_factura, :balance_anterior_factura)
      .new(factura, BigDecimal('60'), BigDecimal('100'))
    reversor = Contabilidad::AsientosAutomaticos::ReversorRecibo.new

    reversor.send(:validar_balance_facturas!, [detalle])

    factura.pagada = true
    error = assert_raises(Contabilidad::AsientosAutomaticos::ReversorRecibo::Error) do
      reversor.send(:validar_balance_facturas!, [detalle])
    end
    assert_includes error.message, 'estado de la factura 77 cambió'
  end

  test 'venta y recibo FX se liquidan como traslado vinculado y se reversan sin repostear efectivo ni CxC' do
    gates = Contabilidad::FeatureGateMonedaExtranjera
    skip 'El piloto requiere gates de venta FX y recibo/subledger CxC habilitados por QA.' unless
      gates::VENTAS_FX_HABILITADAS && gates::PARTIDAS_CXC_FACTURAS_FX_HABILITADAS &&
      gates::RECIBOS_FX_HABILITADOS && gates::PARTIDAS_CXC_COBROS_FX_HABILITADAS

    deposit_config = publicar_config_y_plantillas_liquidacion_fx!
    deposit_config = ConfiguracionLiquidacionDeposito.find(deposit_config.id)
    linked_policy = deposit_config.origenes.find_by!(tipo_origen: 'cobro_vinculado')
    assert_equal 'captura_manual', linked_policy.fuente_tasa_fx
    assert_equal 'conservar_valor_libros', linked_policy.tratamiento_valor_origen_fx
    assert_equal @fx_gain_account.id, linked_policy.cuenta_ganancia_realizada_fx_id
    assert_equal @fx_loss_account.id, linked_policy.cuenta_perdida_realizada_fx_id
    domestic_policy = deposit_config.origenes.find_by!(tipo_origen: 'traslado_caja')
    assert_equal false, domestic_policy.habilitado?
    assert_nil domestic_policy.fuente_tasa_fx
    assert_nil domestic_policy.tratamiento_valor_origen_fx
    assert_nil domestic_policy.cuenta_ganancia_realizada_fx_id
    assert_nil domestic_policy.cuenta_perdida_realizada_fx_id
    venta_params_real = venta_params(SecureRandom.uuid)
    venta = with_actor { with_open_period { CabeceraFactura.create_factura(venta_params_real, true) } }
    assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
    invoice = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura',
      action: 'create', idempotency_key: venta_params_real[:idempotency_key]).record_id)
    response = with_actor { with_open_period { RecibosIngreso.create_update_recibo(recibo_params(invoice, importe: 40), true) } }
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    receipt = RecibosIngreso.where(cliente_id: @cliente.id).order(:id).last
    tender = TenderReciboDivisa.find_by!(recibos_ingreso_id: receipt.id)
    posting_receipt = receipt.contabilizacion_automatica_procesada.cabeza_asiento_contable
    bank_a_line = posting_receipt.detalles_asientos_contables.find_by!(rol_contable: 'banco_recibo_fx')
    assert_equal @bank_account.cuenta_contable_id, bank_a_line.cuenta_contable_auxiliar_id
    assert_equal BigDecimal('2400'), bank_a_line.valor_debito.to_d
    assert_equal 'recibo_fx', bank_a_line.evidencia_moneda_detalle_asiento.fuente_tasa

    deposito = nuevo_deposito_vinculado!
    deposito = Deposito.find(deposito.id)
    assert_equal false, deposito.es_moneda_funcional_snapshot
    assert_equal @divisa.code, deposito.divisa_codigo_snapshot
    servicio = Contabilidad::LiquidacionesDepositos.new
    consulta = servicio.consultar(deposito: deposito)
    candidato = consulta.dig(:opciones, :tenders_recibo_fx_vinculables)&.find do |item|
      item[:tender_recibo_divisa_id] == tender.id && item[:recibo_ingreso_id] == receipt.id
    end
    assert candidato, 'el tender contabilizado debe aparecer como candidato elegible'

    partidas_cxc_antes = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    tender_snapshot = tender.attributes
    cxc_divisa_antes = saldo_cxc_divisa(invoice)
    cxc_funcional_antes = saldo_cxc_funcional(invoice)
    saldo_cliente_antes = @cliente.reload.balance.to_d
    liquidacion_count_antes = LiquidacionDeposito.count
    posting_deposito_antes = ContabilizacionAutomatica.where(evento_key: 'deposito_fx_cobro_vinculado').count
    args = { deposito: deposito, fecha_liquidacion: '2026-12-11', request_key: SecureRandom.uuid,
      evidencia_bancaria: 'TRASLADO-SINTETICO-1', tasa_manual: '61',
      recibo_ingreso_id: receipt.id, tender_recibo_divisa_id: tender.id, actor: @actor }
    error_link = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
      with_actor { with_open_period { servicio.liquidar!(**args.merge(recibo_ingreso_id: receipt.id + 1)) } }
    end
    assert_includes error_link.message, 'no pertenece al recibo solicitado'
    assert_equal liquidacion_count_antes, LiquidacionDeposito.count
    assert_equal posting_deposito_antes, ContabilizacionAutomatica.where(evento_key: 'deposito_fx_cobro_vinculado').count

    same_bank_deposito = nuevo_deposito_vinculado!(cuenta_bancaria: @bank_account)
    error_mismo_banco = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
      with_actor do
        with_open_period do
          servicio.liquidar!(**args.merge(deposito: same_bank_deposito, request_key: SecureRandom.uuid))
        end
      end
    end
    assert_includes error_mismo_banco.message, 'ya contabilizó el efectivo en el banco destino'
    assert_equal liquidacion_count_antes, LiquidacionDeposito.count
    assert_equal posting_deposito_antes, ContabilizacionAutomatica.where(evento_key: 'deposito_fx_cobro_vinculado').count
    refute LiquidacionDeposito.exists?(deposito_id: same_bank_deposito.id)

    liquidacion, replay = with_actor do
      with_open_period do
        [servicio.liquidar!(**args), servicio.liquidar!(**args)]
      end
    end
    assert_equal liquidacion.id, replay.id
    assert_equal args[:evidencia_bancaria], liquidacion.reload.evidencia_bancaria
    assert_equal liquidacion_count_antes + 1, LiquidacionDeposito.count
    assert_equal posting_deposito_antes + 1, ContabilizacionAutomatica.where(evento_key: 'deposito_fx_cobro_vinculado').count
    conflict = assert_raises(Contabilidad::LiquidacionesDepositos::ErrorOperacion) do
      with_actor do
        with_open_period do
          servicio.liquidar!(**args.merge(evidencia_bancaria: 'TRASLADO-SINTETICO-DISTINTO'))
        end
      end
    end
    assert_includes conflict.message, 'solicitud distinta'
    asiento = liquidacion.cabeza_asiento_contable
    banco_b_line = asiento.detalles_asientos_contables.find_by!(rol_contable: 'banco_deposito')
    banco_a_credito = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_contrapartida_deposito')
    gain_line = asiento.detalles_asientos_contables.find_by!(rol_contable: 'ganancia_realizada')
    assert_equal @bank_b_account.cuenta_contable_id, banco_b_line.cuenta_contable_auxiliar_id
    assert_equal BigDecimal('2440'), banco_b_line.valor_debito.to_d
    assert_equal @bank_account.cuenta_contable_id, banco_a_credito.cuenta_contable_auxiliar_id
    assert_equal BigDecimal('2400'), banco_a_credito.valor_credito.to_d
    assert_equal BigDecimal('40'), gain_line.valor_credito.to_d
    evidencia_origen = banco_a_credito.evidencia_moneda_detalle_asiento
    assert_equal 'deposito_fx', evidencia_origen.fuente_tasa
    assert_equal BigDecimal('60'), evidencia_origen.tasa_aplicada.to_d
    assert_equal BigDecimal('40'), evidencia_origen.importe_divisa.to_d
    importe_funcional_origen = (evidencia_origen.importe_divisa.to_d * evidencia_origen.tasa_aplicada.to_d).round(6)
    assert_equal BigDecimal('2400'), importe_funcional_origen
    assert_equal importe_funcional_origen, banco_a_credito.valor_credito.to_d
    assert_operator importe_funcional_origen, :>, BigDecimal('0')
    assert_equal 'deposito_fx', banco_b_line.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal receipt.id, liquidacion.snapshot_monetario.with_indifferent_access[:recibo_ingreso_id]
    assert_equal tender.id, liquidacion.snapshot_monetario.with_indifferent_access[:tender_recibo_divisa_id]
    assert_equal @bank_account.id, liquidacion.snapshot_monetario.with_indifferent_access[:cuenta_bancaria_origen_id]
    snapshot_liquidacion_guardado = liquidacion.reload.snapshot_monetario.with_indifferent_access
    assert_equal tender.id, snapshot_liquidacion_guardado[:tender_recibo_divisa_id]
    assert_equal @bank_account.cuenta_contable_id, snapshot_liquidacion_guardado[:cuenta_contable_origen_id]
    refute liquidacion.update(snapshot_monetario: {})
    assert_equal snapshot_liquidacion_guardado, liquidacion.reload.snapshot_monetario.with_indifferent_access
    assert_equal 1, LiquidacionDeposito.where(tender_recibo_divisa_id: tender.id).count
    assert_equal tender_snapshot, tender.reload.attributes
    assert_equal partidas_cxc_antes, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    assert_equal cxc_divisa_antes, saldo_cxc_divisa(invoice)
    assert_equal cxc_funcional_antes, saldo_cxc_funcional(invoice)
    assert_equal saldo_cliente_antes, @cliente.reload.balance.to_d
    assert_equal BigDecimal('3480'), saldo_gl_cxc_neto(invoice)

    receipt_reversal_args = { recibo_id: receipt.id, tipo: 'by_id', fecha_efectiva: '2026-12-11',
      motivo: 'Debe esperar reversa del traslado', request_key: SecureRandom.uuid, actor: @actor }
    bloqueo_reversa_recibo = assert_raises(Contabilidad::AsientosAutomaticos::ReversorRecibo::Error) do
      with_actor { with_open_period { Contabilidad::AsientosAutomaticos::ReversorRecibo.new.revertir!(**receipt_reversal_args) } }
    end
    assert_includes bloqueo_reversa_recibo.message, 'Revierta primero la liquidación bancaria vinculada'
    assert_equal true, receipt.reload.estado

    reversa_key = SecureRandom.uuid
    reversion, replay_reversion = with_actor do
      with_open_period do
        reversal_args = { deposito: deposito, liquidacion_id: liquidacion.id, motivo: 'Reversa sintética',
          evidencia_reverso_bancario: 'TRASLADO-REVERSO-1', request_key: reversa_key, actor: @actor }
        [servicio.revertir!(**reversal_args), servicio.revertir!(**reversal_args)]
      end
    end
    assert_equal reversion.id, replay_reversion.id
    assert_equal 'TRASLADO-REVERSO-1', reversion.reload.evidencia_reverso_bancario
    snapshot_reversa_guardado = reversion.reload.snapshot_monetario.with_indifferent_access
    assert snapshot_reversa_guardado[:reversion_lineas].present?
    assert_equal 'deposito_fx', snapshot_reversa_guardado.dig(:roles, 'banco_deposito', :fuente_tasa)
    refute reversion.update(snapshot_monetario: {})
    assert_equal snapshot_reversa_guardado, reversion.reload.snapshot_monetario.with_indifferent_access
    asiento_reversa = reversion.cabeza_asiento_contable
    # La reversa invierte los lados y conserva el importe funcional de cada línea original.
    banco_destino_reverso = asiento_reversa.detalles_asientos_contables.find_by!(rol_contable: 'banco_deposito')
    banco_origen_reverso = asiento_reversa.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_contrapartida_deposito')
    ganancia_reversa = asiento_reversa.detalles_asientos_contables.find_by!(rol_contable: 'ganancia_realizada')
    assert_equal BigDecimal('0'), banco_destino_reverso.valor_debito.to_d
    assert_equal BigDecimal('2440'), banco_destino_reverso.valor_credito.to_d
    assert_equal BigDecimal('2400'), banco_origen_reverso.valor_debito.to_d
    assert_equal BigDecimal('0'), banco_origen_reverso.valor_credito.to_d
    assert_equal BigDecimal('40'), ganancia_reversa.valor_debito.to_d
    assert_equal BigDecimal('0'), ganancia_reversa.valor_credito.to_d
    assert_equal 'reversa', banco_destino_reverso.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_equal 'reversa', banco_origen_reverso.evidencia_moneda_detalle_asiento.fuente_tasa
    assert_nil ganancia_reversa.evidencia_moneda_detalle_asiento
    assert_equal partidas_cxc_antes, PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).count
    assert_equal tender_snapshot, tender.reload.attributes
    assert_equal cxc_divisa_antes, saldo_cxc_divisa(invoice)

    recibo_revertido = with_actor do
      with_open_period { Contabilidad::AsientosAutomaticos::ReversorRecibo.new.revertir!(**receipt_reversal_args.merge(request_key: SecureRandom.uuid)) }
    end
    assert recibo_revertido
    assert_equal false, receipt.reload.estado
    assert_equal BigDecimal('100'), invoice.reload.balance.to_d
    assert_equal BigDecimal('5800'), @cliente.reload.balance.to_d
    assert_equal BigDecimal('100'), saldo_cxc_divisa(invoice)
    assert_equal BigDecimal('5800'), saldo_cxc_funcional(invoice)
    assert_equal BigDecimal('5800'), saldo_gl_cxc_neto(invoice)
  end

  test 'QA liquidación tarjeta conserva puente, comisión, banco y reversa conciliada' do
    qa_assert_database_contable!
    @moneda_funcional.update_columns(code: 'DOP')
    @bank_account.update_columns(divisa_id: @moneda_funcional.id)
    @bank_account.reload
    control = @bank_account.cuenta_contable.cuenta_control
    puente = insert_test_row(CuentaContable, grupo_cuenta_id: control.grupo_cuenta_id, descripcion: 'Puente tarjeta QA',
      codigo: "PT-#{SecureRandom.hex(4)}", nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: control.id)
    grupo = insert_test_row(GrupoCuenta, descripcion: 'Gastos tarjeta QA', grupo: 6, origen: 'D', tipo: 'N', estado: true)
    control_gasto = insert_test_row(CuentaContable, grupo_cuenta_id: grupo.id, descripcion: 'Control gastos', codigo: "CG-#{SecureRandom.hex(4)}",
      nivel: 1, origen: 'D', tipo: 'N', is_control: true, estado: true)
    gasto = insert_test_row(CuentaContable, grupo_cuenta_id: grupo.id, descripcion: 'Comisión', codigo: "GC-#{SecureRandom.hex(4)}",
      nivel: 2, origen: 'D', tipo: 'N', is_control: false, estado: true, cuenta_control_id: control_gasto.id)
    plantilla = PlantillaAsientoAutomatico.find_by!(key: 'recibo_ingreso')
    plantilla.lineas_plantillas_asientos_automaticos.where(orden: 3..6).delete_all
    insert_test_row(LineaPlantillaAsientoAutomatico, plantilla_asiento_automatico_id: plantilla.id, orden: 7,
      concepto: 'Tarjeta', lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago',
      selector_key: 'Tarjeta', cuenta_contable_id: puente.id, omitir_si_cero: true)
    create_template!('liquidacion_tarjeta', [
      { orden: 1, concepto: 'Banco', lado: 'debito', importe_key: 'neto_tarjeta', ambito: 'documento', selector_tipo: 'cuenta_bancaria', selector_key: 'banco_liquidacion_tarjeta', omitir_si_cero: false },
      { orden: 2, concepto: 'Comisión', lado: 'debito', importe_key: 'comision_tarjeta', ambito: 'documento', selector_tipo: 'cuenta_fija', selector_key: 'comision_liquidacion_tarjeta', cuenta_contable_id: gasto.id, omitir_si_cero: true },
      { orden: 3, concepto: 'Puente', lado: 'credito', importe_key: 'bruto_tarjeta', ambito: 'documento', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_tarjeta_origen', omitir_si_cero: false }
    ]).validar_completa!
    with_actor do
      recibos = 2.times.map do
        venta_params_local = venta_params(SecureRandom.uuid)
        venta_params_local[:divisa_id] = @moneda_funcional.id
        venta_params_local.delete(:tasa_manual)
        venta = CabeceraFactura.create_factura(venta_params_local, true)
        assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
        factura = CabeceraFactura.order(:id).last
        params = recibo_params(factura, importe: 100)
        params[:metodos_de_pago] = [{ forma_pago: 'Tarjeta', monto: 100 }]
        recibo = RecibosIngreso.create_update_recibo(params, true)
        assert recibo.status_valid, recibo.get_msgs.to_a.join(' | ')
        RecibosIngreso.order(:id).last
      end
      servicio = Contabilidad::LiquidacionesTarjetas.new
      params = { origen_type: 'RecibosIngreso', origen_id: recibos.first.id, cuenta_bancaria_id: @bank_account.id,
        fecha_efectiva: '2026-12-12', bruto: 100, comision: 3, neto: 97, evidencia: 'Extracto QA', request_key: SecureRandom.uuid }
      liquidacion = servicio.crear!(params, actor: @actor)
      assert_equal liquidacion.id, servicio.crear!(params, actor: @actor).id
      assert_raises(Contabilidad::LiquidacionesTarjetas::Error) { servicio.crear!(params.merge(request_key: SecureRandom.uuid), actor: @actor) }
      assert_raises(Contabilidad::LiquidacionesTarjetas::Error) { servicio.crear!(params.merge(evidencia: 'Cambio'), actor: @actor) }
      assert_raises(Contabilidad::LiquidacionesTarjetas::Error) { servicio.crear!(params.merge(bruto: 99), actor: @actor) }
      gl = ContabilizacionAutomatica.find_by!(evento_key: 'liquidacion_tarjeta', origen_type: 'LiquidacionTarjeta', origen_id: liquidacion.id).cabeza_asiento_contable.detalles_asientos_contables
      assert_equal 97, gl.find_by!(rol_contable: 'banco_liquidacion_tarjeta').valor_debito
      assert_equal 3, gl.find_by!(rol_contable: 'comision_liquidacion_tarjeta').valor_debito
      assert_equal 100, gl.find_by!(rol_contable: 'cuenta_tarjeta_origen').valor_credito
      refute recibos.first.update(total: 101)
      assert_raises(ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid) { recibos.first.metodos_de_pago.first.update!(monto: 101) }
      revparams = { fecha_efectiva: '2026-12-13', motivo: 'QA', evidencia: 'Extracto reversa', request_key: SecureRandom.uuid }
      reversa = servicio.revertir!(liquidacion_id: liquidacion.id, params: revparams, actor: @actor)
      assert_equal reversa.id, servicio.revertir!(liquidacion_id: liquidacion.id, params: revparams, actor: @actor).id
      gl_reversa = ContabilizacionAutomatica.find_by!(evento_key: 'reversa_liquidacion_tarjeta', origen_type: 'ReversionLiquidacionTarjeta', origen_id: reversa.id).cabeza_asiento_contable.detalles_asientos_contables
      assert_equal 97, gl_reversa.find_by!(rol_contable: 'banco_liquidacion_tarjeta').valor_credito
      opciones = Contabilidad::ConfiguracionFlujoEfectivo.new.send(:opciones_selectores_evento)
      assert opciones.any? { |o| o[:fuente] == 'ReversionLiquidacionTarjeta' && o[:evento] == 'reversa_liquidacion_tarjeta' && o[:rol] == 'banco_liquidacion_tarjeta' && o[:plantilla_key] == 'liquidacion_tarjeta' && o[:plantilla_version] == 1 }
      segunda = servicio.crear!(params.merge(origen_id: recibos.last.id, comision: 0, neto: 100, request_key: SecureRandom.uuid), actor: @actor)
      gl0 = ContabilizacionAutomatica.find_by!(evento_key: 'liquidacion_tarjeta', origen_type: 'LiquidacionTarjeta', origen_id: segunda.id).cabeza_asiento_contable.detalles_asientos_contables
      assert_equal 2, gl0.count
      banco_linea = gl0.find_by!(rol_contable: 'banco_liquidacion_tarjeta')
      conciliador = Contabilidad::ConciliacionBancaria.new
      conc = conciliador.crear!(atributos: { cuenta_bancaria_id: @bank_account.id, fecha_desde: '2026-12-01', fecha_hasta: '2026-12-31', saldo_inicial_extracto: '0', saldo_final_extracto: '100' }, actor: @actor)
      partida = conciliador.agregar_partida!(conciliacion_id: conc[:id], atributos: { fecha: '2026-12-12', referencia: 'QA', descripcion: 'QA', monto: '100' }, actor: @actor)
      conciliador.emparejar!(conciliacion_id: conc[:id], partida_id: partida[:partida][:id], detalle_id: banco_linea.id, actor: @actor)
      assert_raises(Contabilidad::LiquidacionesTarjetas::Error) { servicio.revertir!(liquidacion_id: segunda.id, params: revparams.merge(request_key: SecureRandom.uuid), actor: @actor) }
      conciliador.desvincular!(conciliacion_id: conc[:id], partida_id: partida[:partida][:id], actor: @actor)
      assert servicio.revertir!(liquidacion_id: segunda.id, params: revparams.merge(request_key: SecureRandom.uuid), actor: @actor).persisted?
    end
  end

  test 'QA_electronica_fx resultados directos y replay' do
    preparar_nc_ecf_fx!
    begin
      %i[aceptado rechazado incierto].each do |estado|
        p = parametros_nc_ecf
        contador = { envios: 0 }
        con_dgii_aislado(estado, contador) do
          r = with_actor { with_open_period { Nota.create_nota(p) } }
          assert_operator r.get_status, :<, 500, r.get_msgs.to_a.join(' | ')
          request = Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: p[:idempotency_key])
          assert_operator request.record_id, :>, 0, r.get_msgs.to_a.join(' | ')
          nota = Nota.find(request.record_id)
          case estado
          when :aceptado
            assert r.status_valid, r.get_msgs.to_a.join(' | ')
            assert_equal 'succeeded', request.response_payload['state']
            assert_equal 90, @factura.reload.balance.to_d
            assert_equal [90, 5220], [saldo_cxc_divisa(@factura), saldo_cxc_funcional(@factura)]
            assert_equal 1, ContabilizacionAutomatica.where(origen_type: 'Nota', origen_id: nota.id, estado: 'procesada').count
          else
            refute r.status_valid
            assert_includes(estado == :rechazado ? ['failed'] : %w[submitted uncertain], request.response_payload['state'])
            assert_equal 90, @factura.reload.balance.to_d
            assert_equal 0, ContabilizacionAutomatica.where(origen_type: 'Nota', origen_id: nota.id).count
          end
          replay = with_actor { with_open_period { Nota.create_nota(p) } }
          assert_equal r.status_valid, replay.status_valid
          assert_equal 1, contador[:envios]
        end
      end
    ensure
      restaurar_gates
    end
  end

  test 'QA_electronica_fx cola reserva saldo y reconcilia sin reenviar' do
    preparar_nc_ecf_fx!
    begin
      p = parametros_nc_ecf
      contador = { envios: 0 }
      con_dgii_aislado(:incierto, contador, cola: true) do
        r = with_actor { with_open_period { Nota.create_nota(p) } }
        request = Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: p[:idempotency_key])
        assert_operator request.record_id, :>, 0, r.get_msgs.to_a.join(' | ')
        nota = Nota.find(request.record_id)
        fiscal = @snapshot_real.call(nota)
        assert_equal 'USD', fiscal[:nota_venta_fx_fiscal][:codigo]
        job = nota.dgii_send_job
        assert job, r.get_msgs.to_a.join(' | ')
        assert Contabilidad::ReservaNotaCreditoVentaFx.pendientes.exists?(id: nota.id)
        assert Contabilidad::ReservaNotaCreditoVentaFx.para_facturas?([@factura.id])
        assert_equal 100, @factura.reload.balance.to_d
        assert_equal 0, ContabilizacionAutomatica.where(origen_type: 'Nota', origen_id: nota.id).count
        cierre = Contabilidad::CierreAnual.new
        err = assert_raises(Contabilidad::CierreAnual::ErrorCierre) { cierre.send(:validar_actividad_pendiente!, PeriodoFiscal.find(@period.id)) }
        assert_match(/notas de crédito FX pendientes/, err.message)
        reval = Contabilidad::RevaluacionAuxiliaresFx.new
        err = assert_raises(Contabilidad::RevaluacionAuxiliaresFx::Error) do
          ActiveRecord::Base.transaction { reval.send(:bloquear_documentos!, Date.new(2026, 12, 31)) }
        end
        assert_match(/notas electrónicas FX pendientes/, err.message)
        detalle_periodo = DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @period.id)
        detalle_periodo.update_columns(Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { |m| m == 'diciembre' })
        cierre_mes = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: @period.id, mes: 12, accion: 'close_month', actor: @actor, motivo: 'QA')
        resultado_cierre = cierre_mes.ejecutar
        refute resultado_cierre.status_valid
        assert_match(/notas de crédito FX pendientes/, resultado_cierre.get_msgs.to_a.join(' '))
        refute with_actor { with_open_period { Nota.create_nota(parametros_nc_ecf) } }.status_valid
        refute with_actor { with_open_period { RecibosIngreso.create_update_recibo(recibo_params(@factura, importe: 10), true) } }.status_valid
        replay = with_actor { with_open_period { Nota.create_nota(p) } }
        assert_equal 0, contador[:envios], 'El worker no debe retransmitir durante la reconciliación'
        job.update!(status: 'accepted', fiscal_status: 'accepted', sequence_status: 'used', stage: 'resolved', resolved_at: Time.current,
          track_id: 'QA-TRACK')
        nota.update_columns(dgii_send_status: 'accepted', dgii_fiscal_status: 'accepted', dgii_sequence_status: 'used')
        # El worker no hereda contexto de una petición HTTP.
        user, accounting = Thread.current[:current_user], Thread.current[:has_contabilidad]
        previous = DgiiSendWorker.instance_variable_get(:@last_credit_note_reconciliation_at)
        begin
          Thread.current[:current_user] = nil
          Thread.current[:has_contabilidad] = nil
          DgiiSendWorker.remove_instance_variable(:@last_credit_note_reconciliation_at) if DgiiSendWorker.instance_variable_defined?(:@last_credit_note_reconciliation_at)
          DgiiWorkerControl.stub(:heartbeat_and_paused?, false) do
            DgiiSendWorker.stub(:recover_expired_leases_if_due!, nil) do
              DgiiSendJob.stub(:claim_next!, nil) { with_open_period { DgiiSendWorker.process_one } }
            end
          end
        ensure
          Thread.current[:current_user], Thread.current[:has_contabilidad] = user, accounting
          DgiiSendWorker.instance_variable_set(:@last_credit_note_reconciliation_at, previous)
        end
        assert_equal 'succeeded', request.reload.response_payload['state']
        assert_equal [90, 90, 5220], [@factura.reload.balance.to_d, saldo_cxc_divisa(@factura), saldo_cxc_funcional(@factura)]
        with_actor { with_open_period { Contabilidad::ReservaNotaCreditoVentaFx.reconciliar!(nota.id) } }
        assert with_actor { with_open_period { Nota.create_nota(p) } }.status_valid
        assert_equal 0, contador[:envios]
        assert_equal 1, ContabilizacionAutomatica.where(origen_type: 'Nota', origen_id: nota.id, estado: 'procesada').count
        refute Contabilidad::ReservaNotaCreditoVentaFx.pendientes.exists?(id: nota.id)
      end
    ensure
      restaurar_gates
    end
  end

  test 'QA_electronica_fx fiscal gravado exento descuento y discrepancia nominal' do
    preparar_nc_ecf_fx!
    begin
      con_dgii_aislado(:incierto, { envios: 0 }, cola: true) do
        p = parametros_nc_ecf
        with_actor { with_open_period { Nota.create_nota(p) } }
        request = Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: p[:idempotency_key])
        nota = Nota.find(request.record_id)
        aplicacion = nota.facturas_aplicadas.sole
        detalle = aplicacion.detalles_facturas_notas.sole
        origen = detalle.detalle_factura
        fiscal = Contabilidad::Fiscal::NotaVentaFx.new
        exento = fiscal.validar!(Nota.find(nota.id))
        assert_equal false, exento[:gravado]
        origen.update_columns(calcular_itbis_snapshot: true)
        nota.update_columns(total: 224.2, itbis: 34.2)
        aplicacion.update_columns(total: 224.2)
        detalle.update_columns(cantidad: 2, precio: 100, precio_real: 100, descuento: 10, descuento_real: 10,
          itbis: 34.2, itbis_real: 34.2, total: 224.2)
        gravado = fiscal.validar!(Nota.find(nota.id))
        assert_equal true, gravado[:gravado]
        assert_equal BigDecimal('11020'), BigDecimal(gravado[:base_dop])
        assert_equal BigDecimal('1983.6'), BigDecimal(gravado[:itbis_dop])
        assert_equal BigDecimal('13003.6'), BigDecimal(gravado[:total_dop])
        nota.update_columns(total: 224.19, itbis: 34.19)
        aplicacion.update_columns(total: 224.19)
        detalle.update_columns(itbis: 34.19, itbis_real: 34.19, total: 224.19)
        error = assert_raises(Contabilidad::Fiscal::NotaVentaFx::Error) { fiscal.validar!(Nota.find(nota.id)) }
        assert_match(/ITBIS/, error.message)
      end
    ensure
      restaurar_gates
    end
  end

  test 'QA_electronica_fx rechazo fiscal libera reserva sin asiento' do
    preparar_nc_ecf_fx!
    begin
      p = parametros_nc_ecf
      contador = { envios: 0 }
      con_dgii_aislado(:incierto, contador, cola: true) do
        r = with_actor { with_open_period { Nota.create_nota(p) } }
        request = Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create', idempotency_key: p[:idempotency_key])
        assert_operator request.record_id, :>, 0, r.get_msgs.to_a.join(' | ')
        nota = Nota.find(request.record_id)
        job = nota.dgii_send_job
        job.update!(status: 'rejected', fiscal_status: 'rejected', sequence_status: 'used', stage: 'resolved', resolved_at: Time.current)
        nota.update_columns(dgii_send_status: 'rejected', dgii_fiscal_status: 'rejected', dgii_sequence_status: 'used')
        with_actor { with_open_period { Contabilidad::ReservaNotaCreditoVentaFx.reconciliar!(nota.id) } }
        assert_equal 'failed', request.reload.response_payload['state']
        assert_equal 100, @factura.reload.balance.to_d
        assert_equal [100, 5800], [saldo_cxc_divisa(@factura), saldo_cxc_funcional(@factura)]
        assert_equal 0, ContabilizacionAutomatica.where(origen_type: 'Nota', origen_id: nota.id).count
        refute Contabilidad::ReservaNotaCreditoVentaFx.para_facturas?([@factura.id])
        refute with_actor { with_open_period { Nota.create_nota(p) } }.status_valid
        assert_equal 0, contador[:envios]
      end
    ensure
      restaurar_gates
    end
  end

  private

  def preparar_nc_ecf_fx!
    qa_assert_database_contable!
    @moneda_funcional.update_columns(code: 'DOP')
    @divisa.update_columns(code: 'USD')
    ConfiguracionSistema.find_or_create_by!(singleton_key: 'principal') do |row|
      row.firebase_empresa_id = 'qa-electronica-fx'
      row.has_contabilidad = true
      row.firebase_synchronized_at = Time.current
    end.update!(has_contabilidad: true)
    gates = Contabilidad::FeatureGateMonedaExtranjera
    @gate_values = %i[VENTAS_FX_HABILITADAS PARTIDAS_CXC_FX_HABILITADAS PARTIDAS_CXC_FACTURAS_FX_HABILITADAS
      PARTIDAS_CXC_COBROS_FX_HABILITADAS RECIBOS_FX_HABILITADOS].to_h { |key| [key, gates.const_get(key)] }
    @gate_values.each_key { |key| gates.send(:remove_const, key); gates.const_set(key, true) }
    %i[@credito @credito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    @tipo_nc = TipoFactura.find_by(key: 'nota_de_credito', serie: 'electronica') ||
      insert_test_row(TipoFactura, key: 'nota_de_credito', descripcion: 'Nota electrónica QA', serie: 'electronica', referencia: '34')
    insert_test_row(SecuenciaFactura, tipo_factura_id: @tipo_nc.id, secuencia: 0)
    insert_test_row(SecuenciaComprobante, tipo_factura_id: @tipo_nc.id, secuencia: 90_000_000, referencia: '34',
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    create_template!('nota_credito_venta', [
      { orden: 1, concepto: 'Ingreso', lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'ingreso_ventas', omitir_si_cero: false },
      { orden: 2, concepto: 'CxC', lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: false }
    ]).validar_completa!
    venta = with_actor { with_open_period { CabeceraFactura.create_factura(venta_params(SecureRandom.uuid), true) } }
    assert venta.status_valid, venta.get_msgs.to_a.join(' | ')
    @factura = CabeceraFactura.find(venta.get_data[:id] || venta.get_data['id'])
    @detalle = @factura.detalle_facturas.sole
    @detalle.update_columns(calcular_itbis_snapshot: false)
  end

  def parametros_nc_ecf(monto: 10, key: SecureRandom.uuid)
    ActionController::Parameters.new(idempotency_key: key, cliente_id: @cliente.id, tipo_factura_id: @tipo_nc.id,
      serie: 'electronica', fecha_equivalente: '2026-12-11', bruto: monto, itbis: 0, total: monto,
      facturas_aplicadas: [{ cabecera_factura_id: @factura.id, total: monto, detalles_facturas_notas: [{
        articulo_id: @article.id, detalle_factura_id: @detalle.id, codigo: @detalle.codigo, unidad: 'Unidad',
        cantidad: '0.1', cantidad_origin: 1, cantidad_en_unidades: '0.1', itbis: 0, itbis_real: 0,
        descuento: 0, descuento_real: 0, precio: 100, precio_real: 100, costo: 0, total: monto }] }])
  end

  def restaurar_gates
    @gate_values&.each do |key, value|
      gates = Contabilidad::FeatureGateMonedaExtranjera
      gates.send(:remove_const, key); gates.const_set(key, value)
    end
  end

  def con_dgii_aislado(resultado, contador, cola: false, &block)
    # No llamadas externas, tampoco en el worker. El envío se sustituye por una respuesta controlada.
    envio = lambda do |documento, *_args, &callback|
      contador[:envios] += 1
      job = DgiiSendJob.create_or_find_by!(document_type: 'Nota', document_id: documento.id) do |j|
        j.payload = { numero_comprobante: documento.numero_comprobante }
        j.encf = documento.numero_comprobante; j.status = 'queued'; j.sequence_status = 'reserved'
        j.customer_delivery_status = 'not_applicable'; j.drive_archive_status = 'not_required'
      end
      if [:aceptado, :rechazado].include?(resultado)
        status = resultado == :aceptado ? 'accepted' : 'rejected'
        job.update!(status: status, fiscal_status: status, sequence_status: 'used', stage: 'resolved', resolved_at: Time.current, track_id: 'QA-TRACK')
        documento.update_columns(dgii_send_status: status, dgii_fiscal_status: status, dgii_sequence_status: 'used')
      end
      r = Response.new
      case resultado
      when :aceptado
        data = { estado: 'Aceptado', trackId: 'QA-TRACK' }.with_indifferent_access
        r.set_data(data); r.add_msg('Aceptado QA')
        callback&.call(documento, {}, data, r)
      when :rechazado
        data = { estado: 'Rechazado' }.with_indifferent_access
        r.set_data(data); r.add_msg('Rechazado QA'); r.set_status(HTTP_STATUS_CODE[:conflict])
        callback&.call(documento, {}, data, r)
      when :incierto
        raise IOError, 'Respuesta fiscal perdida QA'
      end
      r
    end
    reserva = lambda do |documento, _payload|
      next [:direct, nil] unless cola
      job = DgiiSendJob.create_or_find_by!(document_type: 'Nota', document_id: documento.id) do |j|
        j.payload = { numero_comprobante: documento.numero_comprobante }
        j.encf = documento.numero_comprobante; j.status = 'queued'; j.sequence_status = 'reserved'
        j.customer_delivery_status = 'not_applicable'; j.drive_archive_status = 'not_required'
      end
      [:queued, job]
    end
    @snapshot_real = DGII_MANAGER.method(:snapshot)
    DGII_MANAGER.stub(:snapshot, ->(doc) { { numero_comprobante: doc.numero_comprobante } }) do
      DGII_MANAGER.stub(:send, envio) do
        DgiiWorkerControl.stub(:reserve_creation_job!, reserva) { block.call }
      end
    end
  end


  def qa_assert_database_contable!
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    connection = ActiveRecord::Base.connection
    database = connection.select_value('select current_database()')
    user = connection.select_value('select current_user')
    address = connection.select_value('select inet_server_addr()::text')
    raise 'Las pruebas requieren una base exclusiva de QA.' unless Rails.env.test? &&
      database.to_s.match?(/\Anovac_qa_pilot_[a-zA-Z0-9_]+\z/) && user.to_s.start_with?('qa_') &&
      ENV['NOVAC_QA_PG_ADDRESS'].present? && address == ENV['NOVAC_QA_PG_ADDRESS']
  end

  def preparar_cuentas_y_politica!
    asset_group = insert_test_row(GrupoCuenta,
      descripcion: 'Activos CxC FX test', grupo: 1, origen: 'D', tipo: 'R', estado: true)
    asset_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Control activos CxC FX', codigo: "CACX-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'D', tipo: 'R', is_control: true, estado: true)
    cxc_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Auxiliar CxC FX', codigo: "AACX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: asset_control.id)
    @cxc_config = insert_test_row(ConfiguracionEntidadCuenta,
      entidad: 'cliente', key: 'cobrar', descripcion: 'CxC FX test', cuenta_contable_id: asset_control.id,
      has_individual: true, has_comun: false)
    insert_test_row(EntidadCuentaContable,
      configuracion_entidad_cuenta_id: @cxc_config.id, origen_entidad_type: 'Cliente', origen_entidad_id: @cliente.id,
      tipo_agrupacion_contable: 'individual', cuenta_contable_id: cxc_account.id, key: 'cobrar', is_comun: false)

    nominal_group = insert_test_row(GrupoCuenta,
      descripcion: 'Nominales CxC FX test', grupo: 4, origen: 'C', tipo: TipoGrupo.nominal, estado: true)
    nominal_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Control nominal CxC FX', codigo: "NCCX-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'C', tipo: TipoGrupo.nominal, is_control: true, estado: true)
    @sales_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Ingreso venta FX', codigo: "VCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    @fx_gain_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Ganancia realizada CxC FX', codigo: "GCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    @fx_loss_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Pérdida realizada CxC FX', codigo: "PCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    bank_accounting = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Banco CxC FX', codigo: "BCX-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: asset_control.id)
    bank = insert_test_row(Banco, nombre: "Banco CxC FX #{SecureRandom.hex(3)}", estado: true)
    bank_type = insert_test_row(TipoCuentaBancaria, descripcion: 'Banco FX', estado: true)
    @bank_account = insert_test_row(CuentaBancaria,
      banco_id: bank.id, tipo_cuenta_bancaria_id: bank_type.id, divisa_id: @divisa.id,
      cuenta_contable_id: bank_accounting.id, numero_cuenta: "CXC-#{SecureRandom.hex(4)}",
      descripcion: 'Banco sintético CxC FX', estado: true)

    @fx_configuration = insert_test_row(ConfiguracionMonedaExtranjera,
      version: 930_000 + rand(6_000), vigente_desde: Date.new(2026, 1, 1), motivo: 'Fixture integración CxC FX',
      user_creacion_id: @actor.id, publicada_at: Time.current)
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: @fx_configuration.id, evento_key: 'factura_venta', fuente_tasa: 'captura_manual')
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: @fx_configuration.id, evento_key: 'recibo_ingreso',
      fuente_tasa: 'captura_manual', cuenta_ganancia_realizada_id: @fx_gain_account.id,
      cuenta_perdida_realizada_id: @fx_loss_account.id)
  end

  def preparar_plantillas!
    create_template!('factura_venta_credito', [
      { orden: 1, concepto: 'CxC cliente', lado: 'debito', importe_key: 'total', ambito: 'documento',
        selector_tipo: 'entidad_configurada', selector_entidad: 'cliente', selector_key: 'cobrar',
        configuracion_entidad_cuenta_id: @cxc_config.id, omitir_si_cero: false },
      { orden: 2, concepto: 'Ingreso de ventas', lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle',
        selector_tipo: 'cuenta_fija', selector_key: 'ventas', cuenta_contable_id: @sales_account.id, omitir_si_cero: false }
    ]).validar_completa!
    lineas_recibo = [
      { orden: 1, concepto: 'Aplicación local', lado: 'credito', importe_key: 'deposito', ambito: 'aplicacion',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: true },
      { orden: 2, concepto: 'Mora', lado: 'credito', importe_key: 'mora', ambito: 'aplicacion',
        selector_tipo: 'cuenta_fija', selector_key: 'mora', cuenta_contable_id: @sales_account.id, omitir_si_cero: true },
      { orden: 3, concepto: 'CxC en libros', lado: 'credito', importe_key: 'valor_funcional_cxc_liberado', ambito: 'aplicacion',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar_fx', omitir_si_cero: true },
      { orden: 4, concepto: 'Banco FX', lado: 'debito', importe_key: 'valor_funcional_recibido', ambito: 'pago',
        selector_tipo: 'cuenta_bancaria', selector_key: 'banco_recibo_fx', omitir_si_cero: true },
      { orden: 5, concepto: 'Ganancia realizada', lado: 'credito', importe_key: 'ganancia_perdida_realizada',
        ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'ganancia_realizada', omitir_si_cero: true },
      { orden: 6, concepto: 'Pérdida realizada', lado: 'debito', importe_key: 'ganancia_perdida_realizada',
        ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'perdida_realizada', omitir_si_cero: true }
    ]
    if name.tr('_', ' ').include?('QA recibo local fallido')
      lineas_recibo = [lineas_recibo[1]] + [
      { orden: 7, concepto: 'Efectivo QA', lado: 'debito', importe_key: 'monto_pago', ambito: 'pago',
        selector_tipo: 'cuenta_forma_pago', selector_key: 'Efectivo', cuenta_contable_id: @bank_account.cuenta_contable_id, omitir_si_cero: true },
      { orden: 8, concepto: 'CxC local QA', lado: 'credito', importe_key: 'deposito', ambito: 'aplicacion',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_cobrar', omitir_si_cero: true }
      ]
    end
    create_template!('recibo_ingreso', lineas_recibo).validar_completa!
  end

  def venta_params(request_key)
    ActionController::Parameters.new({
      idempotency_key: request_key, FACTURA_DE: @tipo_venta.id, tipo_factura_id: @tipo_venta.id,
      numero_comprobante: "TEST-VENTA-CXC-FX-#{SecureRandom.hex(3)}", tipo: 'venta', condicion: 'Crédito',
      fecha_equivalente: '2026-12-10', cliente_id: @cliente.id, divisa_id: @divisa.id, tasa_manual: '58',
      total_factura: '100', itbis: '0', descuento: '0', Bruto: '100', balance: '100',
      detalle_facturas: [{ articulo_id: @article.id, codigo: @article.codigo || 'SERV-CXC-FX', unidad: 'Unidad',
        cantidad: '1', cantidad_en_unidades: '1', total: '100', precio: '100', costo: '0',
        itbis: '0', descuento_valor: '0' }]
    })
  end

  def recibo_params(invoice, importe:)
    ActionController::Parameters.new({
      tipo_factura_id: @tipo_recibo.id, fecha_esperada_fx: Date.current.iso8601, fecha_calculo: Date.current.iso8601,
      usa_mora: true, cliente_id: @cliente.id,
      total: importe, bruto: importe, mora: 0, devuelta: 0, balance_cliente: @cliente.balance,
      estado: true, metodos_de_pago: [{ forma_pago: 'Transferencia', monto: importe,
        divisa_id: @divisa.id, tasa_aplicada: '60', cuenta_bancaria_id: @bank_account.id }],
      # El FE calcula depósito/mora con Big.js y envía ambos como number mediante toNumber().
      detalle_recibos: [{ cabecera_factura_id: invoice.id, deposito: importe, mora: 0, pago_total: false,
        modo_mora: 'personalizada', mora_aplicable: 0, balance_esperado: invoice.reload.balance }]
    })
  end

  def tipo_factura!(key, description)
    tipo = TipoFacturaManagement.get_by_key(key)
    tipo ||= insert_test_row(TipoFactura, descripcion: description, key: key)
    insert_test_row(SecuenciaFactura, tipo_factura_id: tipo.id, secuencia: 0) unless
      SecuenciaFactura.exists?(tipo_factura_id: tipo.id)
    tipo
  end

  def preparar_paquete_ncf_venta!
    referencia = '02'
    @tipo_venta.update!(referencia: referencia) unless @tipo_venta.referencia.to_s == referencia
    referencia = @tipo_venta.reload.referencia.to_s
    raise 'El fixture no pudo obtener una referencia NCF sintética válida para Venta Credito.' unless referencia.match?(/\A\d{2}\z/)

    desde = rand(90_000_000..98_000_000)
    while SecuenciaComprobante.where(tipo_factura_id: @tipo_venta.id)
        .where('hasta >= ? AND desde <= ?', desde, desde + 10).exists?
      desde = rand(90_000_000..98_000_000)
    end
    params = ActionController::Parameters.new({
      action: 'create', tipo_factura_id: @tipo_venta.id, secuencia: desde,
      referencia: referencia, desde: desde, hasta: desde + 10,
      fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31),
      estado: true, usado: false
    })
    response = SecuenciaComprobante.create_update_ncf(params, true)
    raise response.get_msgs.to_a.join(' | ') unless response.status_valid
  end

  def verificar_snapshot_tasa_venta_fixture!
    fecha = Date.new(2026, 12, 10)
    assert_instance_of Date, fecha
    assert_equal 1, Divisa.where(estado: true, is_principal: true).count

    snapshot = Contabilidad::MonedaExtranjera::TasaFacturaVenta.new.resolver!(
      divisa: @divisa, fecha: fecha, tasa_manual: '58'
    )

    assert_equal @divisa.id, snapshot[:divisa_id]
    assert_nil snapshot[:tasa_cambio_id]
    assert_equal BigDecimal('58'), snapshot[:tasa_aplicada]
    assert_equal fecha, snapshot[:tasa_fecha_aplicada]
    assert_equal 'captura_manual', snapshot[:fuente_tasa_fx]
    assert_equal @moneda_funcional.id, snapshot[:divisa_funcional_id]
    assert_equal @fx_configuration.id, snapshot[:configuracion_moneda_extranjera_id]
    assert_equal @fx_configuration.version, snapshot[:configuracion_moneda_extranjera_version]
  end

  def publicar_config_y_plantillas_liquidacion_fx!
    fecha = Date.new(2026, 12, 11)
    keys = %w[deposito_cobro_vinculado deposito_fx_cobro_vinculado]
    siguiente_plantilla = keys.filter_map { |key| PlantillaAsientoAutomatico.where(key: key).maximum(:vigente_desde) }
      .map { |date| date + 1.day }.max
    ultima = ConfiguracionLiquidacionDeposito.where.not(publicada_at: nil).order(version: :desc).first
    vigente_desde = [siguiente_plantilla, (ultima ? ultima.vigente_desde + 1.day : Date.new(2026, 1, 1))].compact.max
    raise 'No hay una vigencia de configuración anterior al día sintético del depósito.' if vigente_desde > fecha
    keys.each do |key|
      PlantillaAsientoAutomatico.where(key: key).where('vigente_desde <= ?', vigente_desde)
        .where('vigente_hasta IS NULL OR vigente_hasta >= ?', vigente_desde).each do |template|
          template.update!(vigente_hasta: vigente_desde - 1.day)
        end
    end
    crear_plantilla_deposito!('deposito_cobro_vinculado', fx: false, vigente_desde: vigente_desde)
    crear_plantilla_deposito!('deposito_fx_cobro_vinculado', fx: true, vigente_desde: vigente_desde)

    config = Contabilidad::ConfiguracionLiquidacionDeposito.new.publicar!(atributos: {
      vigente_desde: vigente_desde.iso8601, motivo: 'Fixture E2E depósito cobro vinculado FX',
      politica_fecha_reversa: 'periodo_original',
      origenes: [
        { tipo_origen: 'traslado_caja', habilitado: false, modo_contrapartida: 'cuenta_fija' },
        { tipo_origen: 'cobro_vinculado', habilitado: true, modo_contrapartida: 'cuenta_origen_vinculada',
          fuente_tasa_fx: 'captura_manual', tratamiento_valor_origen_fx: 'conservar_valor_libros',
          cuenta_ganancia_realizada_fx_id: @fx_gain_account.id,
          cuenta_perdida_realizada_fx_id: @fx_loss_account.id },
        { tipo_origen: 'otro', habilitado: false, modo_contrapartida: 'seleccion_documento' }
      ]
    }, actor: @actor)

    source_account = @bank_account.cuenta_contable
    bank_b_accounting = insert_test_row(CuentaContable,
      grupo_cuenta_id: source_account.grupo_cuenta_id, descripcion: 'Banco destino depósito FX',
      codigo: "BDFX-#{SecureRandom.hex(4)}", nivel: 3, origen: 'D', tipo: 'R', is_control: false,
      estado: true, cuenta_control_id: source_account.cuenta_control_id)
    bank = insert_test_row(Banco, nombre: "Banco destino depósito FX #{SecureRandom.hex(3)}", estado: true)
    @bank_b_account = insert_test_row(CuentaBancaria,
      banco_id: bank.id, tipo_cuenta_bancaria_id: @bank_account.tipo_cuenta_bancaria_id,
      divisa_id: @divisa.id, cuenta_contable_id: bank_b_accounting.id,
      numero_cuenta: "BDFX-#{SecureRandom.hex(4)}", descripcion: 'Banco destino sintético FX', estado: true)
    config
  end

  def crear_plantilla_deposito!(key, fx:, vigente_desde:)
    lines = [
      { orden: 1, concepto: 'Banco destino', lado: 'debito', importe_key: 'total', ambito: 'documento',
        selector_tipo: 'cuenta_bancaria', selector_key: 'banco_deposito', omitir_si_cero: false },
      { orden: 2, concepto: 'Banco origen histórico', lado: 'credito',
        importe_key: (fx ? 'valor_funcional_origen_fx' : 'total'), ambito: 'documento',
        selector_tipo: 'cuenta_origen', selector_key: 'cuenta_contrapartida_deposito', omitir_si_cero: false }
    ]
    if fx
      lines.concat([
        { orden: 3, concepto: 'Ganancia FX', lado: 'credito', importe_key: 'ganancia_perdida_realizada',
          ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'ganancia_realizada', omitir_si_cero: true },
        { orden: 4, concepto: 'Pérdida FX', lado: 'debito', importe_key: 'ganancia_perdida_realizada',
          ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'perdida_realizada', omitir_si_cero: true }
      ])
    end
    version = PlantillaAsientoAutomatico.where(key: key).maximum(:version).to_i + 1
    template = insert_test_row(PlantillaAsientoAutomatico,
      key: key, nombre: "Fixture #{key}", version: version, vigente_desde: vigente_desde,
      estado: true, publicada_at: Time.current)
    lines.each do |line|
      insert_test_row(LineaPlantillaAsientoAutomatico,
        plantilla_asiento_automatico_id: template.id, selector_entidad: nil,
        cuenta_contable_id: nil, configuracion_entidad_cuenta_id: nil, **line)
    end
    template.reload.validar_completa!
  end

  def nuevo_deposito_vinculado!(cuenta_bancaria: @bank_b_account)
    insert_test_row(Deposito,
      cuenta_bancaria_id: cuenta_bancaria.id, divisa_id: @divisa.id, user_creador_id: @actor.id,
      fecha_equivalente: Date.new(2026, 12, 11), monto: 40, tasa: 60, monto_local: 2400,
      estado: true, tipo_origen: 'cobro_vinculado', es_moneda_funcional_snapshot: false,
      divisa_codigo_snapshot: @divisa.code)
  end

  def create_template!(key, lines)
    template = insert_test_row(PlantillaAsientoAutomatico,
      key: key, nombre: "Fixture #{key} CxC FX", version: 1, vigente_desde: Date.new(2026, 1, 1),
      estado: true, publicada_at: Time.current)
    lines.each do |line|
      insert_test_row(LineaPlantillaAsientoAutomatico,
        plantilla_asiento_automatico_id: template.id, selector_entidad: nil,
        cuenta_contable_id: nil, configuracion_entidad_cuenta_id: nil, **line)
    end
    template.reload
  end

  def insert_test_row(model, attributes)
    now = Time.current
    model.insert_all!([attributes.merge(created_at: now, updated_at: now)])
    primary_key = model.primary_key
    attributes.key?(primary_key.to_sym) ? model.find_by!(primary_key => attributes.fetch(primary_key.to_sym)) : model.order(primary_key).last
  end

  def with_actor
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    Thread.current[:current_user] = @actor
    Thread.current[:has_contabilidad] = true
    yield
  ensure
    Thread.current[:current_user] = previous_user
    Thread.current[:has_contabilidad] = previous_accounting
  end

  def with_open_period(&block)
    PeriodoFiscal.stub(:with_open_period_for!, ->(_date) { @period }, &block)
  end

  def saldo_cxc_divisa(invoice)
    PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).sum do |partida|
      (partida.lado == 'debito' ? 1 : -1) * partida.importe_divisa.to_d
    end
  end

  def saldo_cxc_funcional(invoice)
    PartidaCuentaCobrarDivisa.where(cabecera_factura_id: invoice.id).sum do |partida|
      (partida.lado == 'debito' ? 1 : -1) * partida.importe_funcional.to_d
    end
  end

  def saldo_gl_cxc_neto(invoice)
    DetalleAsientoContable.where(rol_contable: 'cuenta_por_cobrar', tercero_type: 'Cliente',
      tercero_id: invoice.cliente_id, cuenta_contable_auxiliar_id: source_account_id(invoice))
      .sum { |linea| linea.valor_debito.to_d - linea.valor_credito.to_d }
  end

  def source_account_id(invoice)
    PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: invoice.id, evento: 'factura').detalle_asiento_contable.cuenta_contable_auxiliar_id
  end
end
