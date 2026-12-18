require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class ConduceIndependienteAlFacturarTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup do
    travel_to Time.zone.local(2026, 12, 18, 12)
    limpiar_cache_tipos_nota
    qa_setup
  end
  teardown do
    qa_teardown if defined?(@previous_accounting)
    limpiar_cache_tipos_nota
    travel_back
  end

  test 'gate cerrado rechaza política y despacho sin mover existencias' do
    preparar_conduce
    ConfiguracionInventarioCosteo.stub(:al_facturar_conduce_independiente_habilitado?, false) do
      error = assert_raises(Inventario::ConfiguracionCosteo::Error) do
        Inventario::ConfiguracionCosteo.new.guardar!(atributos: {
          expected_revision: 1, cogs_conduce_independiente: 'al_facturar'
        }, actor: @actor)
      end
      assert_match(/no está habilitada/, error.message)
      antes = @articulo.reload.existencia
      assert_not despachar('gate-off').status_valid
      assert_equal antes, @articulo.reload.existencia
    end
  end

  test 'despachos parciales se reclasifican y nota revierte con cuentas históricas sin repetir WAC' do
    preparar_conduce
    assert ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?, 'Requiere opt-in de QA aislada'
    config = Inventario::ConfiguracionCosteo.new.guardar!(atributos: {
      expected_revision: @costeo.revision, cogs_conduce_independiente: 'al_facturar'
    }, actor: @actor)
    assert_equal 'al_facturar', config.cogs_conduce_independiente
    despachos = 2.times.map do |i|
      r = despachar("despacho-#{i}")
      assert r.status_valid, r.get_msgs.to_a.join(' | ')
      CabeceraConduce.order(:id).last.detalle_conduces.sole
    end
    assert_equal 6, @articulo.reload.existencia
    assert_equal 60, SaldoInventarioValorizado.find(@articulo.id).valor_funcional
    despachos.each do |d|
      gl = qa_gl('conduce_independiente_costo_diferido', d)
      assert_equal 20, gl.sum(:valor_debito_decimal)
      assert_equal @transitoria, gl.find_by!(rol_contable: 'mercancia_entregada_no_facturada').cuenta_contable_auxiliar_id
    end

    # Cambiar la configuración actual de inventario no debe mover el despacho histórico.
    inventario_nuevo = qa_account(@asset, 'D', 'R', 'INVN')
    EntidadCuentaContable.where(origen_entidad_type: 'Articulo', origen_entidad_id: @articulo.id,
      key: 'inventario').update_all(cuenta_contable_id: inventario_nuevo)
    factura = facturar(despachos.map { |d| [d.id, 1] }, 'factura-1')
    assert_equal factura.id, facturar(despachos.map { |d| [d.id, 1] }, 'factura-1').id
    assert_equal 6, @articulo.reload.existencia
    assert_equal 60, SaldoInventarioValorizado.find(@articulo.id).valor_funcional
    asignaciones = AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas: { cabecera_factura_id: factura.id }).order(:detalle_conduce_id)
    assert_equal [10, 10], asignaciones.map(&:valor_funcional_reclasificacion)
    asignaciones.each do |a|
      assert_equal @inventario, a.cuenta_contable_inventario_id
      assert_equal @transitoria, a.cuenta_contable_transitoria_id
      gl = qa_gl('factura_venta_costo_conduce_independiente', a)
      assert_equal [10, 10], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)]
    end
    segunda = facturar(despachos.map { |d| [d.id, 1] }, 'factura-2')
    assert_equal 6, @articulo.reload.existencia
    assert_equal 2, AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas: { cabecera_factura_id: segunda.id }).count
    assert_not facturar_resultado([[despachos.first.id, 1]], 'exceso').status_valid

    costo_nuevo = qa_account(qa_insert(GrupoCuenta, descripcion: 'Costo nuevo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true), 'D', 'N', 'COSTON')
    EntidadCuentaContable.where(origen_entidad_type: 'Articulo', origen_entidad_id: @articulo.id,
      key: 'costo_ventas').update_all(cuenta_contable_id: costo_nuevo)

    nota = devolver(factura, despachos.first)
    assert_equal 7, @articulo.reload.existencia
    assert_equal 70, SaldoInventarioValorizado.find(@articulo.id).valor_funcional
    gl = qa_gl('nota_credito_venta', nota)
    assert_equal @inventario, gl.find_by!(rol_contable: 'inventario').cuenta_contable_auxiliar_id
    assert_equal @costo, gl.find_by!(rol_contable: 'costo_ventas').cuenta_contable_auxiliar_id
    assert_equal [10, 10], [gl.find_by!(rol_contable: 'inventario').valor_debito_decimal, gl.find_by!(rol_contable: 'costo_ventas').valor_credito_decimal]
    cancel = ActionController::Parameters.new(id: nota.id, idempotency_key: SecureRandom.uuid, motivo_anulacion: 'QA')
    r = Nota.anular_nota(cancel)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    assert_equal 6, @articulo.reload.existencia
    assert_equal 60, SaldoInventarioValorizado.find(@articulo.id).valor_funcional
    espejo = qa_gl('nota_credito_venta_reversion', nota)
    assert_equal @inventario, espejo.find_by!(rol_contable: 'inventario').cuenta_contable_auxiliar_id
    assert_equal 10, espejo.find_by!(rol_contable: 'costo_ventas').valor_debito_decimal
    assert Nota.anular_nota(cancel).status_valid
    assert_not CabeceraConduce.revertir(despachos.first.cabecera_conduce,
      { fecha_efectiva: Date.current.to_s, motivo: 'QA', request_key: SecureRandom.uuid }, actor: @actor).status_valid
  end

  test 'despacho sin contabilidad reconoce costo directo al facturar con contabilidad activa' do
    preparar_conduce
    Thread.current[:has_contabilidad] = false
    r = despachar('sin-contabilidad')
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    d = CabeceraConduce.order(:id).last.detalle_conduces.sole
    assert_equal false, d.contabilidad_habilitada_snapshot
    assert_equal 8, @articulo.reload.existencia
    assert_not ContabilizacionAutomatica.exists?(origen_type: 'DetalleConduce', origen_id: d.id)
    Thread.current[:has_contabilidad] = true
    factura = facturar([[d.id, 2]], 'directo')
    asignacion = AsignacionConduceFactura.find_by!(detalle_conduce_id: d.id)
    assert_equal 'al_facturar_directo', asignacion.modo_cogs
    gl = qa_gl('factura_venta_costo_conduce_independiente_directo', asignacion)
    assert_equal [20, 20], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal)]
    assert_equal @inventario, gl.find_by!(rol_contable: 'inventario').cuenta_contable_auxiliar_id
    assert_equal @costo, gl.find_by!(rol_contable: 'costo_ventas').cuenta_contable_auxiliar_id
    assert_equal 8, @articulo.reload.existencia
    nota = devolver(factura, d)
    assert_equal 9, @articulo.reload.existencia, "nota=#{nota.id} wac=#{MovimientoInventarioValorizado.where(origen_type: 'Nota', origen_id: nota.id).pluck(:tipo, :cantidad_base).inspect} fisico=#{MovimientosInventario.where(origen_type: 'Nota', origen_id: nota.id).pluck(:evento, :cantidad_en_unidades).inspect}"
    assert_equal 10, qa_gl('nota_credito_venta', nota).find_by!(rol_contable: 'costo_ventas').valor_credito_decimal
  end

  private

  def limpiar_cache_tipos_nota
    %i[@credito @credito_electronica].each do |ivar|
      TiposNotasId.remove_instance_variable(ivar) if TiposNotasId.instance_variable_defined?(ivar)
    end
  end

  def preparar_conduce
    @tipo = TipoFactura.find_by!(key: 'venta_credito').id
    tipo = qa_insert(TipoArticulo, descripcion: 'Bien QA', tipo: TipoArticuloType.venta_normal)
    @articulo = Articulo.find(qa_insert(Articulo, tipo_articulo_id: tipo, nombre: "Bien #{@token}",
      codigo: "B#{@token}", estado: true, existencia: 0, costo_principal: 10, precio_principal: 20, medida: 'Unidad'))
    @costo = qa_account(qa_insert(GrupoCuenta, descripcion: 'Costo QA', grupo: 5, origen: 'D', tipo: 'N', estado: true), 'D', 'N', 'COSTO')
    @inventario = qa_account(@asset, 'D', 'R', 'INV')
    @transitoria = qa_account(@asset, 'D', 'R', 'TRANS')
    @cfg_inv = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: 'inventario', descripcion: 'Inventario',
      cuenta_contable_id: CuentaContable.find(@inventario).cuenta_control_id, has_individual: true, has_comun: false)
    @cfg_costo = qa_insert(ConfiguracionEntidadCuenta, entidad: 'articulo', key: 'costo_ventas', descripcion: 'Costo',
      cuenta_contable_id: CuentaContable.find(@costo).cuenta_control_id, has_individual: true, has_comun: false)
    { 'inventario' => [@inventario, @cfg_inv], 'costo_ventas' => [@costo, @cfg_costo] }.each do |key, (account, cfg)|
      qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Articulo',
        origen_entidad_id: @articulo.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: account, key: key, is_comun: false)
    end
    @costeo = ConfiguracionInventarioCosteo.create!(singleton_key: 'principal', revision: 1,
      itbis_recuperable: 'separar_credito_fiscal', cargos_indirectos: 'registrar_como_gasto',
      devoluciones_compra: 'revertir_costo_origen', devoluciones_venta: 'revertir_costo_origen',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
      evento_salida_factura_adelantada: 'al_facturar', cogs_conduce_independiente: 'al_facturar')
    @opening = Inventario::Apertura.new
    apertura = @opening.crear!(atributos: { fecha_corte: Date.current.to_s, request_key: 'opening', detalles: [{
      articulo_id: @articulo.id, cantidad_base: '10', costo_unitario_funcional: '10', existencia_snapshot: '0',
      articulo_updated_at_snapshot: @articulo.updated_at.iso8601(6) }] }, actor: @actor)
    @opening.aprobar!(apertura: apertura, request_key: 'opening-approve', actor: @actor)
    qa_insert(TipoFactura, key: 'conduce', descripcion: 'Conduce QA', referencia: '09', serie: 'normal').tap do |id|
      qa_insert(SecuenciaFactura, tipo_factura_id: id, secuencia: 0)
    end
    qa_template('conduce_independiente_costo_diferido', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'mercancia_entregada_no_facturada', cuenta_contable_id: @transitoria },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'detalle', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: @cfg_inv }
    ])
    qa_template('factura_venta_costo_conduce_independiente', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'documento', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'costo_ventas', configuracion_entidad_cuenta_id: @cfg_costo },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'documento', selector_tipo: 'cuenta_origen',
        selector_key: 'mercancia_entregada_no_facturada' }
    ])
    qa_template('factura_venta_costo_conduce_independiente_directo', [
      { lado: 'debito', importe_key: 'valor_funcional', ambito: 'documento', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'costo_ventas', configuracion_entidad_cuenta_id: @cfg_costo },
      { lado: 'credito', importe_key: 'valor_funcional', ambito: 'documento', selector_tipo: 'entidad_configurada',
        selector_entidad: 'articulo', selector_key: 'inventario', configuracion_entidad_cuenta_id: @cfg_inv }
    ])
    qa_template('nota_credito_venta', %w[ingreso_ventas cuenta_por_cobrar costo_ventas inventario].map do |rol|
      { lado: %w[cuenta_por_cobrar costo_ventas].include?(rol) ? 'credito' : 'debito', importe_key: 'valor_funcional',
        ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: rol, omitir_si_cero: %w[costo_ventas inventario].include?(rol) }
    end)
    tipo_nota = qa_insert(TipoFactura, key: 'nota_de_credito', descripcion: 'Nota crédito QA', referencia: '04', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo_nota, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: tipo_nota, secuencia: 90_000_000, referencia: '04',
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.current.beginning_of_year,
      fecha_valida: Date.current.end_of_year, estado: true, usado: false)
    @tipo_nota = tipo_nota
  end

  def despachar(key)
    CabeceraConduce.create_update_conduce({ idempotency_key: key, cliente_id: @cliente.id,
      fecha_equivalente: Date.current.to_s, detalle_conduces: [{ articulo_id: @articulo.id, cantidad: 2,
        cantidad_en_unidades: 2, unidad: 'Unidad' }] }.with_indifferent_access)
  end

  def facturar_resultado(asignaciones, key)
    cantidad = asignaciones.sum(&:last)
    p = ActionController::Parameters.new(idempotency_key: key, FACTURA_DE: @tipo, tipo_factura_id: @tipo,
      tipo: 'venta', condicion: 'Crédito', fecha_equivalente: Date.current.to_s, cliente_id: @cliente.id,
      divisa_id: @local.id, total_factura: 100 * cantidad, itbis: 0, descuento: 0, Bruto: 100 * cantidad,
      balance: 100 * cantidad, detalle_facturas: [{ articulo_id: @articulo.id, codigo: @articulo.codigo, unidad: 'Unidad',
        cantidad: cantidad, cantidad_en_unidades: cantidad, total: 100 * cantidad, precio: 100, costo: 10,
        itbis: 0, descuento_valor: 0, asignaciones_conduces: asignaciones.map { |id, q| { detalle_conduce_id: id, cantidad_base: q } } }])
    CabeceraFactura.create_factura(p, true)
  end

  def facturar(asignaciones, key)
    r = facturar_resultado(asignaciones, key)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    CabeceraFactura.order(:id).last
  end

  def devolver(factura, despacho)
    detalle = factura.detalle_facturas.sole
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, cliente_id: @cliente.id,
      tipo_factura_id: @tipo_nota, serie: 'normal', fecha_equivalente: Date.current.to_s, bruto: 100, itbis: 0, total: 100,
      facturas_aplicadas: [{ cabecera_factura_id: factura.id, total: 100, detalles_facturas_notas: [{
        articulo_id: @articulo.id, detalle_factura_id: detalle.id, codigo: @articulo.codigo, unidad: 'Unidad',
        cantidad: 1, cantidad_origin: detalle.cantidad, cantidad_en_unidades: 1, itbis: 0, itbis_real: 0,
        descuento: 0, descuento_real: 0, precio: 100, precio_real: 100, costo: 10, total: 100,
        asignaciones_despachos: [{ detalle_conduce_id: despacho.id, cantidad_base: 1 }] }] }])
    r = Nota.create_nota(p)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    id = r.get_data && (r.get_data[:id] || r.get_data['id'])
    assert id.present?, "Respuesta sin nota: #{r.get_data.inspect} #{r.get_msgs.to_a.inspect}"
    Nota.find(id)
  end
end
