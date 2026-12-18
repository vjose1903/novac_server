require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class VentaExternaContableTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'venta externa local contabiliza venta y costo sin enviar comprobante a DGII' do
    tipo_articulo = qa_insert(TipoArticulo, descripcion: 'Inventariable QA', tipo: TipoArticuloType.venta_normal)
    @article.update_columns(tipo_articulo_id: tipo_articulo, existencia: 0, costo_principal: 10, precio_principal: 20)
    gasto = qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true)
    inventario = qa_account(@asset, 'D', 'R', 'INV')
    costo = qa_account(gasto, 'D', 'N', 'COGS')
    efectivo = qa_account(@asset, 'D', 'R', 'EF')
    cfgs = { 'inventario' => inventario, 'costo_ventas' => costo }.to_h do |key, cuenta|
      cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: key, descripcion: key,
        cuenta_contable_id: CuentaContable.find(cuenta).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
      qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Articulo',
        origen_entidad_id: @article.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta, key: key, is_comun: false)
      [key, cfg]
    end
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen',
      devoluciones_venta: 'revertir_costo_origen', compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores',
      inventario_negativo: 'bloquear', orden_regularizacion_faltantes: 'mas_antiguo_primero',
      tratamiento_faltantes_cierre: 'arrastrar_faltantes_abiertos', evento_salida_factura_adelantada: 'al_facturar')
    qa_template('factura_venta_contado', [
      { lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'ventas', cuenta_contable_id: @ventas },
      { lado: 'debito', importe_key: 'monto_pago', ambito: 'pago', selector_tipo: 'cuenta_forma_pago', selector_key: 'Efectivo',
        cuenta_contable_id: efectivo, omitir_si_cero: true }
    ])
    qa_template('factura_venta_costo_ventas', %w[costo_ventas inventario].each_with_index.map do |key, i|
      { lado: i.zero? ? 'debito' : 'credito', importe_key: 'valor_funcional', ambito: 'detalle',
        selector_tipo: 'entidad_configurada', selector_entidad: 'articulo', selector_key: key, configuracion_entidad_cuenta_id: cfgs[key] }
    end)
    tipo = qa_insert(TipoFactura, key: 'factura_sin_comprobante', descripcion: 'Factura sin comprobante', referencia: '00', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: tipo, secuencia: 90_000_000, referencia: '00', desde: 90_000_000,
      hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    apertura = Inventario::Apertura.new
    snap = { articulo_id: @article.id, cantidad_base: '5', costo_unitario_funcional: '10',
      existencia_snapshot: '0', articulo_updated_at_snapshot: @article.reload.updated_at.iso8601(6) }
    a = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: 'apertura', detalles: [snap] }, actor: @actor)
    apertura.aprobar!(apertura: a, request_key: 'aprobar', actor: @actor)
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: tipo, tipo_factura_id: tipo,
      tipo: 'venta', condicion: 'Contado', serie: 'normal', is_external: true, fecha_equivalente: Date.current.to_s,
      cliente_id: @cliente.id, divisa_id: @local.id, total_factura: 20, itbis: 0, descuento: 0, Bruto: 20, balance: 0,
      metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 20 }],
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1,
        cantidad_en_unidades: 1, total: 20, precio: 20, costo: 10, itbis: 0, descuento_valor: 0 }])
    jobs = DgiiSendJob.count
    r = CabeceraFactura.create_factura(p, true)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    factura = CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create',
      idempotency_key: p[:idempotency_key]).record_id)
    assert factura.is_external?
    assert_equal jobs, DgiiSendJob.count
    { 'factura_venta_contado' => 20, 'factura_venta_costo_ventas' => 10 }.each do |key, monto|
      gl = qa_gl(key, factura)
      assert_equal monto.to_d, gl.sum(:valor_debito_decimal)
      assert_equal monto.to_d, gl.sum(:valor_credito_decimal)
    end
    saldo = SaldoInventarioValorizado.find(@article.id)
    assert_equal 4.to_d, saldo.cantidad_base
    assert_equal 40.to_d, saldo.valor_funcional
  end
end
