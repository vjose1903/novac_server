require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class NotaCreditoRecepcionTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'NC físicas parciales de recepción conservan cuentas y se revierten en orden' do
    preparar_compra_recibida
    saldo = SaldoInventarioValorizado.find_by!(articulo_id: @articulo.id)
    antes = [saldo.cantidad_base, saldo.valor_funcional, @articulo.reload.existencia.to_d, @factura.reload.balance.to_d]
    assert_equal [10, 100, 10, 100], antes
    primera = capturar(2)
    writer = Contabilidad::NotaCreditoCompraLocal.new
    asiento = writer.procesar!(nota: primera, actor: @actor)
    assert_equal asiento.id, writer.procesar!(nota: primera, actor: @actor).id
    gl = asiento.detalles_asientos_contables
    assert_equal [20, 20, @cxp, @inventario], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal),
      gl.find_by!(rol_contable: 'cuenta_por_pagar').cuenta_contable_auxiliar_id,
      gl.find_by!(rol_contable: 'inventario').cuenta_contable_auxiliar_id]
    segunda = capturar(3)
    writer.procesar!(nota: segunda, actor: @actor)
    assert_equal [5, 50, 5, 50], [saldo.reload.cantidad_base, saldo.valor_funcional, @articulo.reload.existencia.to_d, @factura.reload.balance.to_d]
    args = { fecha_efectiva: Date.current.to_s, motivo: 'QA', request_key: SecureRandom.uuid }
    assert_raises(Contabilidad::NotaCreditoCompraLocal::Error) { writer.revertir!(nota_id: primera.id, params: args, actor: @actor) }
    [segunda, primera].each do |nota|
      args = { fecha_efectiva: Date.current.to_s, motivo: 'QA', request_key: SecureRandom.uuid }
      rev = writer.revertir!(nota_id: nota.id, params: args, actor: @actor)
      assert_equal rev.id, writer.revertir!(nota_id: nota.id, params: args, actor: @actor).id
      original = qa_gl('nota_credito_compra_local', nota)
      espejo = rev.cabeza_asiento_reverso.detalles_asientos_contables
      assert_equal original.sum(:valor_debito_decimal), espejo.sum(:valor_credito_decimal)
      assert_equal original.sum(:valor_credito_decimal), espejo.sum(:valor_debito_decimal)
    end
    assert_equal antes, [saldo.reload.cantidad_base, saldo.valor_funcional, @articulo.reload.existencia.to_d, @factura.reload.balance.to_d]
  end

  test 'NC de recepción rechaza exceso y devolución no física sin escritura' do
    preparar_compra_recibida
    antes = [NotaCreditoCompra.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) { capturar(11) }
    assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) { capturar(1, naturaleza: 'ajuste_importe') }
    assert_equal antes, [NotaCreditoCompra.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    RecepcionCompra.stub(:habilitada?, false) do
      assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) { capturar(1) }
    end
    assert_equal antes, [NotaCreditoCompra.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
  end

  private

  def preparar_compra_recibida
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear', evento_salida_factura_adelantada: 'al_facturar')
    tipo = qa_insert(TipoArticulo, descripcion: 'Bien QA', tipo: TipoArticuloType.venta_normal)
    @articulo = Articulo.find(qa_insert(Articulo, tipo_articulo_id: tipo, nombre: "Bien #{@token}", codigo: "B#{@token}",
      estado: true, existencia: 0, costo_principal: 10, precio_principal: 10, medida: 'Unidad', vendido_en: 'Unidad'))
    @inventario = qa_account(@asset, 'D', 'R', 'INV')
    @cxp = qa_account(@liability, 'C', 'R', 'CXP')
    transitoria = qa_account(@liability, 'C', 'R', 'TRANS')
    invcfg = configurar('articulo', 'inventario', @inventario, 'Articulo', @articulo.id)
    @suplidor = Suplidor.find(qa_insert(Suplidor, nombre: "Suplidor #{@token}", direccion: 'QA', estado: true, divisa_id: @local.id))
    cxpcfg = configurar('suplidor', 'pagar', @cxp, 'Suplidor', @suplidor.id)
    qa_template('recepcion_compra', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada', selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: invcfg },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'mercancia_recibida_no_facturada', cuenta_contable_id: transitoria }])
    qa_template('factura_compra_desde_recepcion', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'mercancia_recibida_no_facturada' },
      { lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'entidad_configurada', selector_entidad: 'suplidor', selector_key: 'pagar', configuracion_entidad_cuenta_id: cxpcfg }])
    qa_template('nota_credito_compra_local', [
      { lado: 'debito', importe_key: 'total', ambito: 'documento', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar' },
      { lado: 'credito', importe_key: 'wac_devolucion_compra', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'inventario' }])
    tipo = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra QA', referencia: 'compra', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    apertura = Inventario::Apertura.new
    lote = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: SecureRandom.uuid,
      detalles: [{ articulo_id: @articulo.id, cantidad_base: '0', costo_unitario_funcional: '0', existencia_snapshot: '0',
        articulo_updated_at_snapshot: @articulo.reload.updated_at.iso8601(6) }] }, actor: @actor)
    apertura.aprobar!(apertura: lote, request_key: SecureRandom.uuid, actor: @actor)
    recepcion = Inventario::RecepcionesCompra.new.crear!(atributos: { suplidor_id: @suplidor.id, fecha_efectiva: Date.current.to_s,
      motivo: 'QA', request_key: SecureRandom.uuid, detalles: [{ articulo_id: @articulo.id, cantidad_base: '10', costo_unitario_funcional: '10' }] }, actor: @actor)
    params = ActionController::Parameters.new(tipo: 'compra', FACTURA_DE: tipo, tipo_factura_id: tipo, suplidor_id: @suplidor.id,
      numero_comprobante: "QA-#{@token}", idempotency_key: SecureRandom.uuid, condicion: 'Crédito', fecha_equivalente: Date.current.to_s,
      serie: 'normal', divisa_id: @local.id, total_factura: 100, Bruto: 100, itbis: 0, descuento: 0, balance: 100,
      detalle_facturas: [{ articulo_id: @articulo.id, recepcion_compra_detalle_id: recepcion.detalles.sole.id, codigo: @articulo.codigo,
        unidad: 'Unidad', cantidad: 10, cantidad_en_unidades: 10, costo: 10, precio: 10, total: 100, itbis: 0, descuento_valor: 0 }])
    resultado = CabeceraFactura.create_factura(params, true, encolar_fallo: false)
    assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    @factura = CabeceraFactura.find(resultado.get_data[:id] || resultado.get_data['id'])
  end

  def configurar(entidad, key, cuenta, type, id)
    cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: entidad, key: key, descripcion: key,
      cuenta_contable_id: CuentaContable.find(cuenta).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
    qa_insert(EntidadCuentaContable, origen_entidad_type: type, origen_entidad_id: id, key: key,
      tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta, configuracion_entidad_cuenta_id: cfg, is_comun: false)
    cfg
  end

  def capturar(cantidad, naturaleza: 'devolucion_fisica')
    params = { idempotency_key: SecureRandom.uuid, cabecera_factura_id: @factura.id, suplidor_id: @suplidor.id,
      numero_documento: "NC-#{SecureRandom.hex(6)}", tipo_documento: 'regular', fecha_documento: Date.current.to_s,
      fecha_equivalente: Date.current.to_s, detalles: [{ detalle_factura_id: @factura.detalle_facturas.sole.id,
        naturaleza: naturaleza, cantidad_documento: cantidad.to_s, importe_base: (cantidad * 10).to_s,
        importe_descuento: '0', importe_itbis: '0', importe_otros: '0' }] }
    Contabilidad::RegistrarNotaCreditoCompra.call(params: ActionController::Parameters.new(params), actor: @actor)
  end
end
