require 'test_helper'
require 'minitest/mock'
require 'ostruct'

class NotaCreditoCompraFxTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'posting no físico conecta el generador y aplica CxP dentro del circuito' do
    note = nota(detalles: [])
    plantilla = OpenStruct.new(id: 18)
    propuesta = { lineas: [] }
    asiento = OpenStruct.new(id: 71)
    generator = Object.new
    generator.define_singleton_method(:proponer) { |**attrs| propuesta.replace(attrs); propuesta }
    persistidor = Object.new
    persistidor.define_singleton_method(:procesar) { |**| asiento }
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new

    with_locked_context(note) do
      service.stub(:validar_nota!, nil) do
        service.stub(:plantilla_vigente!, plantilla) do
          service.stub(:registrar_devoluciones_fisicas!, {}) do
            service.stub(:diferencia_wac_historica!, BigDecimal('0')) do
              Contabilidad::AsientosAutomaticos::Generador.stub(:new, generator) do
                Contabilidad::AsientosAutomaticos::Persistidor.stub(:new, persistidor) do
                  Contabilidad::RegistrarNotaCreditoCompraCxpFx.stub(:call, ->(nota_id:) { assert_equal note.id, nota_id }) do
                    assert_same asiento, service.procesar!(nota: note, usuario_creador_id: 5)
                  end
                end
              end
            end
          end
        end
      end
    end

    assert_equal Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx::EVENTO_KEY, propuesta[:evento_key]
    assert_equal note.id, propuesta[:origen_id]
    assert_equal BigDecimal('580.0'), propuesta.dig(:importes, :total)
    assert_equal BigDecimal('0'), propuesta.dig(:importes, :diferencia_wac_debito)
  end

  test 'una NC después de un pago parcial usa el saldo CxP residual y rechaza sobreaplicar' do
    service = Contabilidad::RegistrarNotaCreditoCompraCxpFx.new(nota_id: 32)
    fecha = Date.new(2026, 12, 10)
    origen = OpenStruct.new(importe_divisa: BigDecimal('100'), importe_funcional: BigDecimal('5800'))
    pago = OpenStruct.new(evento: 'pago', fecha_operacion: fecha, lado: 'debito',
      importe_divisa: BigDecimal('30'), importe_funcional: BigDecimal('1740'))
    relation = Object.new
    relation.define_singleton_method(:where) { |*| self }
    relation.define_singleton_method(:not) { |*| self }
    relation.define_singleton_method(:order) { |*| self }
    relation.define_singleton_method(:lock) { self }
    relation.define_singleton_method(:to_a) { [pago] }
    invoice = OpenStruct.new(id: 23, balance: BigDecimal('70'))
    note = OpenStruct.new(fecha_equivalente: fecha)
    service.instance_variable_set(:@factura, invoice)
    service.instance_variable_set(:@nota, note)

    PartidaCuentaPagarDivisa.stub(:where, relation) do
      saldo_divisa, saldo_funcional = service.send(:saldo_actual!, origen)

      assert_equal BigDecimal('70'), saldo_divisa
      assert_equal BigDecimal('4060'), saldo_funcional
      assert_nothing_raised do
        service.send(:validar_importe_disponible!,
          importe_divisa: BigDecimal('20'), importe_funcional: BigDecimal('1160'),
          saldo_divisa: saldo_divisa, saldo_funcional: saldo_funcional)
      end

      error_divisa = assert_raises(Contabilidad::RegistrarNotaCreditoCompraCxpFx::Error) do
        service.send(:validar_importe_disponible!,
          importe_divisa: BigDecimal('71'), importe_funcional: BigDecimal('4118'),
          saldo_divisa: saldo_divisa, saldo_funcional: saldo_funcional)
      end
      assert_includes error_divisa.message, 'saldo extranjero abierto'

      error_funcional = assert_raises(Contabilidad::RegistrarNotaCreditoCompraCxpFx::Error) do
        service.send(:validar_importe_disponible!,
          importe_divisa: BigDecimal('70'), importe_funcional: BigDecimal('4060.01'),
          saldo_divisa: saldo_divisa, saldo_funcional: saldo_funcional)
      end
      assert_includes error_funcional.message, 'valor funcional abierto'

      error_pagada = assert_raises(Contabilidad::RegistrarNotaCreditoCompraCxpFx::Error) do
        service.send(:validar_importe_disponible!,
          importe_divisa: BigDecimal('20'), importe_funcional: BigDecimal('1160'),
          saldo_divisa: BigDecimal('0'), saldo_funcional: BigDecimal('0'))
      end
      assert_includes error_pagada.message, 'saldo extranjero abierto'
    end
  end

  test 'una diferencia de devolución WAC requiere el rol fijo explícito del contador' do
    note = nota(detalles: [])
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new
    plantilla = OpenStruct.new(lineas_plantillas_asientos_automaticos: [])

    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      service.send(:validar_roles_diferencia_wac!, plantilla, BigDecimal('2.50'))
    end

    assert_includes error.errores.join(' '), 'diferencia_wac_debito'
    assert_equal 32, note.id
  end

  test 'la diferencia WAC prorratea el débito histórico cuando la devolución es parcial' do
    detail = OpenStruct.new(id: 44, detalle_factura_id: 21, cantidad_base: BigDecimal('2'),
      cantidad_base_origen_snapshot: BigDecimal('10'))
    note = nota(detalles: [detail])
    movement = OpenStruct.new(valor_funcional: BigDecimal('25'))
    line = OpenStruct.new(valor_debito: BigDecimal('100'), valor_credito: BigDecimal('0'))
    lines = Object.new
    lines.define_singleton_method(:where) { |**| [line] }
    posting = OpenStruct.new(cabeza_asiento_contable: OpenStruct.new(detalles_asientos_contables: lines))
    posting.define_singleton_method(:procesada_historicamente?) { true }
    relation = Object.new
    relation.define_singleton_method(:find_by) { |**| posting }
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new

    ContabilizacionAutomatica.stub(:includes, relation) do
      assert_equal BigDecimal('5'),
        service.send(:diferencia_wac_historica!, note, detail.id => movement)
    end
  end

  test 'la diferencia WAC bloquea cantidades de devolución superiores al snapshot original' do
    detail = OpenStruct.new(id: 44, detalle_factura_id: 21, cantidad_base: BigDecimal('11'),
      cantidad_base_origen_snapshot: BigDecimal('10'))
    note = nota(detalles: [detail])
    line = OpenStruct.new(valor_debito: BigDecimal('100'), valor_credito: BigDecimal('0'))
    lines = Object.new
    lines.define_singleton_method(:where) { |**| [line] }
    posting = OpenStruct.new(cabeza_asiento_contable: OpenStruct.new(detalles_asientos_contables: lines))
    posting.define_singleton_method(:procesada_historicamente?) { true }
    relation = Object.new
    relation.define_singleton_method(:find_by) { |**| posting }
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new

    ContabilizacionAutomatica.stub(:includes, relation) do
      assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
        service.send(:diferencia_wac_historica!, note, detail.id => OpenStruct.new(valor_funcional: BigDecimal('120')))
      end
    end
  end

  test 'el replay de un posting procesado no vuelve a generar asiento ni devolución' do
    note = nota(detalles: [])
    asiento = OpenStruct.new(id: 91)
    posting = OpenStruct.new(cabeza_asiento_contable: asiento)
    posting.define_singleton_method(:procesada_historicamente?) { true }
    servicio = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new
    relation = Object.new
    relation.define_singleton_method(:find_by) { |**| posting }
    partidas = Object.new
    partidas.define_singleton_method(:find_by) { |**| Object.new }

    with_locked_context(note, posting_relation: relation, partida_relation: partidas) do
      servicio.stub(:registrar_devoluciones_fisicas!, ->(*) { flunk 'no debe repetir WAC/stock' }) do
        assert_same asiento, servicio.procesar!(nota: note, usuario_creador_id: 5)
      end
    end
  end

  test 'una devolución física pasa el snapshot WAC y su diferencial al generador' do
    detail = OpenStruct.new(id: 44, importe_base: BigDecimal('10'), importe_total: BigDecimal('10'),
      importe_itbis: BigDecimal('0'), importe_descuento: BigDecimal('0'), tasa_factura_snapshot: BigDecimal('58'))
    note = nota(detalles: [detail])
    movimiento = OpenStruct.new(valor_funcional: BigDecimal('12.5'))
    plantilla = OpenStruct.new(id: 19)
    propuesta = {}
    generator = Object.new
    generator.define_singleton_method(:proponer) { |**attrs| propuesta.replace(attrs); propuesta }
    persistidor = Object.new
    persistidor.define_singleton_method(:procesar) { |**| :posted }
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new

    with_locked_context(note, posting_relation: empty_posting_relation, partida_relation: nil) do
      service.stub(:validar_nota!, nil) do
        service.stub(:plantilla_vigente!, plantilla) do
          service.stub(:registrar_devoluciones_fisicas!, { detail.id => movimiento }) do
            service.stub(:diferencia_wac_historica!, BigDecimal('2.5')) do
              service.stub(:validar_roles_diferencia_wac!, nil) do
                Contabilidad::AsientosAutomaticos::Generador.stub(:new, generator) do
                  Contabilidad::AsientosAutomaticos::Persistidor.stub(:new, persistidor) do
                    Contabilidad::RegistrarNotaCreditoCompraCxpFx.stub(:call, ->(**) {}) do
                      assert_equal :posted, service.procesar!(nota: note, usuario_creador_id: 5)
                    end
                  end
                end
              end
            end
          end
        end
      end
    end

    importe_detalle = propuesta.dig(:importes_por_detalle, "DetalleNotaCreditoCompra:#{detail.id}")
    assert_equal BigDecimal('12.5'), importe_detalle[:wac_devolucion_compra]
    assert_equal BigDecimal('2.5'), propuesta.dig(:importes, :diferencia_wac_debito)
    assert_equal BigDecimal('0'), propuesta.dig(:importes, :diferencia_wac_credito)
  end

  test 'el registro físico usa costo WAC fuente y guarda movimiento de existencia vinculado' do
    articulo = OpenStruct.new(id: 66, existencia: 4)
    fuente = OpenStruct.new(tipo: 'compra', direccion: 'entrada', articulo_id: articulo.id,
      costo_unitario_funcional: BigDecimal('58'), origen_type: 'CabeceraFactura', origen_id: 23,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: 21, cantidad_base: 4)
    detalle = OpenStruct.new(id: 44, articulo_id: articulo.id, cantidad_base: BigDecimal('2'),
      naturaleza: 'devolucion_fisica', detalle_factura_id: 21, unidad_origen_snapshot: 'Unidad',
      detalle_factura: OpenStruct.new(articulo_id: articulo.id),
      movimiento_wac_devolucion: nil, movimiento_inventario_valorizado: fuente)
    detalle.define_singleton_method(:update!) { |attrs| @wac_id = attrs.fetch(:movimiento_wac_devolucion).id }
    nota = nota(detalles: [detalle])
    nota.id = 32
    nota.define_singleton_method(:fecha_equivalente) { Date.new(2026, 12, 10) }
    actor = OpenStruct.new(id: 5)
    configuracion = OpenStruct.new(devoluciones_compra: 'revertir_costo_origen')
    wac = OpenStruct.new(id: 101, valor_funcional: BigDecimal('116'))
    wac_inputs = nil
    stock_inputs = nil
    result = nil
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new
    article_relation = Object.new
    article_relation.define_singleton_method(:find) { |*| articulo }
    saldo_relation = Object.new
    saldo_relation.define_singleton_method(:find_by) { |**| OpenStruct.new(cantidad_base: 4) }

    Inventario::Ledger.stub(:lock!, nil) do
      Inventario::CompraValorizada.stub(:bloquear_configuracion_para_transaccion!, configuracion) do
        User.stub(:find, actor) do
          Articulo.stub(:lock, article_relation) do
            SaldoInventarioValorizado.stub(:lock, saldo_relation) do
              Inventario::LedgerValorizado.stub(:registrar!, ->(**attrs) { wac_inputs = attrs; OpenStruct.new(movimiento: wac) }) do
                Inventario::MovimientoFisico.stub(:aplicar, ->(**attrs) { stock_inputs = attrs; OpenStruct.new(status_valid: true, get_msgs: []) }) do
                  result = service.send(:registrar_devoluciones_fisicas!, nota, actor.id)
                end
              end
            end
          end
        end
      end
    end

    assert_equal wac, result.fetch(detalle.id)
    assert_equal 'devolucion_compra', wac_inputs[:tipo]
    assert_equal 'salida', wac_inputs[:direccion]
    assert_equal BigDecimal('58'), wac_inputs[:costo_unitario_funcional]
    assert_equal BigDecimal('116'), wac_inputs[:valor_funcional_snapshot]
    assert_equal wac.id, detalle.instance_variable_get(:@wac_id)
    assert_equal 'nota_credito_compra_devolucion', stock_inputs[:evento]
    assert_equal nota.id, stock_inputs[:origen].id
    assert_equal detalle.id, stock_inputs[:detalle_origen].id
  end

  test 'la plantilla sin cuenta WAC de ajuste bloquea la devolución no histórica' do
    line = OpenStruct.new(rol_contable_semantico: 'diferencia_wac_debito', selector_tipo: 'cuenta_fija',
      cuenta_contable: OpenStruct.new(estado: true, is_control: false))
    plantilla = OpenStruct.new(lineas_plantillas_asientos_automaticos: [line])
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new

    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      service.send(:validar_roles_diferencia_wac!, plantilla, BigDecimal('-1.25'))
    end
  end

  test 'el poster obtiene el lock global CxP antes de bloquear nota y factura' do
    note = nota(detalles: [])
    events = []
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new
    with_locked_context(note, events: events) do
      service.stub(:validar_nota!, nil) do
        service.stub(:plantilla_vigente!, ->(*) { raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['sin plantilla'] }) do
          assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
            service.procesar!(nota: note, usuario_creador_id: 5)
          end
        end
      end
    end

    assert_equal [:inventory, :advisory, :note_lock, :invoice_lock, :advisory], events.map(&:first)
    assert_equal Contabilidad::RegistrarNotaCreditoCompraCxpFx::LOCK_GLOBAL, events.second.last
  end

  test 'la reversa física bloquea si hubo movimiento de existencia posterior' do
    fecha = Date.new(2026, 12, 10)
    wac = OpenStruct.new(id: 101, articulo_id: 66, fecha_efectiva: fecha, cantidad_base: 2, reverso: nil)
    wac.define_singleton_method(:persisted?) { true }
    fisico = OpenStruct.new(id: 201, articulo_id: 66, fecha_efectiva: fecha, cantidad_en_unidades: 2, reversa: nil)
    fisico.define_singleton_method(:persisted?) { true }
    detalle = OpenStruct.new(id: 44, detalle_factura: OpenStruct.new(articulo_id: 66), movimiento_wac_devolucion: wac,
      unidad_origen_snapshot: 'Unidad', detalle_factura_id: 21)
    detalles = Object.new
    detalles.define_singleton_method(:where) { |**| self }
    detalles.define_singleton_method(:order) { |*| [detalle] }
    nota = OpenStruct.new(id: 32, detalles: detalles)
    movements_by_origin = Object.new
    movements_by_origin.define_singleton_method(:find_by) { |**| fisico }
    later_movement = OpenStruct.new(id: 202)
    later_movements = Object.new
    later_movements.define_singleton_method(:where) { |*args, **kwargs| self }
    later_movements.define_singleton_method(:order) { |*args| self }
    later_movements.define_singleton_method(:lock) { self }
    later_movements.define_singleton_method(:to_a) { [fisico, later_movement] }
    service = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new

    MovimientosInventario.stub(:lock, movements_by_origin) do
      MovimientosInventario.stub(:where, later_movements) do
        Inventario::LedgerValorizado.stub(:revertir_lote!, ->(**) { flunk 'no debe revertir WAC con actividad física posterior' }) do
          error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
            service.send(:revertir_devoluciones_fisicas!, nota, fecha: Date.new(2026, 12, 11), actor: OpenStruct.new(id: 5))
          end
          assert_includes error.errores.join(' '), 'movimientos físicos posteriores'
        end
      end
    end
  end

  test 'la reversa de dos líneas del mismo artículo compensa en orden inverso al registro' do
    fecha = Date.new(2026, 12, 10)
    wacs = [101, 102].map do |id|
      OpenStruct.new(id: id, articulo_id: 66, fecha_efectiva: fecha, cantidad_base: 2, reverso: nil).tap do |row|
        row.define_singleton_method(:persisted?) { true }
        row.define_singleton_method(:reload) { self }
      end
    end
    fisicos = [201, 202].map do |id|
      OpenStruct.new(id: id, articulo_id: 66, fecha_efectiva: fecha.in_time_zone, cantidad_en_unidades: 2, reversa: nil).tap do |row|
        row.define_singleton_method(:persisted?) { true }
      end
    end
    detalles = wacs.each_with_index.map do |wac, i|
      OpenStruct.new(id: 44 + i, detalle_factura: OpenStruct.new(articulo_id: 66),
        movimiento_wac_devolucion: wac, unidad_origen_snapshot: 'Unidad', detalle_factura_id: 21 + i)
    end
    detalles_relation = Object.new
    detalles_relation.define_singleton_method(:where) { |**| self }
    detalles_relation.define_singleton_method(:order) { |*| detalles }
    nota = OpenStruct.new(id: 32, detalles: detalles_relation)
    por_origen = Object.new
    por_origen.define_singleton_method(:find_by) { |**attrs| fisicos.fetch(attrs.fetch(:origen_detalle_id) - 44) }
    sufijo = Object.new
    [:where, :order, :lock].each { |method| sufijo.define_singleton_method(method) { |*args, **kwargs| self } }
    sufijo.define_singleton_method(:to_a) { fisicos }
    eventos = []
    lote = lambda do |**args, &clave|
      assert_equal 'devolucion_compra', args.fetch(:tipo_esperado)
      assert_equal wacs, args.fetch(:movimientos)
      assert_equal ['nota-compra-wac-reversa:32:44', 'nota-compra-wac-reversa:32:45'], wacs.map(&clave)
      eventos << :wac
    end
    fisico_writer = lambda do |**args|
      eventos << args.fetch(:reversa_de).id
      OpenStruct.new(status_valid: true)
    end
    MovimientosInventario.stub(:lock, por_origen) do
      MovimientosInventario.stub(:where, sufijo) do
        Inventario::LedgerValorizado.stub(:revertir_lote!, lote) do
          Inventario::MovimientoFisico.stub(:aplicar, fisico_writer) do
            Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.send(
              :revertir_devoluciones_fisicas!, nota, fecha: fecha, actor: OpenStruct.new(id: 5)
            )
          end
        end
      end
    end
    assert_equal [:wac, 202, 201], eventos
  end

  private

  def nota(detalles:)
    OpenStruct.new(id: 32, cabecera_factura_id: 23, fecha_equivalente: Date.new(2026, 12, 10),
      importe_funcional_estimado: BigDecimal('580'), detalles: detalles, suplidor: OpenStruct.new(id: 8))
  end

  def empty_posting_relation
    relation = Object.new
    relation.define_singleton_method(:find_by) { |**| nil }
    relation
  end

  def with_locked_context(note, posting_relation: empty_posting_relation, partida_relation: nil, events: nil)
    note_relation = Object.new
    note_relation.define_singleton_method(:includes) { |*| self }
    note_relation.define_singleton_method(:find) { |*| note }
    invoice_relation = Object.new
    invoice_relation.define_singleton_method(:find) { |*| OpenStruct.new(id: note.cabecera_factura_id) }
    contabilizaciones = Object.new
    contabilizaciones.define_singleton_method(:find_by) { |**| posting_relation.find_by }

    note_lock = -> { events << [:note_lock] if events; note_relation }
    invoice_lock = -> { events << [:invoice_lock] if events; invoice_relation }
    advisory_lock = ->(key, **_options) { events << [:advisory, key] if events }
    Inventario::Ledger.stub(:lock!, -> { events << [:inventory] if events }) do
      NotaCreditoCompra.stub(:lock, note_lock) do
        CabeceraFactura.stub(:lock, invoice_lock) do
          ContabilizacionAutomatica.stub(:lock, contabilizaciones) do
            PartidaCuentaPagarDivisa.stub(:find_by, ->(**args) { partida_relation&.find_by(**args) }) do
              Contabilidad::AdvisoryLock.stub(:acquire!, advisory_lock) { yield }
            end
          end
        end
      end
    end
  end
end

class ReversionNotaCreditoCompraSnapshotTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  LINE = Struct.new(:cuenta_contable_auxiliar_id, :cuenta_contable_control_id, :valor_debito,
    :valor_credito, :rol_contable, :tercero_type, :tercero_id, :entidad_type, :entidad_id,
    :cuenta_comun, :forma_pago, :origen_type, :origen_id, :origen_detalle_type, :origen_detalle_id,
    :origen_detalle, keyword_init: true)

  test 'la firma de reversa conserva cuenta, dimensiones y origen e invierte ambos lados' do
    original = line(debito: '125.75', credito: nil)
    reverso = line(debito: nil, credito: '125.75')
    auditoria = ReversionNotaCreditoCompra.new

    assert_equal auditoria.send(:firmas, [original], invertir_lados: true),
      auditoria.send(:firmas, [reverso])

    reverso.entidad_id = 900
    refute_equal auditoria.send(:firmas, [original], invertir_lados: true),
      auditoria.send(:firmas, [reverso])
  end

  test 'el snapshot de detalle conserva la fuente física y sus valores funcionales originales' do
    detail = DetalleNotaCreditoCompra.new(
      id: 44, nota_credito_compra_id: 32, detalle_factura_id: 21, naturaleza: 'devolucion_fisica',
      codigo_origen_snapshot: 'A-1', descripcion_origen_snapshot: 'Artículo', unidad_origen_snapshot: 'Unidad',
      cantidad_documento: 2, cantidad_base: 2, cantidad_origen_snapshot: 10,
      cantidad_base_origen_snapshot: 10, importe_base_origen_snapshot: 100,
      importe_descuento_origen_snapshot: 0, importe_itbis_origen_snapshot: 0,
      importe_total_origen_snapshot: 100, importe_total_funcional_origen_snapshot: 5800,
      importe_itbis_funcional_origen_snapshot: 0, importe_descuento_funcional_origen_snapshot: 0,
      importe_base: 20, importe_descuento: 0, importe_itbis: 0, importe_otros: 0,
      importe_total: 20, tasa_factura_snapshot: 58, movimiento_inventario_valorizado_id: 8,
      movimiento_wac_devolucion_id: 9
    )
    linea = DetalleAsientoContable.new(origen_detalle: detail)

    snapshot = ReversionNotaCreditoCompra.new.send(:snapshot_detalle_origen, linea)

    assert_equal 'devolucion_fisica', snapshot['naturaleza']
    assert_equal BigDecimal('5800'), snapshot['importe_total_funcional_origen_snapshot'].to_d
    assert_equal 8, snapshot['movimiento_inventario_valorizado_id']
    assert_equal 9, snapshot['movimiento_wac_devolucion_id']
  end

  test 'el validador de reversa rechaza un asiento que no espejea cada línea histórica' do
    original = line(debito: '125.75', credito: nil)
    reverso = line(debito: nil, credito: '125.75')
    reverso.cuenta_contable_auxiliar_id = 102
    registro = ReversionNotaCreditoCompra.new(cabeza_asiento_original_id: 10, cabeza_asiento_reverso_id: 11)
    registro.define_singleton_method(:contabilizacion_automatica_original) { Object.new }
    registro.define_singleton_method(:contabilizacion_automatica_reversa) { Object.new }
    relation = Object.new
    relation.define_singleton_method(:to_a) { @rows }
    relation.define_singleton_method(:rows=) { |rows| @rows = rows }
    relation.rows = [original]
    reversa_relation = Object.new
    reversa_relation.define_singleton_method(:to_a) { @rows }
    reversa_relation.define_singleton_method(:rows=) { |rows| @rows = rows }
    reversa_relation.rows = [reverso]

    DetalleAsientoContable.stub(:where, ->(attrs) {
      attrs[:cabeza_asiento_contable_id].to_i == 10 ? relation : reversa_relation
    }) do
      registro.send(:asiento_reverso_espeja_todo_el_posting)
    end

    assert_includes registro.errors[:cabeza_asiento_reverso].join(' '), 'espejear todas las líneas GL originales'
  end

  private

  def line(debito:, credito:)
    LINE.new(
      cuenta_contable_auxiliar_id: 101, cuenta_contable_control_id: 10,
      valor_debito: debito, valor_credito: credito, rol_contable: 'inventario',
      tercero_type: 'Suplidor', tercero_id: 8, entidad_type: 'Articulo', entidad_id: 6,
      cuenta_comun: true, forma_pago: nil, origen_type: 'NotaCreditoCompra', origen_id: 32,
      origen_detalle_type: 'DetalleNotaCreditoCompra', origen_detalle_id: 44, origen_detalle: nil
    )
  end
end
