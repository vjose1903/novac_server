require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class CompraMixtaCargosIndirectosTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'reparte flete, separa servicios e impuestos y conserva los snapshots históricos' do
    preparar_compra
    [
      ['capitalizar_prorrateados', 'valor_compra', 'separar_credito_fiscal', nil, [6, 6], [26, 26], '30', '14.22'],
      ['capitalizar_prorrateados', 'cantidad_base', 'separar_credito_fiscal', nil, [8, 4], [28, 24], '30', '14.22'],
      ['capitalizar_prorrateados', 'asignacion_manual', 'incluir_en_costo', [3, '11.16'], [3, '11.16'], ['26.6', '34.76'], '34.86', '0'],
      ['registrar_como_gasto', nil, 'incluir_en_costo', nil, [], ['23.6', '23.6'], '49.02', '0']
    ].each do |politica, base, itbis, manual, asignaciones, wac, gasto, credito_fiscal|
      @costeo.update_columns(cargos_indirectos: politica, base_prorrateo: base, itbis_recuperable: itbis)
      factura = registrar_compra(lineas_compra(manual))
      assert_equal politica, factura.cargos_indirectos_politica_snapshot
      assert_equal itbis, factura.itbis_recuperable_compra_snapshot
      assert_equal asignaciones.map(&:to_d), factura.detalle_facturas.order(:id).map(&:cargo_indirecto_asignado_divisa).compact
      @bienes.zip(wac).each do |articulo, valor|
        movimiento = MovimientoInventarioValorizado.find_by!(origen_type: 'CabeceraFactura', origen_id: factura.id,
          articulo_id: articulo.id, tipo: 'compra')
        assert_equal valor.to_d, movimiento.valor_funcional
      end
      gl = qa_gl('factura_compra', factura)
      assert_equal factura.total_factura.to_d + factura.descuento.to_d, gl.sum(:valor_debito_decimal)
      assert_equal gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)
      assert_equal wac.sum(&:to_d), gl.where(rol_contable: 'inventario').sum(:valor_debito_decimal)
      assert_equal gasto.to_d, gl.where(rol_contable: 'compras').sum(:valor_debito_decimal)
      assert_equal credito_fiscal.to_d, gl.where(rol_contable: 'itbis_compras').sum(:valor_debito_decimal)
      assert_not factura.update(cargo_indirecto_total_divisa: 999)
      detalle = factura.detalle_facturas.order(:id).first
      assert_not detalle.update(cargo_indirecto_asignado_divisa: 999)
      detalle.reload
      assert_not detalle.update(es_cargo_indirecto: true)
      detalle.reload
      assert_raises(ActiveRecord::RecordNotDestroyed) { detalle.destroy! }
    end
  end

  test 'rechaza cargos y distribuciones inválidos sin registrar operaciones' do
    preparar_compra
    @costeo.update_columns(cargos_indirectos: 'capitalizar_prorrateados', base_prorrateo: 'asignacion_manual',
      itbis_recuperable: 'separar_credito_fiscal')
    filas = lineas_compra([1, 1])
    anteriores = [CabeceraFactura.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    resultado = enviar_compra(filas)
    assert_not resultado.status_valid
    assert_equal anteriores, [CabeceraFactura.count, MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    assert_raises(Inventario::ProrrateoCargosCompra::Error) do
      Inventario::ProrrateoCargosCompra.preparar!(detalles: [{ articulo_id: @bienes.first.id, es_cargo_indirecto: true, total: 10, itbis: 0 }],
        configuracion: @costeo, contabilidad: true)
    end
    assert_equal '0.000005'.to_d, Inventario::ProrrateoCargosCompra.send(:distribuir, '0.000005'.to_d, [1.to_d, 1.to_d, 1.to_d]).sum
  end

  private

  def preparar_compra
    @costeo = ConfiguracionInventarioCosteo.find_or_initialize_by(singleton_key: 'principal')
    @costeo.assign_attributes(revision: 1, itbis_recuperable: 'separar_credito_fiscal', cargos_indirectos: 'capitalizar_prorrateados',
      base_prorrateo: 'valor_compra', devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
      evento_salida_factura_adelantada: 'al_facturar')
    @costeo.save!
    tipo = qa_insert(TipoArticulo, descripcion: 'Bien QA', tipo: TipoArticuloType.venta_normal)
    @bienes = [10, 20].map do |costo|
      Articulo.find(qa_insert(Articulo, tipo_articulo_id: tipo, nombre: "Bien #{costo} #{@token}", codigo: "B#{costo}#{@token}",
        estado: true, existencia: 0, costo_principal: costo, precio_principal: costo, medida: 'Unidad'))
    end
    tipo_servicio = qa_insert(TipoArticulo, descripcion: 'Servicio QA', tipo: TipoArticuloType.servicio)
    @servicio, @cargo = %w[ServicioAdicional Flete].map do |nombre|
      Articulo.find(qa_insert(Articulo, tipo_articulo_id: tipo_servicio, nombre: "#{nombre} #{@token}", codigo: "#{nombre}#{@token}",
        estado: true, existencia: 0, costo_principal: 1, precio_principal: 1, medida: 'Unidad'))
    end
    inv = qa_account(@asset, 'D', 'R', 'INV')
    gasto = qa_account(@nominal, 'D', 'N', 'GASTO')
    impuesto = qa_account(@asset, 'D', 'R', 'ITBIS')
    cxp = qa_account(@liability, 'C', 'R', 'CXP')
    invcfg = configurar_cuenta('articulo', 'inventario', inv)
    @bienes.each { |art| asignar_cuenta('Articulo', art.id, 'inventario', inv, invcfg) }
    @suplidor = Suplidor.find(qa_insert(Suplidor, nombre: "Suplidor #{@token}", direccion: 'QA', estado: true, divisa_id: @local.id))
    cxpcfg = configurar_cuenta('suplidor', 'pagar', cxp)
    asignar_cuenta('Suplidor', @suplidor.id, 'pagar', cxp, cxpcfg)
    qa_template('factura_compra', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: invcfg, omitir_si_cero: true },
      { lado: 'debito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'compras', cuenta_contable_id: gasto, omitir_si_cero: true },
      { lado: 'credito', importe_key: 'descuento_valor', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'descuento_compras', cuenta_contable_id: gasto, omitir_si_cero: true },
      { lado: 'debito', importe_key: 'itbis', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'itbis_compras', cuenta_contable_id: impuesto, omitir_si_cero: true },
      { lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'entidad_configurada',
        selector_entidad: 'suplidor', selector_key: 'pagar', configuracion_entidad_cuenta_id: cxpcfg }
    ])
    @tipo_compra = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra QA', referencia: 'compra', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: @tipo_compra, secuencia: 0)
    apertura = Inventario::Apertura.new
    detalles = @bienes.map do |art|
      { articulo_id: art.id, cantidad_base: '0', costo_unitario_funcional: '0', existencia_snapshot: '0',
        articulo_updated_at_snapshot: art.reload.updated_at.iso8601(6) }
    end
    lote = apertura.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: SecureRandom.uuid, detalles: detalles }, actor: @actor)
    apertura.aprobar!(apertura: lote, request_key: SecureRandom.uuid, actor: @actor)
  end

  def configurar_cuenta(entidad, key, cuenta)
    qa_insert(ConfiguracionEntidadCuenta, entidad: entidad, key: key, descripcion: key,
      cuenta_contable_id: CuentaContable.find(cuenta).cuenta_control_id, is_nacional: true, has_individual: true, has_comun: false)
  end

  def asignar_cuenta(tipo, id, key, cuenta, cfg)
    qa_insert(EntidadCuentaContable, origen_entidad_type: tipo, origen_entidad_id: id, key: key,
      tipo_agrupacion_contable: 'individual', cuenta_contable_id: cuenta, configuracion_entidad_cuenta_id: cfg, is_comun: false)
  end

  def lineas_compra(manual)
    [[@bienes[0], 2, 10, 0, 3.6, false, manual&.first],
     [@bienes[1], 1, 20, 0, 3.6, false, manual&.last],
     [@servicio, 1, 30, 3, 4.86, false, nil],
     [@cargo, 1, 12, 0, 2.16, true, nil]].map do |art, cantidad, costo, descuento, itbis, cargo, asignacion|
      { articulo_id: art.id, codigo: art.codigo, unidad: 'Unidad', cantidad: cantidad, cantidad_en_unidades: cantidad,
        costo: costo, precio: costo, total: cantidad * costo - descuento + itbis, itbis: itbis, descuento_valor: descuento,
        es_cargo_indirecto: cargo, cargo_indirecto_asignado_divisa: asignacion }
    end
  end

  def enviar_compra(lineas)
    total = lineas.sum { |l| l[:total].to_d }
    itbis = lineas.sum { |l| l[:itbis].to_d }
    descuento = lineas.sum { |l| l[:descuento_valor].to_d }
    params = ActionController::Parameters.new(tipo: 'compra', FACTURA_DE: @tipo_compra, tipo_factura_id: @tipo_compra,
      suplidor_id: @suplidor.id, numero_comprobante: "QA-#{SecureRandom.hex(5)}", idempotency_key: SecureRandom.uuid,
      condicion: 'Crédito', fecha_equivalente: Date.current.to_s, serie: 'normal', divisa_id: @local.id, total_factura: total,
      Bruto: total + descuento - itbis, itbis: itbis, descuento: descuento, balance: total, detalle_facturas: lineas)
    CabeceraFactura.create_factura(params, true, encolar_fallo: false)
  end

  def registrar_compra(lineas)
    resultado = enviar_compra(lineas)
    assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(resultado.get_data[:id] || resultado.get_data['id'])
  end
end
