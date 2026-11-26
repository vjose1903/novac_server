require 'test_helper'

class ContabilidadAsientosAutomaticosGeneradorTest < ActiveSupport::TestCase
  Linea = Struct.new(:orden, :concepto, :importe_key, :lado, :selector_tipo, :ambito, :omitir_si_cero)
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
      { cuenta: cuentas.fetch(linea.orden), entidad_cuenta: RegistroEntidad.new(linea.orden == 1) }
    end
  end
  ResolutorPorArticulo = Struct.new(:cuentas) do
    def resolver(_linea, contexto)
      articulo = contexto[:entidad] || contexto['entidad']
      cuenta = articulo ? cuentas.fetch(articulo.id) : cuentas.fetch(:documento)
      { cuenta: cuenta, entidad_cuenta: articulo ? RegistroEntidad.new(true) : nil }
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
    primera = @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args)
    segunda = @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args)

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

  test 'la clave idempotente ignora fecha y versión, pero el fingerprint detecta el cambio' do
    primera = @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args)
    @plantilla.version = 3
    segunda = @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 12, 1), **@args)
    tercera = @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 12, 1), **@args.merge(revision: 2))

    assert_equal primera[:idempotency_key], segunda[:idempotency_key]
    assert_not_equal primera[:fingerprint], segunda[:fingerprint]
    assert_not_equal segunda[:idempotency_key], tercera[:idempotency_key]
  end

  test 'rechaza una plantilla fuera de vigencia o inactiva' do
    @plantilla.vigente_hasta = Date.new(2026, 10, 31)

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 1), **@args)
    end
  end

  test 'rechaza importes ausentes, inválidos o una propuesta desbalanceada' do
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: {}))
    end

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: { total: 'abc' }))
    end

    @plantilla.lineas_plantillas_asientos_automaticos.last.importe_key = 'otro_total'
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: { total: '125.40', otro_total: '120' }))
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

  private

  def plantilla_con_lineas(*lineas)
    Plantilla.new('venta', 2, Date.new(2026, 1, 1), nil, true, lineas)
  end

  def proponer_con_factura(generator, plantilla, detalles_persistidos, **args)
    factura_id = args[:origen_id] || @args[:origen_id]
    factura = FacturaPersistida.new(factura_id, DetalleCollection.new(detalles_persistidos))
    CabeceraFactura.stub(:find_by, factura) do
      generator.proponer(plantilla: plantilla, **args)
    end
  end

  def detalle_persistido(id, articulo_id, total, descuento: '0', itbis: '0', factura_id: 91)
    articulo = Articulo.new(id: articulo_id)
    articulo.define_singleton_method(:persisted?) { true }
    articulo.define_singleton_method(:has_changes_to_save?) { false }
    detalle = DetalleFactura.new(
      id: id, cabecera_factura_id: factura_id, total: BigDecimal(total),
      descuento_valor: BigDecimal(descuento), itbis: BigDecimal(itbis)
    )
    detalle.articulo = articulo
    detalle.define_singleton_method(:persisted?) { true }
    detalle.define_singleton_method(:has_changes_to_save?) { false }
    detalle
  end
end
