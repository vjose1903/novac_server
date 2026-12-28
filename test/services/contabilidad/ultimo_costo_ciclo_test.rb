require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

# Ejecutar solo con NOVAC_QA_PILOTO=true, NOVAC_TEST_ULTIMO_COSTO=1 y
# NOVAC_FALTANTES_COSTO_CERO_HABILITADOS=true
# antes de cargar Rails, en una base PostgreSQL exclusiva y descartable.
class UltimoCostoCicloQaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  setup do
    skip 'Requiere QA aislada y gates de faltantes y último costo' unless ENV['NOVAC_QA_PILOTO'] == 'true' &&
      Inventario::PoliticaFaltantes::HABILITADA && Inventario::UltimoCosto.habilitado?
    travel_to Time.zone.local(2026, 12, 10, 12)
    %i[@credito @credito_electronico].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    qa_setup
    @supplier = Suplidor.find(qa_insert(Suplidor, nombre: "Suplidor #{@token}", direccion: 'QA', estado: true, divisa_id: @local.id))
    type = qa_insert(TipoArticulo, descripcion: 'Bien QA', tipo: TipoArticuloType.venta_normal)
    @bien = Articulo.find(qa_insert(Articulo, tipo_articulo_id: type, nombre: "Bien #{@token}", codigo: "B#{@token}",
      estado: true, existencia: 0, costo_principal: 10, precio_principal: 20, medida: 'Unidad'))
    inv = qa_account(@asset, 'D', 'R', 'INV')
    cogs_group = qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true)
    cogs = qa_account(cogs_group, 'D', 'N', 'COGS')
    payable = qa_account(@liability, 'C', 'R', 'CXP')
    configs = [['articulo', 'inventario', inv, @bien], ['articulo', 'costo_ventas', cogs, @bien],
      ['suplidor', 'pagar', payable, @supplier]].to_h do |entity, key, account, source|
      cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: entity, key: key, descripcion: key,
        cuenta_contable_id: CuentaContable.find(account).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
      qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: source.class.name,
        origen_entidad_id: source.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: account, key: key, is_comun: false)
      [key, cfg]
    end
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'permitir_con_ultimo_costo',
      orden_regularizacion_faltantes: 'mas_antiguo_primero', tratamiento_faltantes_cierre: 'bloquear_cierre_con_faltantes',
      evento_salida_factura_adelantada: 'al_facturar')
    %w[factura_venta_costo_ventas factura_compra].each do |event|
      debit = event == 'factura_compra' ? 'inventario' : 'costo_ventas'
      credit = event == 'factura_compra' ? 'pagar' : 'inventario'
      qa_template(event, [[debit, 'debito'], [credit, 'credito']].map do |key, side|
        { lado: side, importe_key: key == 'pagar' ? 'total' : 'valor_funcional', ambito: key == 'pagar' ? 'documento' : 'detalle',
          selector_tipo: 'entidad_configurada', selector_entidad: key == 'pagar' ? 'suplidor' : 'articulo',
          selector_key: key, configuracion_entidad_cuenta_id: configs[key], omitir_si_cero: key != 'pagar' }
      end)
    end
    qa_template('regularizacion_faltante_compra', %w[costo_ventas_faltante inventario_compra_fuente].map.with_index do |key, i|
      { lado: i.zero? ? 'debito' : 'credito', importe_key: 'valor_funcional', ambito: 'documento',
        selector_tipo: 'cuenta_origen', selector_key: key }
    end)
    qa_template('nota_credito_venta', %w[ingreso_ventas cuenta_por_cobrar costo_ventas inventario].map do |key|
      { lado: %w[ingreso_ventas inventario].include?(key) ? 'debito' : 'credito',
        importe_key: %w[costo_ventas inventario].include?(key) ? 'valor_funcional' : 'valor_funcional',
        ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: key,
        omitir_si_cero: %w[costo_ventas inventario].include?(key) }
    end)
    @compra = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra QA', referencia: 'compra', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: @compra, secuencia: 0)
    @nota_tipo = qa_insert(TipoFactura, key: 'nota_de_credito', descripcion: 'Nota crédito QA', referencia: '03', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: @nota_tipo, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: @nota_tipo, secuencia: 90_000_000, referencia: '03',
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    transitoria=qa_account(@liability, 'C', 'R', 'TRANS')
    Inventario::ConfiguracionUltimoCosto.new.publicar!(atributos: {
      expected_version: 0, vigente_desde: Date.current.iso8601, motivo: 'QA',
      tratamiento_transitoria:'pasivo_acreedor', fuente:'ultima_entrada_wac_verificable', sin_fuente:'bloquear',
      cuenta_transitoria_id:transitoria, cuenta_costo_ventas_id:cogs, diferencias:'ajustar_costo_ventas',
      reversas:'revertir_importes_historicos', cierre:'bloquear_con_pendientes'
    }, actor:@actor)
    opening = Inventario::Apertura.new
    batch = opening.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: SecureRandom.uuid, detalles: [{
      articulo_id: @bien.id, cantidad_base: '2', costo_unitario_funcional: '10', existencia_snapshot: '0',
      articulo_updated_at_snapshot: @bien.reload.updated_at.iso8601(6) }] }, actor: @actor)
    opening.aprobar!(apertura: batch, request_key: SecureRandom.uuid, actor: @actor)
  end

  teardown do
    qa_teardown if defined?(@previous_accounting)
    %i[@credito @credito_electronico].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
    travel_back
  end

  def factura(tipo, cantidad, precio)
    total = cantidad * precio
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: tipo == 'venta' ? @tipo : @compra,
      tipo_factura_id: tipo == 'venta' ? @tipo : @compra, tipo: tipo, serie: 'normal', condicion: 'Crédito',
      fecha_equivalente: Date.current.to_s, cliente_id: tipo == 'venta' ? @cliente.id : nil,
      suplidor_id: tipo == 'compra' ? @supplier.id : nil, numero_comprobante: tipo == 'compra' ? "QA-#{@token}" : nil,
      divisa_id: @local.id, total_factura: total, itbis: 0, descuento: 0, Bruto: total, balance: total,
      detalle_facturas: [{ articulo_id: @bien.id, codigo: @bien.codigo, unidad: 'Unidad', cantidad: cantidad,
        cantidad_en_unidades: cantidad, total: total, precio: precio, costo: tipo == 'compra' ? precio : 10, itbis: 0, calcular_itbis: false, descuento_valor: 0 }])
    result = CabeceraFactura.create_factura(p, true, encolar_fallo: false)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create',
      idempotency_key: p[:idempotency_key]).record_id)
  end

  test 'venta parcial, compra, nota y reversas conservan WAC y mayor' do
    venta = factura('venta', 5, 20)
    faltante = FaltanteInventarioValorizado.find_by!(origen: venta, tipo: 'faltante')
    assert_equal [2, 3], [faltante.cantidad_wac_cubierta_base.to_i, faltante.cantidad_faltante_base.to_i]
    provisional=EvidenciaUltimoCosto.find_by!(faltante_inventario_valorizado: faltante,tipo:'provisional')
    assert_equal 30, provisional.provisional_snapshot.to_i
    assert_equal provisional.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.provisional!(faltante:faltante,actor:@actor).id }
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte:Date.current) }
    end
    compra = factura('compra', 3, 12)
    regularizacion = AsignacionRegularizacionFaltante.find_by!(faltante_inventario_valorizado: faltante, tipo: 'regularizacion')
    assert_equal [3, 36], [regularizacion.cantidad_base.to_i, regularizacion.valor_funcional_contable_snapshot.to_i]
    assert_equal 0, @bien.reload.existencia.to_i
    assert_equal [0, 0], [SaldoInventarioValorizado.find(@bien.id).cantidad_base.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i]
    evidencia=EvidenciaUltimoCosto.find_by!(asignacion_regularizacion_faltante:regularizacion,tipo:'regularizacion')
    assert_equal [30,36],[evidencia.provisional_snapshot.to_i,evidencia.real_snapshot.to_i]
    assert_equal evidencia.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.regularizar!(asignacion:regularizacion,actor:@actor).id }
    assert_equal 36, qa_gl('regularizacion_faltante_compra', regularizacion.movimiento_wac).sum(:valor_debito_decimal)

    detalle = DetalleFactura.find_by!(cabecera_factura_id: venta.id)
    params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @nota_tipo, serie: 'normal', fecha_equivalente: Date.current.to_s, bruto: 60, itbis: 0, total: 60,
      facturas_aplicadas: [{ cabecera_factura_id: venta.id, total: 60, detalles_facturas_notas: [{
        articulo_id: @bien.id, detalle_factura_id: detalle.id, codigo: @bien.codigo, unidad: 'Unidad', cantidad: 3,
        cantidad_origin: 5, cantidad_en_unidades: 3, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0,
        precio: 20, precio_real: 20, costo: 12, total: 60 }] }],
      asignaciones_faltantes: { detalle.id.to_s => [{ segmento: 'regularizado', cantidad_base: '3',
        asignacion_regularizacion_faltante_id: regularizacion.id }] })
    response = Nota.create_nota(params)
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    nota = Nota.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create',
      idempotency_key: params[:idempotency_key]).record_id)
    assert_equal [3, 36, 40], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    assert Nota.create_nota(params).status_valid
    assert_equal 1, AsignacionFaltanteNotaCredito.where(nota_id: nota.id, tipo: 'asignacion').count
    assert_equal 1,EvidenciaUltimoCosto.where(faltante_inventario_valorizado:faltante,tipo:'regularizacion').count
    blocked = CabeceraFactura.delete_documento_idempotente(id: compra.id, idempotency_key: SecureRandom.uuid)
    refute blocked.status_valid
    assert_equal [3, 36, 40], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    assert_equal 0, AsignacionRegularizacionFaltante.where(reversa_de_id: regularizacion.id).count
    cancel = { id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA' }
    result = Nota.anular_nota(cancel)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    assert Nota.anular_nota(cancel).status_valid
    assert_equal [0, 0, 100], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    cancel_buy = { id: compra.id, idempotency_key: SecureRandom.uuid }
    result = CabeceraFactura.delete_documento_idempotente(cancel_buy)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    assert CabeceraFactura.delete_documento_idempotente(cancel_buy).status_valid
    assert_equal 1, AsignacionRegularizacionFaltante.where(reversa_de_id: regularizacion.id).count
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte: Date.current) }
    end
  end
  test 'compra costo 8 conserva provisión y reversas' do
    venta = factura('venta', 5, 20)
    faltante = FaltanteInventarioValorizado.find_by!(origen: venta, tipo: 'faltante')
    assert_equal [2, 3], [faltante.cantidad_wac_cubierta_base.to_i, faltante.cantidad_faltante_base.to_i]
    provisional=EvidenciaUltimoCosto.find_by!(faltante_inventario_valorizado: faltante,tipo:'provisional')
    assert_equal 30, provisional.provisional_snapshot.to_i
    assert_equal provisional.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.provisional!(faltante:faltante,actor:@actor).id }
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte:Date.current) }
    end
    compra = factura('compra', 3, 8)
    regularizacion = AsignacionRegularizacionFaltante.find_by!(faltante_inventario_valorizado: faltante, tipo: 'regularizacion')
    assert_equal [3, 24], [regularizacion.cantidad_base.to_i, regularizacion.valor_funcional_contable_snapshot.to_i]
    assert_equal 0, @bien.reload.existencia.to_i
    assert_equal [0, 0], [SaldoInventarioValorizado.find(@bien.id).cantidad_base.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i]
    evidencia=EvidenciaUltimoCosto.find_by!(asignacion_regularizacion_faltante:regularizacion,tipo:'regularizacion')
    assert_equal [30,24],[evidencia.provisional_snapshot.to_i,evidencia.real_snapshot.to_i]
    assert_equal evidencia.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.regularizar!(asignacion:regularizacion,actor:@actor).id }
    assert_equal 24, qa_gl('regularizacion_faltante_compra', regularizacion.movimiento_wac).sum(:valor_debito_decimal)

    detalle = DetalleFactura.find_by!(cabecera_factura_id: venta.id)
    params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @nota_tipo, serie: 'normal', fecha_equivalente: Date.current.to_s, bruto: 60, itbis: 0, total: 60,
      facturas_aplicadas: [{ cabecera_factura_id: venta.id, total: 60, detalles_facturas_notas: [{
        articulo_id: @bien.id, detalle_factura_id: detalle.id, codigo: @bien.codigo, unidad: 'Unidad', cantidad: 3,
        cantidad_origin: 5, cantidad_en_unidades: 3, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0,
        precio: 20, precio_real: 20, costo: 8, total: 60 }] }],
      asignaciones_faltantes: { detalle.id.to_s => [{ segmento: 'regularizado', cantidad_base: '3',
        asignacion_regularizacion_faltante_id: regularizacion.id }] })
    response = Nota.create_nota(params)
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    nota = Nota.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create',
      idempotency_key: params[:idempotency_key]).record_id)
    assert_equal [3, 24, 40], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    assert Nota.create_nota(params).status_valid
    assert_equal 1, AsignacionFaltanteNotaCredito.where(nota_id: nota.id, tipo: 'asignacion').count
    assert_equal 1,EvidenciaUltimoCosto.where(faltante_inventario_valorizado:faltante,tipo:'regularizacion').count
    blocked = CabeceraFactura.delete_documento_idempotente(id: compra.id, idempotency_key: SecureRandom.uuid)
    refute blocked.status_valid
    assert_equal [3, 24, 40], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    assert_equal 0, AsignacionRegularizacionFaltante.where(reversa_de_id: regularizacion.id).count
    cancel = { id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA' }
    result = Nota.anular_nota(cancel)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    assert Nota.anular_nota(cancel).status_valid
    assert_equal [0, 0, 100], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    cancel_buy = { id: compra.id, idempotency_key: SecureRandom.uuid }
    result = CabeceraFactura.delete_documento_idempotente(cancel_buy)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    assert CabeceraFactura.delete_documento_idempotente(cancel_buy).status_valid
    assert_equal 1, AsignacionRegularizacionFaltante.where(reversa_de_id: regularizacion.id).count
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte: Date.current) }
    end
  end
  test 'compra costo 10 conserva provisión y reversas' do
    venta = factura('venta', 5, 20)
    faltante = FaltanteInventarioValorizado.find_by!(origen: venta, tipo: 'faltante')
    assert_equal [2, 3], [faltante.cantidad_wac_cubierta_base.to_i, faltante.cantidad_faltante_base.to_i]
    provisional=EvidenciaUltimoCosto.find_by!(faltante_inventario_valorizado: faltante,tipo:'provisional')
    assert_equal 30, provisional.provisional_snapshot.to_i
    assert_equal provisional.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.provisional!(faltante:faltante,actor:@actor).id }
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte:Date.current) }
    end
    compra = factura('compra', 3, 10)
    regularizacion = AsignacionRegularizacionFaltante.find_by!(faltante_inventario_valorizado: faltante, tipo: 'regularizacion')
    assert_equal [3, 30], [regularizacion.cantidad_base.to_i, regularizacion.valor_funcional_contable_snapshot.to_i]
    assert_equal 0, @bien.reload.existencia.to_i
    assert_equal [0, 0], [SaldoInventarioValorizado.find(@bien.id).cantidad_base.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i]
    evidencia=EvidenciaUltimoCosto.find_by!(asignacion_regularizacion_faltante:regularizacion,tipo:'regularizacion')
    assert_equal [30,30],[evidencia.provisional_snapshot.to_i,evidencia.real_snapshot.to_i]
    assert_equal evidencia.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.regularizar!(asignacion:regularizacion,actor:@actor).id }
    assert_equal 30, qa_gl('regularizacion_faltante_compra', regularizacion.movimiento_wac).sum(:valor_debito_decimal)

    detalle = DetalleFactura.find_by!(cabecera_factura_id: venta.id)
    params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @nota_tipo, serie: 'normal', fecha_equivalente: Date.current.to_s, bruto: 60, itbis: 0, total: 60,
      facturas_aplicadas: [{ cabecera_factura_id: venta.id, total: 60, detalles_facturas_notas: [{
        articulo_id: @bien.id, detalle_factura_id: detalle.id, codigo: @bien.codigo, unidad: 'Unidad', cantidad: 3,
        cantidad_origin: 5, cantidad_en_unidades: 3, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0,
        precio: 20, precio_real: 20, costo: 10, total: 60 }] }],
      asignaciones_faltantes: { detalle.id.to_s => [{ segmento: 'regularizado', cantidad_base: '3',
        asignacion_regularizacion_faltante_id: regularizacion.id }] })
    response = Nota.create_nota(params)
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    nota = Nota.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create',
      idempotency_key: params[:idempotency_key]).record_id)
    assert_equal [3, 30, 40], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    assert Nota.create_nota(params).status_valid
    assert_equal 1, AsignacionFaltanteNotaCredito.where(nota_id: nota.id, tipo: 'asignacion').count
    assert_equal 1,EvidenciaUltimoCosto.where(faltante_inventario_valorizado:faltante,tipo:'regularizacion').count
    blocked = CabeceraFactura.delete_documento_idempotente(id: compra.id, idempotency_key: SecureRandom.uuid)
    refute blocked.status_valid
    assert_equal [3, 30, 40], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    assert_equal 0, AsignacionRegularizacionFaltante.where(reversa_de_id: regularizacion.id).count
    cancel = { id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA' }
    result = Nota.anular_nota(cancel)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    assert Nota.anular_nota(cancel).status_valid
    assert_equal [0, 0, 100], [@bien.reload.existencia.to_i, SaldoInventarioValorizado.find(@bien.id).valor_funcional.to_i, venta.reload.balance.to_i]
    cancel_buy = { id: compra.id, idempotency_key: SecureRandom.uuid }
    result = CabeceraFactura.delete_documento_idempotente(cancel_buy)
    assert result.status_valid, result.get_msgs.to_a.join(' | ')
    assert CabeceraFactura.delete_documento_idempotente(cancel_buy).status_valid
    assert_equal 1, AsignacionRegularizacionFaltante.where(reversa_de_id: regularizacion.id).count
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte: Date.current) }
    end
  end
  test 'nota pendiente y reversa compensan la provisión' do
    venta = factura('venta', 5, 20)
    faltante = FaltanteInventarioValorizado.find_by!(origen: venta, tipo: 'faltante')
    assert_equal [2, 3], [faltante.cantidad_wac_cubierta_base.to_i, faltante.cantidad_faltante_base.to_i]
    provisional=EvidenciaUltimoCosto.find_by!(faltante_inventario_valorizado: faltante,tipo:'provisional')
    assert_equal 30, provisional.provisional_snapshot.to_i
    assert_equal provisional.id, ActiveRecord::Base.transaction { Inventario::UltimoCosto.provisional!(faltante:faltante,actor:@actor).id }
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte:Date.current) }
    end
    detalle = DetalleFactura.find_by!(cabecera_factura_id: venta.id)
    params = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @nota_tipo, serie: 'normal', fecha_equivalente: Date.current.to_s, bruto: 60, itbis: 0, total: 60,
      facturas_aplicadas: [{ cabecera_factura_id: venta.id, total: 60, detalles_facturas_notas: [{
        articulo_id: @bien.id, detalle_factura_id: detalle.id, codigo: @bien.codigo, unidad: 'Unidad', cantidad: 3,
        cantidad_origin: 5, cantidad_en_unidades: 3, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0,
        precio: 20, precio_real: 20, costo: 12, total: 60 }] }],
      asignaciones_faltantes: { detalle.id.to_s => [{ segmento: 'pendiente_no_entregado', cantidad_base: '3',
        asignacion_regularizacion_faltante_id: nil }] })
    response = Nota.create_nota(params)
    assert response.status_valid, response.get_msgs.to_a.join(' | ')
    nota = Nota.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'nota', action: 'create',
      idempotency_key: params[:idempotency_key]).record_id)
    assert_equal 40, venta.reload.balance.to_i
    ev=EvidenciaUltimoCosto.find_by!(tipo:'nota_pendiente',faltante_inventario_valorizado: faltante)
    assert_equal 30,ev.provisional_snapshot.to_i
    cancel={id:nota.id,idempotency_key:SecureRandom.uuid,motivo_anulacion:'QA'}
    result=Nota.anular_nota(cancel)
    assert result.status_valid,result.get_msgs.to_a.join(' | ')
    assert Nota.anular_nota(cancel).status_valid
    assert_equal 100,venta.reload.balance.to_i
    assert_equal 1,EvidenciaUltimoCosto.where(reversa_de_id:ev.id).count
    assert_raises(Inventario::ControlCierreFaltantes::Error) do
      ActiveRecord::Base.transaction { Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte: Date.current) }
    end
  end

  test 'fuente ausente, cuenta modificada y cierre conciliado' do
    motor=Inventario::UltimoCosto
    assert_raises(Inventario::UltimoCosto::Error) do
      ActiveRecord::Base.transaction { motor.fuente!(articulo: Struct.new(:id).new(-1), fecha:Date.current) }
    end
    venta=factura('venta',5,20)
    faltante=FaltanteInventarioValorizado.find_by!(origen:venta,tipo:'faltante')
    compra=factura('compra',3,12)
    evidencia=EvidenciaUltimoCosto.find_by!(faltante_inventario_valorizado:faltante,tipo:'provisional')
    assert motor.verificar_evidencia!(evidencia)
    assert_raises(ActiveRecord::StatementInvalid) do
      EvidenciaUltimoCosto.transaction(requires_new:true) { evidencia.update_column(:real_snapshot, 1) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      EvidenciaUltimoCosto.transaction(requires_new:true) { EvidenciaUltimoCosto.where(id:evidencia.id).delete_all }
    end
    anterior=ENV.delete('NOVAC_TEST_ULTIMO_COSTO')
    begin
      refute motor.habilitado?
      assert_raises(Inventario::UltimoCosto::Error) do
        ActiveRecord::Base.transaction { motor.provisional!(faltante:faltante,actor:@actor) }
      end
    ensure
      ENV['NOVAC_TEST_ULTIMO_COSTO']=anterior if anterior
    end
    ActiveRecord::Base.transaction { assert_equal [], Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte:Date.current) }
    cuenta=evidencia.politica_ultimo_costo.cuenta_transitoria
    cuenta.update_column(:codigo, "CAMBIO-#{SecureRandom.hex(4)}")
    assert_raises(Inventario::UltimoCosto::Error) { motor.politica!(fecha:Date.current) }
  end

end
