require_relative '../../../support/contabilidad_fx_test_helper'

class ContabilidadAsientosAutomaticosGeneradorTest < ActiveSupport::TestCase
  Linea = Struct.new(:orden, :concepto, :importe_key, :lado, :selector_tipo, :ambito, :omitir_si_cero) do
    def rol_contable_semantico(*) = nil
  end
  Plantilla = Struct.new(:key, :version, :vigente_desde, :vigente_hasta, :estado,
    :lineas_plantillas_asientos_automaticos) do
    def validar_completa!
      true
    end
  end
  Cuenta = Struct.new(:id, :cuenta_control_id)
  RegistroEntidad = Struct.new(:is_comun)
  Resolutor = Struct.new(:cuentas) do
    def resolver(linea, _contexto)
      comun = linea.orden == 1
      { cuenta: cuentas.fetch(linea.orden), entidad_cuenta: RegistroEntidad.new(comun), cuenta_comun: comun }
    end
  end
  ResolutorPorArticulo = Struct.new(:cuentas) do
    def resolver(linea, contexto)
      return { cuenta: cuentas.fetch(:documento), entidad_cuenta: nil, cuenta_comun: false } unless linea.selector_tipo == 'entidad_configurada'

      articulo = contexto[:entidad] || contexto['entidad']
      { cuenta: cuentas.fetch(articulo.id), entidad_cuenta: RegistroEntidad.new(true), cuenta_comun: true }
    end
  end
  DetalleCollection = Struct.new(:rows) do
    def includes(*) = self
    def to_a = rows
  end
  FacturaPersistida = Struct.new(:id, :detalle_facturas) do
    def persisted? = true
  end

  def setup
    @plantilla = Plantilla.new(
      'venta', 2, Date.new(2026, 1, 1), nil, true,
      [
        Linea.new(1, 'Cuenta por cobrar', 'total', 'debito', 'entidad_configurada'),
        Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija')
      ]
    )
    @generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: Resolutor.new({ 1 => Cuenta.new(10, 1), 2 => Cuenta.new(20, 2) })
    )
    @args = {
      evento_key: 'factura_emitida', origen_type: 'CabeceraFactura', origen_id: 91, revision: 1,
      importes: { total: '125.40' },
      contexto: {
        tercero: { type: 'Cliente', id: 9 }, origen_detalle: { type: 'DetalleFactura', id: 15 },
        entidad: { type: 'Articulo', id: 7 }
      }
    }
  end

  test 'genera una propuesta balanceada y una clave idempotente determinística' do
    primera = proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 26), **@args)
    segunda = proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 26), **@args)

    assert_equal BigDecimal('125.40'), primera[:total_debito]
    assert_equal primera[:total_debito], primera[:total_credito]
    assert_equal primera[:idempotency_key], segunda[:idempotency_key]
    assert_equal primera[:fingerprint], segunda[:fingerprint]
    assert_equal [10, 20], primera[:lineas].map { |linea| linea[:cuenta_contable_auxiliar_id] }
    assert_equal 91, primera[:lineas].first[:origen_id]
    assert_equal true, primera[:lineas].first[:cuenta_comun]
    assert_equal ['Cliente', 9, 'DetalleFactura', 15], primera[:lineas].first.values_at(:tercero_type, :tercero_id, :origen_detalle_type, :origen_detalle_id)
    assert_equal ['Articulo', 7], primera[:lineas].first.values_at(:entidad_type, :entidad_id)
  end

  test 'invierte débitos y créditos por línea antes de validar el balance sin cambiar cuentas ni roles' do
    linea_cuenta = Linea.new(1, 'Banco', 'total', 'debito', 'entidad_configurada')
    linea_ganancia = Linea.new(2, 'Ganancia', 'total', 'credito', 'cuenta_fija')
    linea_cuenta.define_singleton_method(:rol_contable_semantico) { |*| 'banco_ganancia_revaluacion_fx' }
    linea_ganancia.define_singleton_method(:rol_contable_semantico) { |*| 'ganancia_revaluacion_fx' }
    plantilla = Plantilla.new('revaluacion_bancaria_fx', 4, Date.new(2026, 1, 1), nil, true,
      [linea_cuenta, linea_ganancia])
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: Resolutor.new({ 1 => Cuenta.new(410, 41), 2 => Cuenta.new(420, 42) })
    )

    propuesta = generator.proponer(
      plantilla: plantilla, fecha: Date.new(2026, 11, 30),
      evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria',
      origen_id: 91, revision: 2, importes: { total: '100.00' },
      contexto: { invertir_asiento: true }
    )

    assert_equal BigDecimal('100.00'), propuesta[:total_debito]
    assert_equal propuesta[:total_debito], propuesta[:total_credito]
    assert_equal [410, 420], propuesta[:lineas].map { |linea| linea[:cuenta_contable_auxiliar_id] }
    assert_equal ['credito', 'debito'], propuesta[:lineas].map { |linea| linea[:valor_credito].present? ? 'credito' : 'debito' }
    assert_equal ['banco_ganancia_revaluacion_fx', 'ganancia_revaluacion_fx'],
      propuesta[:lineas].map { |linea| linea[:rol_contable] }
  end

  test 'la clave idempotente ignora fecha y versión, pero el fingerprint detecta el cambio' do
    primera = proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 26), **@args)
    @plantilla.version = 3
    segunda = proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 12, 1), **@args)
    tercera = proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 12, 1), **@args.merge(revision: 2))

    assert_equal primera[:idempotency_key], segunda[:idempotency_key]
    assert_not_equal primera[:fingerprint], segunda[:fingerprint]
    assert_not_equal segunda[:idempotency_key], tercera[:idempotency_key]
  end

  test 'la simulación de borrador no genera clave idempotente ni fingerprint' do
    propuesta = proponer_sin_contexto_detalles(
      @generator, @plantilla, fecha: Date.new(2026, 11, 26), previsualizacion: true, **@args
    )

    assert_not propuesta.key?(:idempotency_key)
    assert_not propuesta.key?(:fingerprint)
  end

  test 'rechaza una plantilla fuera de vigencia o inactiva' do
    @plantilla.vigente_hasta = Date.new(2026, 10, 31)

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 1), **@args)
    end
  end

  test 'rechaza importes ausentes, inválidos o una propuesta desbalanceada' do
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: {}))
    end

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: { total: 'abc' }))
    end

    @plantilla.lineas_plantillas_asientos_automaticos.last.importe_key = 'otro_total'
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_sin_contexto_detalles(@generator, @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: { total: '125.40', otro_total: '120' }))
    end
  end

  test 'expande reglas por detalle usando cuenta por artículo y preserva trazabilidad' do
    primera = detalle_persistido(101, 11, '10.00')
    segunda = detalle_persistido(102, 22, '20.00')
    plantilla = plantilla_con_lineas(
      Linea.new(1, 'Inventario', 'total', 'debito', 'entidad_configurada', 'detalle', false),
      Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({
        11 => Cuenta.new(110, 10), 22 => Cuenta.new(220, 20), documento: Cuenta.new(300, 30)
      })
    )

    propuesta = proponer_con_factura(generator, plantilla, [primera, segunda], **@args.merge(
        importes: { total: '30.00' },
        contexto: { tercero: { type: 'Cliente', id: 9 }, detalles: [primera, segunda] }
      ))

    assert_equal [110, 220, 300], propuesta[:lineas].map { |linea| linea[:cuenta_contable_auxiliar_id] }
    assert_equal [101, 102, nil], propuesta[:lineas].map { |linea| linea[:origen_detalle_id] }
    assert_equal [11, 22, nil], propuesta[:lineas].map { |linea| linea[:entidad_id] }
    assert_equal [['Cliente', 9], ['Cliente', 9], ['Cliente', 9]],
      propuesta[:lineas].map { |linea| linea.values_at(:tercero_type, :tercero_id) }
    assert_equal [BigDecimal('10'), BigDecimal('20')], propuesta[:lineas].first(2).map { |linea| linea[:valor_debito] }
    assert_equal BigDecimal('30'), propuesta[:total_debito]
  end

  test 'excluye devoluciones no defectuosas en detalle y conserva líneas regulares y defectuosas' do
    regular = detalle_persistido(301, 11, '10.00')
    devuelto = detalle_persistido(302, 22, '7.00', is_devuelto: true, is_defectuoso: false)
    devuelto_defectuoso = detalle_persistido(303, 33, '5.00', is_devuelto: true, is_defectuoso: true)
    plantilla = plantilla_con_lineas(
      Linea.new(1, 'Inventario', 'total', 'debito', 'entidad_configurada', 'detalle', false),
      Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({
        11 => Cuenta.new(110, 10), 22 => Cuenta.new(220, 20), 33 => Cuenta.new(330, 30), documento: Cuenta.new(400, 40)
      })
    )

    propuesta = proponer_con_factura(generator, plantilla, [regular, devuelto, devuelto_defectuoso], **@args.merge(
        importes: { total: '15.00' },
        contexto: { tercero: { type: 'Cliente', id: 9 }, detalles: [regular, devuelto, devuelto_defectuoso] }
      ))

    assert_equal [301, 303, nil], propuesta[:lineas].map { |linea| linea[:origen_detalle_id] }
    assert_equal [BigDecimal('10'), BigDecimal('5')], propuesta[:lineas].first(2).map { |linea| linea[:valor_debito] }
    assert_equal BigDecimal('15'), propuesta[:total_debito]
    assert_equal propuesta[:total_debito], propuesta[:total_credito]
  end

  test 'rechaza una factura compuesta solo por devoluciones no defectuosas antes de generar líneas de documento' do
    primero = detalle_persistido(304, 11, '10.00', is_devuelto: true, is_defectuoso: false)
    segundo = detalle_persistido(305, 22, '5.00', is_devuelto: true, is_defectuoso: false)
    plantilla = plantilla_con_lineas(
      Linea.new(1, 'Débito de venta', 'total', 'debito', 'cuenta_fija', 'documento', false),
      Linea.new(2, 'Crédito de venta', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: Resolutor.new({ 1 => Cuenta.new(10, 1), 2 => Cuenta.new(20, 2) })
    )

    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [primero, segundo], **@args.merge(
          importes: { total: '15.00' }
        ))
    end

    assert_includes error.message, 'nota de crédito'
  end

  test 'omite descuentos por detalle con importe cero cuando la regla es opcional' do
    detalle = detalle_persistido(103, 11, '10.00', descuento: '0')
    plantilla = plantilla_con_lineas(
      Linea.new(1, 'Venta', 'total', 'debito', 'entidad_configurada', 'detalle', false),
      Linea.new(2, 'Descuento', 'descuento_valor', 'debito', 'entidad_configurada', 'detalle', true),
      Linea.new(3, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({ 11 => Cuenta.new(110, 10), documento: Cuenta.new(300, 30) })
    )

    propuesta = proponer_con_factura(generator, plantilla, [detalle], **@args.merge(
        importes: { total: '10.00' }, contexto: { detalles: [detalle] }
      ))

    assert_equal ['Venta', 'Ingreso'], propuesta[:lineas].map { |linea| linea[:concepto] }
    assert_equal [1, 2], propuesta[:lineas].map { |linea| linea[:orden] }
    assert_equal BigDecimal('10'), propuesta[:total_debito]
    assert_equal propuesta[:total_debito], propuesta[:total_credito]
  end

  test 'una regla obligatoria rechaza importe cero y detalle modificado' do
    plantilla = plantilla_con_lineas(Linea.new(1, 'Inventario', 'total', 'debito', 'cuenta_fija', 'detalle', false))
    generator = Contabilidad::AsientosAutomaticos::Generador.new(cuenta_resolver: ResolutorPorArticulo.new({}))
    detalle_cero = detalle_persistido(109, 11, '0')
    detalle_modificado = detalle_persistido(110, 11, '5')
    detalle_modificado.define_singleton_method(:has_changes_to_save?) { true }

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [detalle_cero], **@args.merge(contexto: { detalles: [detalle_cero] }))
    end
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [detalle_modificado], **@args.merge(contexto: { detalles: [detalle_modificado] }))
    end
  end

  test 'rechaza fuentes no permitidas y detalles que no sean registros persistidos del servidor' do
    plantilla = plantilla_con_lineas(Linea.new(1, 'Costo', 'costo', 'debito', 'cuenta_fija', 'detalle', false))
    generator = Contabilidad::AsientosAutomaticos::Generador.new(cuenta_resolver: ResolutorPorArticulo.new({}))

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [detalle_persistido(104, 11, '5')], **@args.merge(contexto: { detalles: [detalle_persistido(104, 11, '5')] }))
    end

    plantilla.lineas_plantillas_asientos_automaticos.first.importe_key = 'total'
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [], **@args.merge(contexto: { detalles: [{ id: 104, total: 5 }] }))
    end
  end

  test 'rechaza detalles de otra factura, origen ajeno y colección vacía' do
    plantilla = plantilla_con_lineas(Linea.new(1, 'Por detalle', 'total', 'debito', 'cuenta_fija', 'detalle', false))
    generator = Contabilidad::AsientosAutomaticos::Generador.new(cuenta_resolver: ResolutorPorArticulo.new({}))

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [detalle_persistido(107, 11, '5', factura_id: 92)], **@args.merge(contexto: { detalles: [detalle_persistido(107, 11, '5', factura_id: 92)] }))
    end
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [], **@args.merge(origen_type: 'CabeceraConduce', contexto: { detalles: [detalle_persistido(108, 11, '5')] }))
    end
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [], **@args.merge(contexto: { detalles: [] }))
    end
  end

  test 'requiere IDs únicos y el conjunto completo de detalles persistidos de la factura' do
    plantilla = plantilla_con_lineas(Linea.new(1, 'Por detalle', 'total', 'debito', 'cuenta_fija', 'detalle', false))
    generator = Contabilidad::AsientosAutomaticos::Generador.new(cuenta_resolver: ResolutorPorArticulo.new({}))
    primero = detalle_persistido(111, 11, '5')
    segundo = detalle_persistido(112, 22, '7')

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [primero], **@args.merge(contexto: { detalles: [primero, primero] }))
    end
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [primero, segundo], **@args.merge(contexto: { detalles: [primero] }))
    end
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla, [], **@args.merge(contexto: { detalles: [primero] }))
    end
  end

  test 'valida el balance después de expandir todos los detalles' do
    plantilla = plantilla_con_lineas(
      Linea.new(1, 'Por detalle', 'total', 'debito', 'entidad_configurada', 'detalle', false),
      Linea.new(2, 'Total documento', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({ 11 => Cuenta.new(110, 10), 22 => Cuenta.new(220, 20), documento: Cuenta.new(300, 30) })
    )

    assert_raises(Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError) do
      proponer_con_factura(generator, plantilla, [detalle_persistido(105, 11, '10'), detalle_persistido(106, 22, '15')], **@args.merge(
          importes: { total: '30.00' },
          contexto: { detalles: [detalle_persistido(105, 11, '10'), detalle_persistido(106, 22, '15')] }
        ))
    end
  end

  test 'resuelve bases derivadas con las fuentes explícitas permitidas' do
    resolver = Contabilidad::AsientosAutomaticos::ImporteResolver.new

    assert_equal BigDecimal('82'), resolver.resolver(
      key: 'base_neta', importes: { total: '100', itbis: '18', descuento_valor: '5' }, orden: 1
    )
    assert_equal BigDecimal('87'), resolver.resolver(
      key: 'base_bruta', importes: { total: '100', itbis: '18', descuento_valor: '5' }, orden: 2
    )
  end

  test 'detalle opcional interpreta ITBIS y descuento nulos como cero y omite sus líneas' do
    detalle = detalle_persistido(306, 11, '10.00', descuento: nil, itbis: nil)
    plantilla = plantilla_con_lineas(
      Linea.new(1, 'Venta', 'total', 'debito', 'entidad_configurada', 'detalle', false),
      Linea.new(2, 'ITBIS', 'itbis', 'debito', 'entidad_configurada', 'detalle', true),
      Linea.new(3, 'Descuento', 'descuento_valor', 'debito', 'entidad_configurada', 'detalle', true),
      Linea.new(4, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({ 11 => Cuenta.new(110, 10), documento: Cuenta.new(300, 30) })
    )

    propuesta = proponer_con_factura(generator, plantilla, [detalle], **@args.merge(
        importes: { total: '10.00' }, contexto: { detalles: [detalle] }
      ))

    assert_equal ['Venta', 'Ingreso'], propuesta[:lineas].map { |linea| linea[:concepto] }
    assert_equal BigDecimal('10'), propuesta[:total_debito]
    assert_equal propuesta[:total_debito], propuesta[:total_credito]
  end

  test 'bases derivadas de detalle tratan ITBIS y descuento nulos como cero solo si la línea es opcional' do
    detalle = detalle_persistido(307, 11, '10.00', descuento: nil, itbis: nil)
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({ 11 => Cuenta.new(110, 10), documento: Cuenta.new(300, 30) })
    )

    %w[base_neta base_bruta].each do |fuente|
      plantilla = plantilla_con_lineas(
        Linea.new(1, fuente, fuente, 'debito', 'entidad_configurada', 'detalle', true),
        Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
      )
      propuesta = proponer_con_factura(generator, plantilla, [detalle], **@args.merge(
          importes: { total: '10.00' }, contexto: { detalles: [detalle] }
        ))

      assert_equal BigDecimal('10'), propuesta[:lineas].first[:valor_debito], "#{fuente} opcional"
      assert_equal propuesta[:total_debito], propuesta[:total_credito]
    end

    plantilla_obligatoria = plantilla_con_lineas(
      Linea.new(1, 'Base neta', 'base_neta', 'debito', 'entidad_configurada', 'detalle', false),
      Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_con_factura(generator, plantilla_obligatoria, [detalle], **@args.merge(
          importes: { total: '10.00' }, contexto: { detalles: [detalle] }
        ))
    end
  end

  test 'nil de total en detalle y nil de importe de documento nunca se convierten en cero' do
    detalle = detalle_persistido(308, 11, nil, descuento: nil, itbis: nil)
    plantilla_detalle = plantilla_con_lineas(
      Linea.new(1, 'Total detalle', 'total', 'debito', 'entidad_configurada', 'detalle', true),
      Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    generator = Contabilidad::AsientosAutomaticos::Generador.new(
      cuenta_resolver: ResolutorPorArticulo.new({ 11 => Cuenta.new(110, 10), documento: Cuenta.new(300, 30) })
    )

    assert_raises(
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError
    ) do
      proponer_con_factura(generator, plantilla_detalle, [detalle], **@args.merge(
          importes: { total: '10.00' }, contexto: { detalles: [detalle] }
        ))
    end

    plantilla_documento = plantilla_con_lineas(
      Linea.new(1, 'ITBIS documento', 'itbis', 'debito', 'cuenta_fija', 'documento', true),
      Linea.new(2, 'Ingreso', 'total', 'credito', 'cuenta_fija', 'documento', false)
    )
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      proponer_sin_contexto_detalles(generator, plantilla_documento, fecha: Date.new(2026, 11, 26), **@args.merge(
          importes: { total: '10.00', itbis: nil }
        ))
    end
  end

  private

  def plantilla_con_lineas(*lineas)
    Plantilla.new('venta', 2, Date.new(2026, 1, 1), nil, true, lineas)
  end

  def proponer_con_factura(generator, plantilla, detalles_persistidos, **args)
    factura_id = args[:origen_id] || @args[:origen_id]
    factura = FacturaPersistida.new(factura_id, DetalleCollection.new(detalles_persistidos))
    fecha = args.delete(:fecha) || Date.new(2026, 11, 26)
    CabeceraFactura.stub(:find_by, factura) do
      generator.proponer(plantilla: plantilla, fecha: fecha, **args)
    end
  end

  def proponer_sin_contexto_detalles(generator, plantilla, **args)
    factura_id = args[:origen_id] || @args[:origen_id]
    detalle = detalle_persistido(999, 7, '125.40', factura_id: factura_id)
    proponer_con_factura(generator, plantilla, [detalle], **args)
  end

  def detalle_persistido(id, articulo_id, total, descuento: '0', itbis: '0', factura_id: 91, is_devuelto: false, is_defectuoso: false)
    articulo = Articulo.new(id: articulo_id)
    articulo.define_singleton_method(:persisted?) { true }
    articulo.define_singleton_method(:has_changes_to_save?) { false }
    detalle = DetalleFactura.new(
      id: id, cabecera_factura_id: factura_id, total: decimal_nulo(total),
      descuento_valor: decimal_nulo(descuento), itbis: decimal_nulo(itbis),
      is_devuelto: is_devuelto, is_defectuoso: is_defectuoso
    )
    detalle.articulo = articulo
    detalle.define_singleton_method(:persisted?) { true }
    detalle.define_singleton_method(:has_changes_to_save?) { false }
    detalle
  end

  def decimal_nulo(valor)
    valor.nil? ? nil : BigDecimal(valor.to_s)
  end
end
