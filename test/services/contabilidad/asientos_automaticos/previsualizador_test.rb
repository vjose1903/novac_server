require 'test_helper'

class ContabilidadAsientosAutomaticosPrevisualizadorTest < ActiveSupport::TestCase
  Detalles = Struct.new(:rows) do
    def includes(*) = self
    def to_a = rows
  end

  class GeneradorPrueba
    attr_reader :argumentos

    def proponer(**argumentos)
      @argumentos = argumentos
      {
        lineas: [{
          orden: 1, concepto: 'Venta', cuenta_contable_auxiliar_id: 40,
          valor_debito: BigDecimal('20.00'), valor_credito: nil,
          cuenta_comun: true, tercero_type: 'Cliente', tercero_id: 12,
          entidad_type: 'Articulo', entidad_id: 9,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: 22
        }],
        total_debito: BigDecimal('20.00'), total_credito: BigDecimal('20.00'),
        idempotency_key: 'no-exponer', fingerprint: 'no-exponer'
      }
    end
  end

  setup do
    @tercero = Cliente.new(id: 12, nombre: 'Cliente prueba', apellido: 'Uno')
    @tercero.define_singleton_method(:persisted?) { true }
    @factura = CabeceraFactura.new(
      id: 91, estado: true, tipo: 'venta', is_nota: false, devuelta: 0,
      fecha_equivalente: Date.new(2026, 11, 26), total_factura: 20.0, itbis: 3.0, descuento: 1.0,
      Bruto: 18.0, pre_factura: 53
    )
    @factura.define_singleton_method(:persisted?) { true }
    @factura.tipo_factura = TipoFactura.new(key: 'venta_contado')
    @factura.cliente = @tercero
    articulo = Articulo.new(id: 9, nombre: 'Artículo prueba')
    @detalle = DetalleFactura.new(
      id: 22, articulo_id: 9, cantidad: 2, total: 20.0, itbis: 3.0, descuento_valor: 1.0,
      is_devuelto: false, is_defectuoso: false
    )
    @detalle.articulo = articulo
    @factura.define_singleton_method(:detalle_facturas) { Detalles.new([@detalle]) }
    @plantilla = PlantillaAsientoAutomatico.new(
      id: 4, key: 'factura_venta', version: 2, estado: false,
      publicada_at: nil, vigente_desde: Date.new(2026, 1, 1)
    )
    @cuenta = CuentaContable.new(id: 40, codigo: '401-01', descripcion: 'Ventas')
    @generador = GeneradorPrueba.new
    @preview = Contabilidad::AsientosAutomaticos::Previsualizador.new(generador: @generador)
  end

  test 'deriva datos desde factura, muestra bloqueo de borrador y no expone identidad idempotente' do
    @preview.stub(:estado_periodo, { id: 2, estado: 'abierto', abierto: true, mensaje: nil }) do
      CuentaContable.stub(:find, @cuenta) do
        resultado = assert_no_difference('ContabilizacionAutomatica.count') do
          assert_no_difference('CabezaAsientoContable.count') do
            @preview.previsualizar(plantilla: @plantilla, factura: @factura)
          end
        end

        assert_equal 'factura_venta', @generador.argumentos[:evento_key]
        assert_equal Date.new(2026, 11, 26), @generador.argumentos[:fecha]
        assert_equal({ total: 20.0, itbis: 3.0, descuento_valor: 1.0 }, @generador.argumentos[:importes])
        assert_equal @tercero, @generador.argumentos.dig(:contexto, :tercero)
        assert_equal true, @generador.argumentos[:previsualizacion]
        assert_equal false, resultado[:puede_contabilizar]
        assert_includes resultado[:bloqueo], 'debe publicarse'
        assert_equal 'abierto', resultado.dig(:periodo, :estado)
        assert_equal '401-01', resultado.dig(:lineas, 0, :codigo)
        assert_equal 'Artículo prueba', resultado.dig(:lineas, 0, :origen_detalle, :articulo)
        assert_equal '20.0', resultado[:total_debito]
        assert_not resultado.key?(:idempotency_key)
        assert_not resultado.key?(:fingerprint)
      end
    end
  end

  test 'una plantilla publicada y vigente puede contabilizarse si su mes está abierto' do
    @plantilla.estado = true
    @plantilla.publicada_at = Time.current

    @preview.stub(:estado_periodo, { id: 2, estado: 'abierto', abierto: true, mensaje: nil }) do
      CuentaContable.stub(:find, @cuenta) do
        resultado = @preview.previsualizar(plantilla: @plantilla, factura: @factura)
        assert_equal true, resultado[:puede_contabilizar]
        assert_nil resultado[:bloqueo]
      end
    end
  end

  test 'devuelve bloqueo legible si el período o mes está cerrado' do
    @plantilla.estado = true
    @plantilla.publicada_at = Time.current
    @preview.stub(:estado_periodo, { id: 2, estado: 'mes_cerrado', abierto: false, mensaje: 'El mes está cerrado.' }) do
      CuentaContable.stub(:find, @cuenta) do
        resultado = @preview.previsualizar(plantilla: @plantilla, factura: @factura)
        assert_not resultado[:puede_contabilizar]
        assert_equal 'El mes está cerrado.', resultado[:bloqueo]
      end
    end
  end

  test 'rechaza documentos que no sean factura de venta o compra válida' do
    @factura.tipo = 'cotizacion'
    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.evento_key_para!(@factura)
    end
    assert_includes error.message, 'Cotizaciones'

    @factura.tipo = 'venta'
    @factura.tipo_factura.key = 'nota_de_credito'
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.evento_key_para!(@factura)
    end
  end

  test 'rechaza una plantilla cuya clave no coincide con el evento derivado de la factura' do
    @plantilla.key = 'factura_compra'

    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.previsualizar(plantilla: @plantilla, factura: @factura)
    end

    assert_includes error.message, 'no corresponde al evento factura_venta'
    assert_nil @generador.argumentos
  end

  test 'rechaza importes históricos de cabecera inconsistentes con detalles persistidos y Bruto' do
    @factura.total_factura = 22.0

    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.previsualizar(plantilla: @plantilla, factura: @factura)
    end

    assert_includes error.message, 'La suma de los totales de líneas no coincide con total_factura.'
    assert_nil @generador.argumentos

    @factura.total_factura = 20.0
    @factura.Bruto = 20.0
    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.previsualizar(plantilla: @plantilla, factura: @factura)
    end
    assert_includes error.message, 'Bruto debe ser igual a total_factura + descuento - itbis.'
  end

  test 'rechaza factura de compra sin suplidor persistido y pre-factura' do
    @factura.tipo = 'compra'
    @factura.tipo_factura.key = 'compra'
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.previsualizar(plantilla: @plantilla, factura: @factura)
    end

    @factura.tipo = 'venta'
    @factura.tipo_factura.key = 'pre_venta'
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @preview.evento_key_para!(@factura)
    end
  end

  test 'resuelve estado del período desde la fecha equivalente, incluyendo ambigüedad y mes cerrado' do
    fecha = Date.new(2026, 11, 26)
    mes = Mes::Label.byNumber(fecha.month)
    periodo = Struct.new(:id, :fecha_inicio, :fecha_cierre, :detalle_periodo_fiscal).new(
      3, Date.new(2026, 1, 1), Date.new(2026, 12, 31), { mes => true }
    )
    scope = Struct.new(:rows) do
      def where(*) = self
      def to_a = rows
    end

    PeriodoFiscal.stub(:where, scope.new([periodo])) do
      assert_equal 'abierto', @preview.send(:estado_periodo, fecha)[:estado]
    end

    periodo.detalle_periodo_fiscal[mes] = false
    PeriodoFiscal.stub(:where, scope.new([periodo])) do
      assert_equal 'mes_cerrado', @preview.send(:estado_periodo, fecha)[:estado]
    end

    PeriodoFiscal.stub(:where, scope.new([periodo, periodo])) do
      assert_equal 'periodos_ambiguos', @preview.send(:estado_periodo, fecha)[:estado]
    end
  end
end
