require 'test_helper'

class ContabilidadAsientosAutomaticosGeneradorTest < ActiveSupport::TestCase
  Linea = Struct.new(:orden, :concepto, :importe_key, :lado, :selector_tipo)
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
    assert_raises(Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError) do
      @generator.proponer(plantilla: @plantilla, fecha: Date.new(2026, 11, 26), **@args.merge(importes: { total: '125.40', otro_total: '120' }))
    end
  end
end
