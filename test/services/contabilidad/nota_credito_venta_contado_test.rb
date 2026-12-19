require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class NotaCreditoVentaContadoTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []

  setup do
    travel_to Time.zone.local(2026, 12, 10, 12)
    limpiar_cache_tipos_nota
    qa_setup
    @efectivo = qa_account(@asset, 'D', 'R', 'EF')
    @pasivo = qa_account(@liability, 'C', 'R', 'SF')
    @tipo_contado = tipo_documento('venta_contado', '01')
    @tipo_nota = tipo_documento('nota_de_credito', '04')
    qa_template('factura_venta_contado', [
      { lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'ventas', cuenta_contable_id: @ventas },
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Efectivo', cuenta_contable_id: @efectivo, omitir_si_cero: true }
    ])
    @plantillas = Contabilidad::PlantillasAsientosAutomaticos.new
    @borrador = @plantillas.crear!(atributos: { key: 'nota_credito_venta_contado', nombre: 'NC contado QA', version: 1,
      vigente_desde: Date.new(2026, 1, 1) }, lineas: [
      { orden: 1, concepto: 'Ingreso', lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'ingreso_ventas', omitir_si_cero: false },
      { orden: 2, concepto: 'Saldo', lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'cuenta_fija', selector_key: 'saldo_favor_cliente', cuenta_contable_id: @pasivo, omitir_si_cero: false }
    ])
    @plantillas.publicar!(plantilla: @borrador)
    qa_template('aplicacion_anticipo_cliente', %w[anticipo_cliente cuenta_por_cobrar].map.with_index do |rol, i|
      { lado: i.zero? ? 'debito' : 'credito', importe_key: 'monto_anticipo', ambito: 'documento', selector_tipo: 'cuenta_origen',
        selector_key: i.zero? ? 'anticipo_cliente_historico' : 'cuenta_por_cobrar' }
    end)
    @anticipos = Contabilidad::Anticipos.new
  end

  teardown do
    qa_teardown if defined?(@previous_accounting)
    limpiar_cache_tipos_nota
    travel_back
  end

  test 'nota contado crea pasivo histórico sin devolver efectivo y se aplica y revierte en orden' do
    factura = venta_contado
    params = nota_params(factura)
    nota = crear_nota(params)
    assert_equal nota.id, crear_nota(params).id
    saldo = AnticipoContable.find_by!(nota_credito_id: nota.id)
    assert_equal [25.to_d, @pasivo, nil], [saldo.monto, saldo.cuenta_contable_anticipo_id, saldo.cuenta_contable_efectivo_id]
    gl = qa_gl('nota_credito_venta_contado', nota)
    assert_equal @ventas, gl.find_by!(rol_contable: 'ingreso_ventas').cuenta_contable_auxiliar_id
    assert_equal [@pasivo, 25.to_d], [gl.find_by!(rol_contable: 'saldo_favor_cliente').cuenta_contable_auxiliar_id,
      gl.find_by!(rol_contable: 'saldo_favor_cliente').valor_credito_decimal]
    assert_equal [25, 25], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)]
    assert_equal 0, @cliente.reload.balance.to_d

    # La cuenta vigente cambia; la aplicación debe debitar el pasivo de la nota histórica.
    nuevo = qa_account(@liability, 'C', 'R', 'SFN')
    credito = qa_venta
    aplicacion_params = { cabecera_factura_id: credito.id, fecha_efectiva: '2026-12-10', monto: 10,
      evidencia: 'QA aplicación', request_key: SecureRandom.uuid }
    aplicacion = @anticipos.aplicar!(saldo.id, aplicacion_params, actor: @actor)
    assert_equal aplicacion.id, @anticipos.aplicar!(saldo.id, aplicacion_params, actor: @actor).id
    assert_raises(Contabilidad::Anticipos::Error) { @anticipos.aplicar!(saldo.id, aplicacion_params.merge(monto: 11), actor: @actor) }
    assert_equal [15, 90, 90], [saldo.saldo, credito.reload.balance.to_d, @cliente.reload.balance.to_d]
    gl_aplicacion = qa_gl('aplicacion_anticipo_cliente', aplicacion)
    assert_equal @pasivo, gl_aplicacion.find_by!(rol_contable: 'anticipo_cliente').cuenta_contable_auxiliar_id
    refute_equal nuevo, gl_aplicacion.find_by!(rol_contable: 'anticipo_cliente').cuenta_contable_auxiliar_id
    cancel = ActionController::Parameters.new(id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')
    refute Nota.anular_nota(cancel).status_valid
    assert_raises(Contabilidad::Anticipos::Error) do
      @anticipos.devolver!(saldo.id, { fecha_efectiva: '2026-12-10', monto: 1, evidencia: 'QA', request_key: SecureRandom.uuid }, actor: @actor)
    end
    revertir = { clase: 'aplicacion', movimiento_id: aplicacion.id, fecha_efectiva: '2026-12-10', motivo: 'QA',
      evidencia: 'QA reversa', request_key: SecureRandom.uuid }
    reversa = @anticipos.revertir!(saldo.id, revertir, actor: @actor)
    assert_equal reversa.id, @anticipos.revertir!(saldo.id, revertir, actor: @actor).id
    assert_equal [25, 100, 100], [saldo.saldo, credito.reload.balance.to_d, @cliente.reload.balance.to_d]
    resultado = Nota.anular_nota(cancel)
    assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    assert_equal 0, saldo.saldo
    assert_equal [25, 25], [qa_gl('nota_credito_venta_contado_reversion', nota).sum(:valor_debito_decimal),
      qa_gl('nota_credito_venta_contado_reversion', nota).sum(:valor_credito_decimal)]
    assert Nota.anular_nota(cancel).status_valid
    assert_equal 1, AnticipoContable.where(nota_credito_id: nota.id).count
  end

  test 'devolución física de contado conserva costo y pasivo y revierte sin duplicar inventario' do
    tipo = qa_insert(TipoArticulo, descripcion: 'Inventariable QA', tipo: TipoArticuloType.venta_normal)
    @article.update_columns(tipo_articulo_id: tipo, existencia: 0, costo_principal: 10, precio_principal: 100)
    gasto = qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true)
    inventario = qa_account(@asset, 'D', 'R', 'INV')
    costo = qa_account(gasto, 'D', 'N', 'COGS')
    cfgs = { 'inventario' => inventario, 'costo_ventas' => costo }.to_h do |key, cuenta|
      cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: key, descripcion: key,
        cuenta_contable_id: CuentaContable.find(cuenta).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
      qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Articulo',
        origen_entidad_id: @article.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta, key: key, is_comun: false)
      [key, cfg]
    end
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
      orden_regularizacion_faltantes: 'mas_antiguo_primero', tratamiento_faltantes_cierre: 'arrastrar_faltantes_abiertos',
      evento_salida_factura_adelantada: 'al_facturar')
    qa_template('factura_venta_costo_ventas', %w[costo_ventas inventario].map.with_index do |key, i|
      { lado: i.zero? ? 'debito' : 'credito', importe_key: 'valor_funcional', ambito: 'detalle',
        selector_tipo: 'entidad_configurada', selector_entidad: 'articulo', selector_key: key, configuracion_entidad_cuenta_id: cfgs[key] }
    end)
    version = @plantillas.crear!(atributos: { key: 'nota_credito_venta_contado', nombre: 'NC físico QA', version: 2,
      vigente_desde: Date.new(2026, 12, 1) }, lineas: [
      { orden: 1, concepto: 'Ingreso', lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'ingreso_ventas', omitir_si_cero: false },
      { orden: 2, concepto: 'Saldo', lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'cuenta_fija', selector_key: 'saldo_favor_cliente', cuenta_contable_id: @pasivo, omitir_si_cero: false },
      { orden: 3, concepto: 'Inventario', lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'inventario', omitir_si_cero: true },
      { orden: 4, concepto: 'Costo', lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'costo_ventas', omitir_si_cero: true }
    ])
    @plantillas.publicar!(plantilla: version)
    apertura = Inventario::Apertura.new
    a = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: 'apertura', detalles: [{
      articulo_id: @article.id, cantidad_base: '5', costo_unitario_funcional: '10', existencia_snapshot: '0',
      articulo_updated_at_snapshot: @article.reload.updated_at.iso8601(6) }] }, actor: @actor)
    apertura.aprobar!(apertura: a, request_key: 'aprobar', actor: @actor)
    factura = venta_contado
    assert_equal [4, 40], [@article.reload.existencia, SaldoInventarioValorizado.find(@article.id).valor_funcional]
    params = nota_params(factura)
    params[:bruto] = params[:total] = 100
    detalle = params[:facturas_aplicadas][0][:detalles_facturas_notas][0]
    params[:facturas_aplicadas][0][:total] = 100
    detalle.merge!(cantidad: 1, cantidad_en_unidades: 1, precio: 100, precio_real: 100, costo: 10, total: 100)
    nota = crear_nota(params)
    assert_equal nota.id, crear_nota(params).id
    assert_equal [5, 50], [@article.reload.existencia, SaldoInventarioValorizado.find(@article.id).valor_funcional]
    gl = qa_gl('nota_credito_venta_contado', nota)
    assert_equal [inventario, costo, @pasivo], %w[inventario costo_ventas saldo_favor_cliente].map { |rol| gl.find_by!(rol_contable: rol).cuenta_contable_auxiliar_id }
    assert_equal [110, 110], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)]
    cancel = ActionController::Parameters.new(id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')
    r = Nota.anular_nota(cancel)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    assert_equal [4, 40], [@article.reload.existencia, SaldoInventarioValorizado.find(@article.id).valor_funcional]
    assert_equal 0, AnticipoContable.find_by!(nota_credito_id: nota.id).saldo
    assert Nota.anular_nota(cancel).status_valid
    assert_equal [4, 40], [@article.reload.existencia, SaldoInventarioValorizado.find(@article.id).valor_funcional]
  end

  private

  def limpiar_cache_tipos_nota
    %i[@credito @credito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
  end

  def tipo_documento(key, referencia)
    tipo = qa_insert(TipoFactura, key: key, descripcion: key, referencia: referencia, serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: tipo, secuencia: 90_000_000, referencia: referencia,
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    tipo
  end

  def venta_contado
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @tipo_contado, tipo_factura_id: @tipo_contado,
      tipo: 'venta', condicion: 'Contado', serie: 'normal', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id, divisa_id: @local.id,
      total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 0, metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 100 }],
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0 }])
    r = CabeceraFactura.create_factura(p, true)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create', idempotency_key: p[:idempotency_key]).record_id)
  end

  def nota_params(factura)
    detalle = factura.detalle_facturas.sole
    ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id, tipo_factura_id: @tipo_nota,
      serie: 'normal', fecha_equivalente: '2026-12-10', bruto: 25, itbis: 0, total: 25,
      facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 25, detalles_facturas_notas: [{ articulo_id: @article.id,
        detalle_factura_id: detalle.id, codigo: detalle.codigo, unidad: 'Unidad', cantidad: 0, cantidad_origin: detalle.cantidad,
        cantidad_en_unidades: 0, itbis: 0, itbis_real: 0, descuento: 0, descuento_real: 0, precio: 25, precio_real: 25, costo: 0, total: 25 }] }])
  end

  def crear_nota(params)
    r = Nota.create_nota(params)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    Nota.find(r.get_data[:id] || r.get_data['id'])
  end
end
