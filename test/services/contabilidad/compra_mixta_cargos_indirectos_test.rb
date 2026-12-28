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

  [false, true].each do |fx|
    test "ITBIS explícito por línea en compra #{fx ? 'FX' : 'local'} y su nota conserva el costo" do
      preparar_compra
      @costeo.update_columns(itbis_recuperable: 'por_linea_explicita')
      divisa = fx ? preparar_compra_fx : @local
      preparar_plantilla_nc(fx: fx, cargo: true)
      filas = lineas_compra(nil)
      tratamientos = %w[incluir_en_costo separar_credito_fiscal incluir_en_costo incluir_en_costo]
      filas.each_with_index { |fila, i| fila[:itbis_tratamiento] = tratamientos[i] }
      factura = registrar_compra_divisa(filas, divisa)
      detalles = factura.detalle_facturas.order(:id).to_a
      assert_equal tratamientos, detalles.map(&:itbis_tratamiento_snapshot)
      assert_not detalles.first.update(itbis_tratamiento_snapshot: 'separar_credito_fiscal')
      tasa = fx ? 58.to_d : 1.to_d
      assert_equal [30.68.to_d * tasa, 27.08.to_d * tasa], @bienes.map { |art| SaldoInventarioValorizado.find_by!(articulo_id: art.id).valor_funcional }
      evento = fx ? 'factura_compra_credito_extranjera' : 'factura_compra'
      gl = qa_gl(evento, factura)
      assert_equal 3.6.to_d * tasa, gl.where(rol_contable: 'itbis_compras').sum(:valor_debito_decimal)
      assert_equal 31.86.to_d * tasa, gl.where(rol_contable: %w[compras descuento_compras]).sum(:valor_debito_decimal) -
        gl.where(rol_contable: %w[compras descuento_compras]).sum(:valor_credito_decimal)
      assert_equal gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)
      nota = capturar_nc(factura, detalles.first, '3.54')
      asiento = procesar_nc(nota, fx)
      assert_equal asiento.id, procesar_nc(nota.reload, fx).id
      assert_equal 0, asiento.detalles_asientos_contables.where(rol_contable: 'itbis_compras').sum(:valor_credito_decimal)
      assert_equal asiento.detalles_asientos_contables.sum(:valor_debito_decimal), asiento.detalles_asientos_contables.sum(:valor_credito_decimal)
      revertir_nc(nota, fx, { request_key: SecureRandom.uuid, fecha_efectiva: Date.current.to_s, motivo: 'QA ITBIS por línea' })
      assert_equal 30.68.to_d * tasa, SaldoInventarioValorizado.find_by!(articulo_id: @bienes.first.id).valor_funcional
    end
  end

  test 'ITBIS por línea exige elección válida y la política uniforme rechaza contradicciones' do
    resolver = Inventario::ItbisCompra
    assert_raises(Inventario::ItbisCompra::Error) do
      resolver.resolver_entrada!(politica: 'por_linea_explicita', itbis: 1.to_d, seleccion: nil, requerido: true, numero: 1)
    end
    assert_raises(Inventario::ItbisCompra::Error) do
      resolver.resolver_entrada!(politica: 'separar_credito_fiscal', itbis: 1.to_d, seleccion: 'incluir_en_costo', requerido: true, numero: 1)
    end
    assert_equal 'incluir_en_costo', resolver.resolver_entrada!(politica: 'incluir_en_costo', itbis: 1.to_d, seleccion: nil, requerido: true, numero: 1)
    assert_nil resolver.resolver_entrada!(politica: 'por_linea_explicita', itbis: 0.to_d, seleccion: nil, requerido: true, numero: 1)
  end

  [false, true].each do |fx|
    [3, 1, 0].each do |recuperado|
      test "NC #{fx ? 'FX' : 'local'} devuelve cargo histórico con recuperación #{recuperado}" do
        preparar_compra
        @costeo.update_columns(cargos_indirectos: 'capitalizar_prorrateados', base_prorrateo: 'valor_compra')
        divisa = fx ? preparar_compra_fx : @local
        preparar_plantilla_nc(fx: fx, cargo: true)
        factura = registrar_compra_divisa(lineas_compra(nil), divisa)
        detalle = factura.detalle_facturas.order(:id).first
        assert_equal 6.to_d, detalle.cargo_indirecto_asignado_divisa
        tasa = fx ? 58.to_d : 1.to_d
        saldo = SaldoInventarioValorizado.find_by!(articulo_id: @bienes.first.id)
        antes = [saldo.cantidad_base, saldo.valor_funcional, factura.reload.balance.to_d]
        nota = capturar_nc(factura, detalle, recuperado)
        assert_equal 3.to_d, nota.detalles.sole.cargo_indirecto_origen_divisa_snapshot
        asiento = procesar_nc(nota, fx)
        assert_equal asiento.id, procesar_nc(nota.reload, fx).id
        gl = asiento.detalles_asientos_contables
        assert_equal 13 * tasa, gl.where(rol_contable: 'inventario').sum(:valor_credito_decimal)
        assert_equal '1.8'.to_d * tasa, gl.where(rol_contable: 'itbis_compras').sum(:valor_credito_decimal)
        assert_equal (3 - recuperado) * tasa, gl.where(rol_contable: 'cargo_no_recuperado_compra').sum(:valor_debito_decimal)
        assert_equal ('11.8'.to_d + recuperado) * tasa, gl.where(rol_contable: fx ? 'cuenta_por_pagar_fx' : 'cuenta_por_pagar').sum(:valor_debito_decimal)
        assert_equal gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)
        assert_equal [antes[0] - 1, antes[1] - 13 * tasa, antes[2] - '11.8'.to_d - recuperado],
          [saldo.reload.cantidad_base, saldo.valor_funcional, factura.reload.balance.to_d]
        p = { request_key: SecureRandom.uuid, fecha_efectiva: Date.current.to_s, motivo: 'QA reversa cargo' }
        reversa = revertir_nc(nota, fx, p)
        assert_equal reversa.id, revertir_nc(nota, fx, p).id
        assert_equal antes, [saldo.reload.cantidad_base, saldo.valor_funcional, factura.reload.balance.to_d]
        asiento_reverso = fx ? reversa.reversion_nota_credito_compra.cabeza_asiento_reverso : reversa.cabeza_asiento_reverso
        espejo = asiento_reverso.detalles_asientos_contables
        assert_equal gl.sum(:valor_debito_decimal), espejo.sum(:valor_credito_decimal)
        assert_equal gl.sum(:valor_credito_decimal), espejo.sum(:valor_debito_decimal)
      end
    end
  end

  test 'NC con cargo no recuperado exige cuenta y revierte toda escritura si falta' do
    preparar_compra
    @costeo.update_columns(cargos_indirectos: 'capitalizar_prorrateados', base_prorrateo: 'valor_compra')
    preparar_plantilla_nc(fx: false, cargo: false)
    factura = registrar_compra(lineas_compra(nil))
    nota = capturar_nc(factura, factura.detalle_facturas.order(:id).first, 1)
    saldo = SaldoInventarioValorizado.find_by!(articulo_id: @bienes.first.id)
    antes = [saldo.cantidad_base, saldo.valor_funcional, factura.reload.balance.to_d,
      MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) { procesar_nc(nota, false) }
    assert_includes error.message, 'cargo de compra no recuperado'
    assert_equal antes, [saldo.reload.cantidad_base, saldo.valor_funcional, factura.reload.balance.to_d,
      MovimientoInventarioValorizado.count, ContabilizacionAutomatica.count]
  end

  test 'NC que recupera todo el cargo no necesita una cuenta de gasto adicional' do
    preparar_compra
    @costeo.update_columns(cargos_indirectos: 'capitalizar_prorrateados', base_prorrateo: 'valor_compra')
    preparar_plantilla_nc(fx: false, cargo: false)
    factura = registrar_compra(lineas_compra(nil))
    nota = capturar_nc(factura, factura.detalle_facturas.order(:id).first, 3)
    gl = procesar_nc(nota, false).detalles_asientos_contables
    assert_equal 0, gl.where(rol_contable: 'cargo_no_recuperado_compra').count
    assert_equal 0, gl.sum(:valor_debito_decimal) - gl.sum(:valor_credito_decimal)
  end

  test 'NC FX acumula el cargo por cantidad sin recuperar dos veces y revierte en orden' do
    preparar_compra
    divisa = preparar_compra_fx
    preparar_plantilla_nc(fx: true, cargo: true)
    factura = registrar_compra_divisa(lineas_compra(nil), divisa)
    detalle = factura.detalle_facturas.order(:id).first
    error = assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) { capturar_nc(factura, detalle, '3.01') }
    assert_includes error.message, 'supera la porción histórica'
    primera = capturar_nc(factura, detalle, 1)
    procesar_nc(primera, true)
    segunda = capturar_nc(factura, detalle, 2)
    procesar_nc(segunda, true)
    assert_raises(Contabilidad::RevertirNotaCreditoCompraCxpFx::Error) do
      revertir_nc(primera, true, { request_key: SecureRandom.uuid, fecha_efectiva: Date.current.to_s, motivo: 'Hay actividad posterior' })
    end
    assert_equal [3, 3], [primera, segunda].map { |n| n.detalles.sole.cargo_indirecto_origen_divisa_snapshot }
    gasto = [primera, segunda].sum do |n|
      ContabilizacionAutomatica.find_by!(evento_key: 'nota_credito_compra_fx', origen_type: 'NotaCreditoCompra', origen_id: n.id)
        .cabeza_asiento_contable.detalles_asientos_contables.where(rol_contable: 'cargo_no_recuperado_compra').sum(:valor_debito_decimal)
    end
    assert_equal 174, gasto
    [segunda, primera].each do |nota|
      revertir_nc(nota, true, { request_key: SecureRandom.uuid, fecha_efectiva: Date.current.to_s, motivo: 'QA reversa acumulada' })
    end
    saldo = SaldoInventarioValorizado.find_by!(articulo_id: @bienes.first.id)
    assert_equal [2, 26 * 58], [saldo.cantidad_base, saldo.valor_funcional]
    assert_equal factura.total_divisa_decimal, factura.reload.balance.to_d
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
    itbis_ventas = qa_account(@liability, 'C', 'R', 'ITBISV')
    ConfiguracionFiscal.create!(version: 1, vigente_desde: Date.new(2026, 1, 1), rnc: '131996035',
      regimen: 'general', modo_emisor: 'mixto', usa_itbis: true, presenta_606: true, presenta_607: true,
      cuentas: { 'itbis_compras' => impuesto, 'itbis_ventas' => itbis_ventas }, actor: @actor)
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

  def enviar_compra(lineas, divisa: @local)
    total = lineas.sum { |l| l[:total].to_d }
    itbis = lineas.sum { |l| l[:itbis].to_d }
    descuento = lineas.sum { |l| l[:descuento_valor].to_d }
    params = ActionController::Parameters.new(tipo: 'compra', FACTURA_DE: @tipo_compra, tipo_factura_id: @tipo_compra,
      suplidor_id: @suplidor.id, numero_comprobante: "QA-#{SecureRandom.hex(5)}", idempotency_key: SecureRandom.uuid,
      condicion: 'Crédito', fecha_equivalente: Date.current.to_s, serie: 'normal', divisa_id: divisa.id, total_factura: total,
      Bruto: total + descuento - itbis, itbis: itbis, descuento: descuento, balance: total, detalle_facturas: lineas)
    CabeceraFactura.create_factura(params, true, encolar_fallo: false)
  end

  def registrar_compra(lineas)
    resultado = enviar_compra(lineas)
    assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(resultado.get_data[:id] || resultado.get_data['id'])
  end

  def registrar_compra_divisa(lineas, divisa)
    resultado = enviar_compra(lineas, divisa: divisa)
    assert resultado.status_valid, resultado.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(resultado.get_data[:id] || resultado.get_data['id'])
  end

  def preparar_compra_fx
    divisa = Divisa.create!(nombre: 'USD QA', simbolo: 'US$', code: 'USD', estado: true, is_principal: false)
    TasaCambio.create!(divisa: divisa, fecha_equivalente: Date.current, valor: 58)
    compra = PlantillaAsientoAutomatico.find_by!(key: 'factura_compra')
    lineas = compra.lineas_plantillas_asientos_automaticos.order(:orden).map do |l|
      l.attributes.symbolize_keys.slice(:lado, :importe_key, :ambito, :selector_tipo, :selector_entidad,
        :selector_key, :cuenta_contable_id, :configuracion_entidad_cuenta_id, :omitir_si_cero)
    end
    qa_template('factura_compra_credito_extranjera', lineas)
    divisa
  end

  def preparar_plantilla_nc(fx:, cargo:)
    cuenta_cargo = qa_account(@nominal, 'D', 'N', 'CARGO')
    lineas = [
      { lado: 'debito', importe_key: 'total', ambito: 'documento', selector_tipo: 'cuenta_origen',
        selector_key: fx ? 'cuenta_por_pagar_fx' : 'cuenta_por_pagar' },
      { lado: 'credito', importe_key: 'wac_devolucion_compra', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'inventario' },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'compras' },
      { lado: 'credito', importe_key: 'itbis', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'itbis_compras', omitir_si_cero: true },
      { lado: 'debito', importe_key: 'descuento_valor', ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'descuento_compras', omitir_si_cero: true }
    ]
    lineas << { lado: 'debito', importe_key: 'cargo_no_recuperado_compra', ambito: 'documento', selector_tipo: 'cuenta_fija',
      selector_key: 'cargo_no_recuperado_compra', cuenta_contable_id: cuenta_cargo, omitir_si_cero: true } if cargo
    qa_template(fx ? 'nota_credito_compra_fx' : 'nota_credito_compra_local', lineas)
  end

  def capturar_nc(factura, detalle, recuperado)
    params = { idempotency_key: SecureRandom.uuid, cabecera_factura_id: factura.id, suplidor_id: @suplidor.id,
      numero_documento: "NC-#{SecureRandom.hex(5)}", tipo_documento: 'regular', fecha_documento: Date.current.to_s,
      fecha_equivalente: Date.current.to_s, detalles: [{ detalle_factura_id: detalle.id, naturaleza: 'devolucion_fisica',
        cantidad_documento: '1', importe_base: '10', importe_descuento: '0', importe_itbis: '1.8', importe_otros: recuperado.to_s }] }
    capture = -> { Contabilidad::RegistrarNotaCreditoCompra.call(params: ActionController::Parameters.new(params), actor: @actor) }
    nota = capture.call
    assert_equal nota.id, capture.call.id
    nota
  end

  def procesar_nc(nota, fx)
    if fx
      Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(nota: nota, usuario_creador_id: @actor.id)
    else
      Contabilidad::NotaCreditoCompraLocal.new.procesar!(nota: nota, actor: @actor)
    end
  end

  def revertir_nc(nota, fx, params)
    if fx
      Contabilidad::RevertirNotaCreditoCompraCxpFx.call(nota_id: nota.id, params: ActionController::Parameters.new(params), actor: @actor)
    else
      Contabilidad::NotaCreditoCompraLocal.new.revertir!(nota_id: nota.id, params: params, actor: @actor)
    end
  end
end
