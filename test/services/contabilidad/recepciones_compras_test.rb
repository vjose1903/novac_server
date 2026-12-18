require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class RecepcionesComprasTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'recepción, factura y reversas conservan inventario y cuenta transitoria histórica' do
    preparar_recepcion
    servicio = Inventario::RecepcionesCompra.new
    datos = { suplidor_id: @suplidor.id, fecha_efectiva: Date.current.to_s, motivo: 'QA recepción',
      request_key: SecureRandom.uuid, detalles: [{ articulo_id: @bien.id, cantidad_base: '10', costo_unitario_funcional: '12' }] }
    recepcion = servicio.crear!(atributos: datos, actor: @actor)
    assert_equal recepcion.id, servicio.crear!(atributos: datos, actor: @actor).id
    assert_raises(Inventario::RecepcionesCompra::Error) do
      servicio.crear!(atributos: datos.merge(motivo: 'Otra solicitud'), actor: @actor)
    end
    saldo = SaldoInventarioValorizado.find_by!(articulo_id: @bien.id)
    assert_equal [10.to_d, 120.to_d], [saldo.cantidad_base, saldo.valor_funcional]
    gl_recepcion = qa_gl('recepcion_compra', recepcion)
    assert_equal 120, gl_recepcion.where(rol_contable: 'inventario').sum(:valor_debito_decimal)
    assert_equal 120, gl_recepcion.where(rol_contable: 'mercancia_recibida_no_facturada').sum(:valor_credito_decimal)

    # Simula una nueva configuración tras el asiento: la factura debe liberar la cuenta histórica.
    otra_transitoria = qa_account(@liability, 'C', 'R', 'TRANS2')
    LineaPlantillaAsientoAutomatico.find_by!(plantilla_asiento_automatico_id: @plantilla_recepcion.id,
      selector_key: 'mercancia_recibida_no_facturada').update_column(:cuenta_contable_id, otra_transitoria)

    factura = facturar(recepcion.detalles.sole)
    gl_factura = qa_gl('factura_compra_desde_recepcion', factura)
    transitoria = gl_factura.find_by!(rol_contable: 'mercancia_recibida_no_facturada')
    assert_equal @transitoria, transitoria.cuenta_contable_auxiliar_id
    assert_equal 120, transitoria.valor_debito_decimal
    assert_equal 120, gl_factura.where(rol_contable: 'cuenta_por_pagar').sum(:valor_credito_decimal)
    assert_equal [10.to_d, 120.to_d], [saldo.reload.cantidad_base, saldo.valor_funcional]
    assert_equal 1, MovimientoInventarioValorizado.where(articulo_id: @bien.id, tipo: 'recepcion_compra').count
    assert_raises(Inventario::RecepcionesCompra::Error) { servicio.revertir!(recepcion: recepcion, atributos: reversa, actor: @actor) }

    datos_factura = reversa
    rev_factura = servicio.revertir_factura!(factura: factura, atributos: datos_factura, actor: @actor)
    assert_equal rev_factura.id, servicio.revertir_factura!(factura: factura, atributos: datos_factura, actor: @actor).id
    espejo = qa_gl('factura_compra_desde_recepcion_reversa', rev_factura)
    assert_equal gl_factura.sum(:valor_debito_decimal), espejo.sum(:valor_credito_decimal)
    assert_equal gl_factura.sum(:valor_credito_decimal), espejo.sum(:valor_debito_decimal)
    datos_recepcion = reversa
    rev_recepcion = servicio.revertir!(recepcion: recepcion, atributos: datos_recepcion, actor: @actor)
    assert_equal rev_recepcion.id, servicio.revertir!(recepcion: recepcion, atributos: datos_recepcion, actor: @actor).id
    assert_equal [0.to_d, 0.to_d], [saldo.reload.cantidad_base, saldo.valor_funcional]
    assert_equal 0, @bien.reload.existencia.to_d
    assert_equal 120, qa_gl('recepcion_compra_reversa', rev_recepcion).where(rol_contable: 'mercancia_recibida_no_facturada').sum(:valor_debito_decimal)
  end

  test 'el gate y una factura que difiere de la recepción bloquean sin duplicar movimientos' do
    preparar_recepcion
    servicio = Inventario::RecepcionesCompra.new
    datos = { suplidor_id: @suplidor.id, fecha_efectiva: Date.current.to_s, motivo: 'QA', request_key: SecureRandom.uuid,
      detalles: [{ articulo_id: @bien.id, cantidad_base: '10', costo_unitario_funcional: '12' }] }
    RecepcionCompra.stub(:habilitada?, false) do
      assert_raises(Inventario::RecepcionesCompra::Error) { servicio.crear!(atributos: datos, actor: @actor) }
    end
    recepcion = servicio.crear!(atributos: datos, actor: @actor)
    antes = [CabeceraFactura.count, AsignacionRecepcionCompra.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    facturar(recepcion.detalles.sole, costo: 13, esperado: false)
    assert_equal antes, [CabeceraFactura.count, AsignacionRecepcionCompra.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    factura = facturar(recepcion.detalles.sole)
    assert_not factura.update(total_factura: 1)
    assert_equal 120, factura.reload.total_factura.to_d
    facturar(recepcion.detalles.sole, esperado: false)
    assert_equal 1, AsignacionRecepcionCompra.count
  end

  test 'pagos parciales con cheque y mixto liberan la CxP histórica y se revierten' do
    preparar_recepcion
    servicio = Inventario::RecepcionesCompra.new
    recepcion = servicio.crear!(atributos: { suplidor_id: @suplidor.id, fecha_efectiva: Date.current.to_s,
      motivo: 'QA pagos', request_key: SecureRandom.uuid,
      detalles: [{ articulo_id: @bien.id, cantidad_base: '10', costo_unitario_funcional: '12' }] }, actor: @actor)
    factura = facturar(recepcion.detalles.sole)
    cxp = qa_gl('factura_compra_desde_recepcion', factura).find_by!(rol_contable: 'cuenta_por_pagar').cuenta_contable_auxiliar_id
    banco = preparar_pagos
    params = { idempotency_key: SecureRandom.uuid, suplidor_id: @suplidor.id, fecha_equivalente: Date.current.to_s,
      metodos_de_pago: [{ forma_pago: 'Cheque', monto: 30, cuenta_bancaria_id: banco.id }],
      pago_factura_detalles: [{ cabecera_factura_id: factura.id, deposito: 30 }] }
    respuesta = Contabilidad::PagoSuplidorConCheque.crear(params)
    assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
    pago = PagoFactura.find_by!(idempotency_key: params[:idempotency_key])
    assert_equal 90, factura.reload.balance.to_d
    assert_equal cxp, qa_gl('pago_suplidor_cheque', pago).find_by!(rol_contable: 'cuenta_por_pagar').cuenta_contable_auxiliar_id
    assert_raises(Inventario::RecepcionesCompra::Error) { servicio.revertir_factura!(factura: factura, atributos: reversa, actor: @actor) }
    rev = Contabilidad::ReversionPagoContable.new.revertir!(pago_id: pago.id, **reversa, actor: @actor)
    assert rev.persisted?
    assert_equal 120, factura.reload.balance.to_d

    mixto = { idempotency_key: SecureRandom.uuid, suplidor_id: @suplidor.id, fecha_equivalente: Date.current.to_s,
      metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 10 }, { forma_pago: 'Transferencia', monto: 40, cuenta_bancaria_id: banco.id }],
      pago_factura_detalles: [{ cabecera_factura_id: factura.id, deposito: 50 }] }
    respuesta = Contabilidad::PagoSuplidorLocalMixto.new(mixto).crear
    assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' | ')
    pago = PagoFactura.find_by!(idempotency_key: mixto[:idempotency_key])
    assert_equal 70, factura.reload.balance.to_d
    assert_equal cxp, qa_gl('pago_suplidor_local_mixto', pago).find_by!(rol_contable: 'cuenta_por_pagar').cuenta_contable_auxiliar_id
    Contabilidad::ReversionPagoSuplidorLocalMixto.new.revertir!(pago_id: pago.id, **reversa, actor: @actor)
    assert_equal 120, factura.reload.balance.to_d
    assert servicio.revertir_factura!(factura: factura, atributos: reversa, actor: @actor).persisted?
  end

  test 'permisos de recepción y reversa de factura exigen acciones específicas' do
    require Rails.root.join('db/migrate/20261218320000_add_permiso_recepciones_compra').to_s
    rol = Role.find(qa_insert(Role, nombre: 'Administrador', descripcion: 'QA', key: 'admin', estado: true))
    AddPermisoRecepcionesCompra.new.up
    permiso = Permiso.find_by!(descripcion: 'recepciones_compra')
    @actor.roles << rol
    assert_equal 3, PermisoAccion.where(permiso_id: permiso.id).count
    { 'read_all' => :index, 'create' => :create, 'reverse' => :reverse }.each_value do |endpoint|
      assert_nil autorizacion(endpoint)
    end
    assert_equal :forbidden, autorizacion(:reverse_factura)
    RolPermisoAccion.where(role_id: rol.id).delete_all
    assert_equal :forbidden, autorizacion(:index)
    assert_equal :forbidden, autorizacion(:create)
    assert_equal :forbidden, autorizacion(:reverse)
  end

  test 'recepción con faltantes pendientes revierte todas las líneas' do
    skip 'Requiere habilitar faltantes solo en QA aislada' unless Inventario::PoliticaFaltantes::HABILITADA
    preparar_recepcion
    ConfiguracionInventarioCosteo.find_by!(singleton_key: 'principal').update_columns(
      inventario_negativo: 'permitir_costo_provisional_cero', orden_regularizacion_faltantes: 'mas_antiguo_primero',
      tratamiento_faltantes_cierre: 'arrastrar_faltantes_abiertos')
    grupo = qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true)
    costo = qa_account(grupo, 'D', 'N', 'COGS')
    cfg = configurar_cuenta('articulo', 'costo_ventas', costo)
    asignar_cuenta('Articulo', @bien.id, 'costo_ventas', costo, cfg)
    inv = ConfiguracionEntidadCuenta.find_by!(entidad: 'articulo', key: 'inventario')
    qa_template('factura_venta_costo_ventas', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'costo_ventas', configuracion_entidad_cuenta_id: cfg, omitir_si_cero: true },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: inv.id, omitir_si_cero: true }
    ])
    venta = CabeceraFactura.find(qa_insert(CabeceraFactura, tipo_factura_id: @tipo, user_id: @actor.id, cliente_id: @cliente.id,
      tipo: 'venta', condicion: 'Crédito', serie: 'N', estado: true, is_nota: false, is_adelantada: false, is_external: false,
      fecha_equivalente: Date.current, divisa_id: @local.id, divisa_codigo_snapshot: 'DOP', tasa_aplicada: 1,
      tasa_fecha_aplicada: Date.current, total_factura: 100, Bruto: 100, itbis: 0, descuento: 0, balance: 100))
    detalle = DetalleFactura.find(qa_insert(DetalleFactura, cabecera_factura_id: venta.id, articulo_id: @bien.id,
      cantidad: 5, cantidad_en_unidades: 5, unidad: 'Unidad', costo: 12, precio: 20, total: 100, itbis: 0, descuento_valor: 0))
    resultado = detalle.procesos_detalle({}, venta, origen_factura: venta, idempotency_key: SecureRandom.uuid)
    assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    assert_equal 5, FaltanteInventarioValorizado.find_by!(origen: venta, tipo: 'faltante').cantidad_faltante_base
    antes = [RecepcionCompra.count, RecepcionCompraDetalle.count, MovimientoInventarioValorizado.count,
      MovimientosInventario.count, ContabilizacionAutomatica.count, @bien.reload.existencia]
    error = assert_raises(Inventario::RecepcionesCompra::Error) do
      Inventario::RecepcionesCompra.new.crear!(atributos: { suplidor_id: @suplidor.id, fecha_efectiva: Date.current.to_s,
        motivo: 'QA faltantes', request_key: SecureRandom.uuid,
        detalles: [{ articulo_id: @bien.id, cantidad_base: '10', costo_unitario_funcional: '12' }] }, actor: @actor)
    end
    assert_includes error.message, 'faltantes pendientes'
    assert_equal antes, [RecepcionCompra.count, RecepcionCompraDetalle.count, MovimientoInventarioValorizado.count,
      MovimientosInventario.count, ContabilizacionAutomatica.count, @bien.reload.existencia]
  end

  private

  def preparar_recepcion
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear', evento_salida_factura_adelantada: 'al_facturar')
    tipo = qa_insert(TipoArticulo, descripcion: 'Bien QA', tipo: TipoArticuloType.venta_normal)
    @bien = Articulo.find(qa_insert(Articulo, tipo_articulo_id: tipo, nombre: "Bien #{@token}", codigo: "B#{@token}", estado: true,
      existencia: 0, costo_principal: 12, precio_principal: 12, medida: 'Unidad', vendido_en: 'Unidad'))
    inv = qa_account(@asset, 'D', 'R', 'INV')
    @transitoria = qa_account(@liability, 'C', 'R', 'TRANS')
    cxp = qa_account(@liability, 'C', 'R', 'CXP')
    invcfg = configurar_cuenta('articulo', 'inventario', inv)
    asignar_cuenta('Articulo', @bien.id, 'inventario', inv, invcfg)
    @suplidor = Suplidor.find(qa_insert(Suplidor, nombre: "Suplidor #{@token}", direccion: 'QA', estado: true, divisa_id: @local.id))
    cxpcfg = configurar_cuenta('suplidor', 'pagar', cxp)
    asignar_cuenta('Suplidor', @suplidor.id, 'pagar', cxp, cxpcfg)
    @plantilla_recepcion = qa_template('recepcion_compra', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: invcfg },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'mercancia_recibida_no_facturada', cuenta_contable_id: @transitoria }
    ])
    qa_template('factura_compra_desde_recepcion', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'mercancia_recibida_no_facturada' },
      { lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'entidad_configurada', selector_entidad: 'suplidor',
        selector_key: 'pagar', configuracion_entidad_cuenta_id: cxpcfg }
    ])
    @tipo_compra = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra QA', referencia: 'compra', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: @tipo_compra, secuencia: 0)
    apertura = Inventario::Apertura.new
    lote = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: SecureRandom.uuid,
      detalles: [{ articulo_id: @bien.id, cantidad_base: '0', costo_unitario_funcional: '0', existencia_snapshot: '0',
        articulo_updated_at_snapshot: @bien.reload.updated_at.iso8601(6) }] }, actor: @actor)
    apertura.aprobar!(apertura: lote, request_key: SecureRandom.uuid, actor: @actor)
  end

  def configurar_cuenta(entidad, key, cuenta)
    qa_insert(ConfiguracionEntidadCuenta, entidad: entidad, key: key, descripcion: key,
      cuenta_contable_id: CuentaContable.find(cuenta).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
  end

  def preparar_pagos
    banco_cuenta = qa_account(@asset, 'D', 'R', 'BANCO')
    efectivo = qa_account(@asset, 'D', 'R', 'EFECTIVO')
    banco_id = qa_insert(Banco, nombre: "Banco #{@token}", estado: true)
    tipo_banco = qa_insert(TipoCuentaBancaria, descripcion: 'Corriente', estado: true)
    cuenta = CuentaBancaria.find(qa_insert(CuentaBancaria, banco_id: banco_id, tipo_cuenta_bancaria_id: tipo_banco,
      divisa_id: @local.id, cuenta_contable_id: banco_cuenta, numero_cuenta: "QA#{@token}", descripcion: 'QA', estado: true, has_chequera: true))
    qa_insert(SecuenciaDocumento, origen_secuencia_type: 'CuentaBancaria', origen_secuencia_id: cuenta.id, secuencia: 1)
    tipo = qa_insert(TipoFactura, key: 'pago_factura', descripcion: 'Pago QA', referencia: 'pago', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    qa_template('pago_suplidor_cheque', [
      { lado: 'debito', importe_key: 'deposito', ambito: 'aplicacion', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar', omitir_si_cero: true },
      { lado: 'credito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_bancaria', selector_key: 'banco_cheque' }
    ])
    qa_template('pago_suplidor_local_mixto', [
      { lado: 'debito', importe_key: 'deposito', ambito: 'aplicacion', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar', omitir_si_cero: true },
      { lado: 'credito', importe_key: 'monto_efectivo', ambito: 'documento', selector_tipo: 'cuenta_fija', cuenta_contable_id: efectivo, concepto: 'Efectivo' },
      { lado: 'credito', importe_key: 'monto_transferencia', ambito: 'documento', selector_tipo: 'cuenta_bancaria', selector_key: 'banco_pago_mixto' }
    ])
    cuenta
  end

  def autorizacion(accion)
    controller = RecepcionesComprasController.new
    resultado = nil
    actor = @actor
    controller.define_singleton_method(:current_user) { actor }
    controller.define_singleton_method(:action_name) { accion.to_s }
    controller.define_singleton_method(:render) { |**args| resultado = args[:status] }
    controller.send(:authorize_action!)
    resultado
  end

  def asignar_cuenta(tipo, id, key, cuenta, cfg)
    qa_insert(EntidadCuentaContable, origen_entidad_type: tipo, origen_entidad_id: id, key: key,
      tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta, configuracion_entidad_cuenta_id: cfg, is_comun: false)
  end

  def facturar(detalle, costo: 12, esperado: true)
    total = costo * 10
    params = ActionController::Parameters.new(tipo: 'compra', FACTURA_DE: @tipo_compra, tipo_factura_id: @tipo_compra,
      suplidor_id: @suplidor.id, numero_comprobante: "QA-#{SecureRandom.hex(5)}", idempotency_key: SecureRandom.uuid,
      condicion: 'Crédito', fecha_equivalente: Date.current.to_s, serie: 'normal', divisa_id: @local.id,
      total_factura: total, Bruto: total, itbis: 0, descuento: 0, balance: total,
      detalle_facturas: [{ articulo_id: @bien.id, recepcion_compra_detalle_id: detalle.id, codigo: @bien.codigo,
        unidad: 'Unidad', cantidad: 10, cantidad_en_unidades: 10, costo: costo, precio: costo, total: total, itbis: 0, descuento_valor: 0 }])
    resultado = CabeceraFactura.create_factura(params, true, encolar_fallo: false)
    assert_equal esperado, resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(resultado.get_data[:id] || resultado.get_data['id']) if esperado
  end

  def reversa
    { fecha_efectiva: Date.current.to_s, motivo: 'QA reversa', request_key: SecureRandom.uuid }
  end
end
