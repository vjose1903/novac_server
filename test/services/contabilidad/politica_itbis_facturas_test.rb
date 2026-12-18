require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class PoliticaItbisFacturasTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup; preparar_facturas }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'compra y venta con ITBIS requieren una política vigente que lo permita' do
    # Una versión futura no habilita los documentos anteriores.
    configurar_itbis(true, Date.new(2026, 12, 11), 1)
    %w[venta compra].each do |tipo|
      antes = conteos
      resultado = registrar(tipo, 18)
      assert_not resultado.status_valid
      assert_includes resultado.get_msgs.to_a.join(' '), 'régimen fiscal vigente'
      assert_equal antes, conteos
    end
    configurar_itbis(false, Date.new(2026, 12, 1), 2)
    %w[venta compra].each do |tipo|
      antes = conteos
      resultado = registrar(tipo, 18)
      assert_not resultado.status_valid
      assert_includes resultado.get_msgs.to_a.join(' '), 'no usa ITBIS'
      assert_equal antes, conteos
    end
    configurar_itbis(true, Date.new(2026, 12, 5), 3)
    %w[venta compra].each do |tipo|
      resultado = registrar(tipo, 18)
      assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
      factura = CabeceraFactura.find(resultado.get_data[:id] || resultado.get_data['id'])
      assert_equal 118.to_d, factura.total_factura.to_d
      gl = qa_gl("factura_#{tipo}_credito".sub('compra_credito', 'compra'), factura)
      assert_equal gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)
    end
  end

  test 'documentos sin ITBIS no exigen configuración fiscal' do
    %w[venta compra].each do |tipo|
      resultado = registrar(tipo, 0)
      assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    end
  end

  private

  def preparar_facturas
    qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
      cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear', evento_salida_factura_adelantada: 'al_facturar')
    @itbis_compra = qa_account(@asset, 'D', 'R', 'ITBISC')
    @itbis_venta = qa_account(@liability, 'C', 'R', 'ITBISV')
    qa_insert(LineaPlantillaAsientoAutomatico, plantilla_asiento_automatico_id: PlantillaAsientoAutomatico.find_by!(key: 'factura_venta_credito').id,
      orden: 3, concepto: 'ITBIS', lado: 'credito', importe_key: 'itbis', ambito: 'documento', selector_tipo: 'cuenta_fija',
      selector_key: 'itbis_ventas', cuenta_contable_id: @itbis_venta, omitir_si_cero: true)
    @suplidor = Suplidor.find(qa_insert(Suplidor, nombre: "Suplidor #{@token}", direccion: 'QA', estado: true, divisa_id: @local.id))
    cxp = qa_account(@liability, 'C', 'R', 'CXP')
    cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: 'suplidor', key: 'pagar', descripcion: 'CxP',
      cuenta_contable_id: CuentaContable.find(cxp).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
    qa_insert(EntidadCuentaContable, origen_entidad_type: 'Suplidor', origen_entidad_id: @suplidor.id, key: 'pagar',
      tipo_agrupacion_contable: 'individual', cuenta_contable_id: cxp, configuracion_entidad_cuenta_id: cfg, is_comun: false)
    gasto = qa_account(@nominal, 'D', 'N', 'COMPRA')
    qa_template('factura_compra', [
      { lado: 'debito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'compras', cuenta_contable_id: gasto },
      { lado: 'debito', importe_key: 'itbis', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'itbis_compras', cuenta_contable_id: @itbis_compra, omitir_si_cero: true },
      { lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'entidad_configurada', selector_entidad: 'suplidor', selector_key: 'pagar', configuracion_entidad_cuenta_id: cfg }
    ])
    @tipo_compra = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra QA', referencia: 'compra', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: @tipo_compra, secuencia: 0)
  end

  def configurar_itbis(usa, fecha, version)
    cuentas = usa ? { 'itbis_compras' => @itbis_compra, 'itbis_ventas' => @itbis_venta } : {}
    ConfiguracionFiscal.create!(version: version, vigente_desde: fecha, rnc: '131996035', regimen: 'general',
      modo_emisor: 'mixto', usa_itbis: usa, presenta_606: true, presenta_607: true, cuentas: cuentas, actor: @actor)
  end

  def conteos
    [CabeceraFactura.count, DetalleFactura.count, ContabilizacionAutomatica.count, MovimientoInventarioValorizado.count]
  end

  def registrar(tipo, impuesto)
    venta = tipo == 'venta'
    total = 100 + impuesto
    datos = { tipo: tipo, FACTURA_DE: venta ? @tipo : @tipo_compra, tipo_factura_id: venta ? @tipo : @tipo_compra,
      idempotency_key: SecureRandom.uuid, condicion: 'Crédito', fecha_equivalente: '2026-12-10', serie: 'normal',
      divisa_id: @local.id, numero_comprobante: "QA-#{SecureRandom.hex(5)}", total_factura: total, Bruto: 100,
      itbis: impuesto, descuento: 0, balance: total, detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA',
        unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1, costo: 100, precio: 100, total: total, itbis: impuesto, descuento_valor: 0 }] }
    datos[venta ? :cliente_id : :suplidor_id] = venta ? @cliente.id : @suplidor.id
    CabeceraFactura.create_factura(ActionController::Parameters.new(datos), true, encolar_fallo: false)
  end
end
