require 'test_helper'
require 'minitest/mock'
require 'ostruct'

class NotasCreditoCompraTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  SourceLine = Struct.new(:cabeza_asiento_contable)

  class SourceRelation
    def initialize(source)
      @source = source
    end

    def order(*)
      self
    end

    def last
      @source
    end
  end

  setup do
    uid = SecureRandom.uuid
    @actor = User.create!(
      uid: uid, provider: 'email', email: "nota-compra-#{uid}@example.test", usuario: "nota-compra-#{uid}",
      nombre: 'Compra', apellido: 'Test', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true, password: 'Password123!'
    )
    @suplidor = Suplidor.create!(nombre: "Suplidor #{uid}", direccion: 'Dirección de prueba', estado: true)
    @moneda_funcional = Divisa.create!(
      nombre: "DOP funcional #{uid}", simbolo: 'RD$', code: "DOP#{uid.first(6).upcase}",
      estado: true, is_principal: true, current_tasa: 1
    )
    @divisa = Divisa.create!(nombre: "USD #{uid}", simbolo: 'US$', code: 'USD', estado: true, is_principal: false)
    @tasa = TasaCambio.create!(divisa: @divisa, fecha_equivalente: Date.new(2026, 12, 10), valor: 58.0)
    tipo = TipoFactura.create!(descripcion: 'Compra crédito', key: "compra-#{uid}")
    @tipo_factura = tipo
    CabeceraFactura.insert!({
      tipo_factura_id: tipo.id, suplidor_id: @suplidor.id, user_id: @actor.id,
      numero_factura: 812_000 + rand(10_000), condicion: 'Crédito', estado: true, tipo: 'compra',
      divisa_id: @divisa.id, tasa_cambio_id: @tasa.id, tasa_aplicada: 58.0,
      tasa_fecha_aplicada: Date.new(2026, 12, 10), divisa_codigo_snapshot: 'USD',
      fecha_equivalente: Time.zone.parse('2026-12-10 12:00:00'), total_factura: 100.0,
      balance: 100.0,
      created_at: Time.current, updated_at: Time.current
    })
    @invoice = CabeceraFactura.order(:id).last
    asiento = Object.new
    asiento.define_singleton_method(:estado?) { true }
    asiento.define_singleton_method(:is_validated?) { true }
    @source = OpenStruct.new(
      importe_divisa: BigDecimal('100'), importe_funcional: BigDecimal('5800'),
      tasa_aplicada: BigDecimal('58'), divisa: @divisa, tasa_cambio: @tasa,
      divisa_codigo_snapshot: 'USD',
      detalle_asiento_contable: SourceLine.new(asiento)
    )
  end

  test 'captura de snapshots FX de compra no muta facturas fuera de su alcance' do
    invoice = CabeceraFactura.new(tipo: 'compra', condicion: 'Crédito')

    assert_nil Contabilidad::MonedaExtranjera::ImportesFacturaCompra.new.capturar!(factura: invoice)
    assert_nil invoice.total_divisa_decimal
    assert_nil invoice.total_funcional_decimal
  end

  test 'recepción persiste una captura pendiente y repite la misma clave sin duplicarla' do
    with_source do
      first = register
      replay = register

      assert_equal first.id, replay.id
      assert_equal 'pendiente_contabilizar', replay.estado
      assert_equal BigDecimal('580'), replay.importe_funcional_estimado
      assert_equal 1, NotaCreditoCompra.count
      assert_equal 1, NotaCreditoCompraReservaDocumento.count
      assert_equal 0, PartidaCuentaPagarDivisa.where(cabecera_factura_id: @invoice.id).count
    end
  end

  test 'la misma clave con otro fingerprint es un conflicto' do
    with_source do
      register
      error = assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) do
        register(importe_divisa: '11')
      end

      assert_includes error.message, 'idempotencia'
      assert_equal 1, NotaCreditoCompra.count
    end
  end

  test 'disposición auditable libera la reserva y permite reingresar el mismo número' do
    with_source do
      note = register(tipo_documento: 'electronico')
      disposition = Contabilidad::DisponerNotaCreditoCompra.call(
        nota_id: note.id,
        params: ActionController::Parameters.new({ request_key: 'dispose-1', fecha_disposicion: '2026-12-10', motivo: 'Captura incorrecta' }),
        actor: @actor
      )

      assert_equal note.id, disposition.nota_credito_compra_id
      assert_equal @actor.id, disposition.user_id
      assert_equal 'Captura incorrecta', disposition.motivo
      assert_equal 'electronico', note.reload.tipo_documento
      assert_equal 'pendiente_contabilizar', note.estado
      assert_equal 1, DisposicionNotaCreditoCompra.where(nota_credito_compra_id: note.id).count
      assert_empty NotaCreditoCompraReservaDocumento.where(nota_credito_compra_id: note.id)

      dto = NotasCreditoComprasController.new.send(:serializar, note.reload)
      assert_equal @invoice.numero_factura, dto.dig(:factura, :secuencia)
      assert_equal false, dto.dig(:disposicion_local, :anula_documento_externo)
      assert_equal 'no_aplicar_localmente', dto[:estado_captura]

      replacement = register(idempotency_key: 'capture-2')
      assert_not_equal note.id, replacement.id
      assert_equal note.numero_documento, replacement.numero_documento
      assert_equal 1, NotaCreditoCompraReservaDocumento.where(nota_credito_compra_id: replacement.id).count
    end
  end

  test 'un borrador activo bloquea pago FX y una captura dispuesta deja de bloquearlo' do
    with_source do
      note = register
      payment = Contabilidad::PagoSuplidorFx.new({})
      error = assert_raises(Contabilidad::PagoSuplidorFx::Error) do
        payment.send(:bloquear_nota_credito!, @invoice.id)
      end
      assert_includes error.message, 'pendiente de contabilizar'

      Contabilidad::DisponerNotaCreditoCompra.call(
        nota_id: note.id,
        params: ActionController::Parameters.new({ request_key: 'dispose-for-payment', fecha_disposicion: '2026-12-10', motivo: 'Captura incorrecta' }),
        actor: @actor
      )
      Nota.stub(:credit_note_pending_ids, []) do
        assert_nothing_raised { payment.send(:bloquear_nota_credito!, @invoice.id) }
      end
    end
  end

  test 'una devolución física parcial consistente acredita solo la proporción de la línea' do
    line = create_source_invoice_line

    assert_nothing_raised do
      prepare_detail_capture(line, cantidad: '5', base: '55', discount: '10', tax: '5')
    end
  end

  test 'una devolución física parcial no acredita más que la proporción de base' do
    line = create_source_invoice_line

    error = assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) do
      prepare_detail_capture(line, cantidad: '5', base: '56', discount: '10', tax: '5')
    end

    assert_includes error.message, 'proporción de cantidad devuelta'
  end

  test 'una devolución física completa puede acreditar el total histórico de la línea' do
    line = create_source_invoice_line

    assert_nothing_raised do
      prepare_detail_capture(line, cantidad: '10', base: '110', discount: '20', tax: '10')
    end
  end

  test 'una devolución física rechaza otros importes sin snapshot de origen' do
    line = create_source_invoice_line

    error = assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) do
      prepare_detail_capture(line, cantidad: '5', base: '55', discount: '10', tax: '5', other: '0.01')
    end

    assert_includes error.message, 'otros cargos'
  end

  test 'la captura reserva sobre el residual persistido después del débito CxP FX' do
    source = persist_cxp_opening!
    payment_movement = persist_payment_cxp_debit!(source, amount_fx: 30, amount_functional: 1740)
    @invoice.actualizar_balance_desde_subledger_cxp_fx!(balance: 70)

    with_open_period do
      first = register(importe_divisa: '20', idempotency_key: 'capture-residual-1')

      available_fx, available_functional = Contabilidad::RegistrarNotaCreditoCompra.new(
        params: ActionController::Parameters.new({}), actor: @actor
      ).send(:saldo_disponible, @invoice.reload, source)

      assert_equal BigDecimal('50'), available_fx
      assert_equal BigDecimal('2900'), available_functional
      assert payment_movement.persisted?
      assert_equal 'pago', payment_movement.evento
      assert_equal 'debito', payment_movement.lado
      assert_equal BigDecimal('30'), payment_movement.importe_divisa
      assert_equal BigDecimal('1740'), payment_movement.importe_funcional
      assert_equal 1, PartidaCuentaPagarDivisa.where(cabecera_factura_id: @invoice.id, evento: 'pago').count

      error = assert_raises(Contabilidad::RegistrarNotaCreditoCompra::Error) do
        register(importe_divisa: '51', numero_documento: 'NC-EXT-002', idempotency_key: 'capture-residual-over')
      end
      assert_includes error.message, 'excede el saldo FX disponible'
      assert_equal 1, NotaCreditoCompra.count
      assert_equal first.id, NotaCreditoCompra.first.id
    end
  end

  test 'la factura con ledger FX bloquea cambios arbitrarios y acepta solo el balance derivado' do
    source = persist_cxp_opening!
    assert_equal BigDecimal('100'), source.importe_divisa

    error = assert_raises(ActiveRecord::RecordNotSaved) do
      @invoice.update!(numero_factura: @invoice.numero_factura.to_i + 1)
    end
    assert_includes error.record.errors.full_messages.join(' '), 'partida CxP FX histórica'
    assert_raises(ActiveRecord::RecordNotSaved) { @invoice.update!(balance: 99) }
    assert_raises(ArgumentError) { @invoice.actualizar_balance_desde_subledger_cxp_fx!(balance: 99) }
    assert_raises(ArgumentError) do
      @invoice.actualizar_balance_desde_subledger_cxp_fx!(balance: 100, pagada: true)
    end
    assert_raises(ArgumentError) do
      @invoice.actualizar_balance_desde_subledger_cxp_fx!(balance: 100, pagada: false, fecha_completada: Date.current)
    end
    assert_equal 100.0, @invoice.reload.balance

    assert @invoice.actualizar_balance_desde_subledger_cxp_fx!(balance: 100)
    assert_equal 100.0, @invoice.reload.balance
  end

  test 'el lookup de política de pago FX usa el modelo raíz y no el servicio homónimo' do
    nominal_group = insert_test_row(GrupoCuenta,
      descripcion: 'Test namespace FX', grupo: 4, origen: 'C', tipo: 'N', estado: true)
    nominal_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Control namespace FX', codigo: "TNC-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'C', tipo: TipoGrupo.nominal, is_control: true, estado: true)
    gain = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Ganancia namespace FX', codigo: "TNG-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true,
      cuenta_control_id: nominal_control.id)
    loss = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Pérdida namespace FX', codigo: "TNL-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true,
      cuenta_control_id: nominal_control.id)
    configuration = insert_test_row(::ConfiguracionMonedaExtranjera,
      version: 990_000 + rand(9_000), vigente_desde: Date.new(2026, 1, 1), motivo: 'Fixture namespace FX',
      user_creacion_id: @actor.id, publicada_at: Time.current)
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: configuration.id, evento_key: 'pago_suplidor_fx',
      fuente_tasa: 'tasa_cambio_por_fecha', cuenta_ganancia_realizada_id: gain.id,
      cuenta_perdida_realizada_id: loss.id)
    service = Contabilidad::PagoSuplidorFx.new({})
    service.instance_variable_set(:@fecha, Date.new(2026, 12, 10))

    resolved_configuration, resolved_policy = service.send(:politica_vigente!)

    assert_equal configuration.id, resolved_configuration.id
    assert_equal 'pago_suplidor_fx', resolved_policy.evento_key
  end

  test 'piloto writer: pago FX, NC, reversas e idempotencia concilian CxP con GL' do
    skip 'El piloto integrado requiere NOVAC_PAGOS_SUPLIDOR_FX_HABILITADOS=true al iniciar el proceso de test.' unless
      Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    source = persist_real_cxp_opening!
    payment_fx_setup = prepare_payment_fx_writer!
    payment_request = {
      idempotency_key: SecureRandom.uuid,
      suplidor_id: @suplidor.id,
      fecha_equivalente: '2026-12-10',
      pago_factura_detalles: [{ cabecera_factura_id: @invoice.id, deposito: '30' }],
      metodos_de_pago: [{ forma_pago: 'Transferencia', monto: '30',
        cuenta_bancaria_id: payment_fx_setup.fetch(:bank_account).id,
        divisa_id: @divisa.id, tasa_cambio_id: @tasa.id }],
      tender_fx: { cuenta_bancaria_id: payment_fx_setup.fetch(:bank_account).id,
        divisa_id: @divisa.id, tasa_cambio_id: @tasa.id }
    }
    payment_service = pago_fx_service(payment_request)
    payment_response = payment_service.crear
    assert_instance_of Response, payment_response
    assert payment_response.status_valid, service_failure_diagnostic(payment_response, payment_service)
    payment = PagoFactura.find_by!(idempotency_key: payment_request[:idempotency_key])
    payment_movement = PartidaCuentaPagarDivisa.find_by!(pago_factura_id: payment.id, evento: 'pago')
    assert_equal BigDecimal('70'), @invoice.reload.balance.to_d
    assert_equal BigDecimal('30'), payment_movement.importe_divisa
    assert_equal BigDecimal('1740'), payment_movement.importe_funcional

    replay = pago_fx_service(payment_request).crear
    assert replay.status_valid
    assert_equal 1, PartidaCuentaPagarDivisa.where(pago_factura_id: payment.id, evento: 'pago').count

    note = register(
      idempotency_key: SecureRandom.uuid,
      numero_documento: 'NC-PILOTO-01', importe_divisa: '20',
      detalles: [{ detalle_factura_id: @source_detail.id, naturaleza: 'ajuste_no_fisico',
        importe_base: '20', importe_descuento: '0', importe_itbis: '0', importe_otros: '0' }]
    )
    assert_equal note.id, register(
      idempotency_key: note.idempotency_key,
      numero_documento: note.numero_documento, importe_divisa: '20',
      detalles: [{ detalle_factura_id: @source_detail.id, naturaleza: 'ajuste_no_fisico',
        importe_base: '20', importe_descuento: '0', importe_itbis: '0', importe_otros: '0' }]
    ).id
    assert_equal BigDecimal('70'), @invoice.reload.balance.to_d

    posting = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(
      nota: note, usuario_creador_id: @actor.id
    )
    assert posting.persisted?
    assert_equal 1, PartidaCuentaPagarDivisa.where(nota_credito_compra_id: note.id,
      evento: 'nota_credito_compra').count
    cxp_posting_line = posting.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_pagar_fx')
    assert_equal note.importe_funcional_estimado.to_d, cxp_posting_line.valor_debito.to_d
    assert_equal BigDecimal('0'), cxp_posting_line.valor_credito.to_d
    assert_historical_supplier_dimensions!(cxp_posting_line, source.detalle_asiento_contable)
    assert_equal BigDecimal('50'), @invoice.reload.balance.to_d
    assert_equal 0, MovimientoInventarioValorizado.where(
      articulo_id: @source_detail.articulo_id, origen_type: 'NotaCreditoCompra', origen_id: note.id
    ).count, 'El ajuste no físico no debe modificar el WAC.'
    replayed_posting = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(
      nota: note, usuario_creador_id: @actor.id
    )
    assert_equal posting.id, replayed_posting.id

    payment_reversal_request = {
      request_key: SecureRandom.uuid, fecha_efectiva: '2026-12-10', motivo: 'Reversa de prueba sintética'
    }
    blocked_payment_reversal = pago_fx_service(payment_reversal_request).revertir(payment.id)
    refute blocked_payment_reversal.status_valid
    assert_includes blocked_payment_reversal.get_msgs.to_a.join(' '), 'nota de crédito'

    note_reversal_request = {
      request_key: SecureRandom.uuid, fecha_efectiva: '2026-12-10', motivo: 'Reversa de prueba sintética'
    }
    note_reversal = Contabilidad::RevertirNotaCreditoCompraCxpFx.call(
      nota_id: note.id, params: ActionController::Parameters.new(note_reversal_request), actor: @actor
    )
    assert_equal 'reversa_nota_credito_compra', note_reversal.evento
    assert_equal BigDecimal('70'), @invoice.reload.balance.to_d
    replay_note_reversal = Contabilidad::RevertirNotaCreditoCompraCxpFx.call(
      nota_id: note.id, params: ActionController::Parameters.new(note_reversal_request), actor: @actor
    )
    assert_equal note_reversal.id, replay_note_reversal.id

    payment_reversal = pago_fx_service(payment_reversal_request).revertir(payment.id)
    assert payment_reversal.status_valid, payment_reversal.get_msgs.to_a.join(' ')
    assert_equal BigDecimal('100'), @invoice.reload.balance.to_d

    partidas = PartidaCuentaPagarDivisa.where(cabecera_factura_id: @invoice.id)
    assert_equal BigDecimal('100'), partidas.sum { |partida| partida.lado == 'credito' ? partida.importe_divisa : -partida.importe_divisa }
    assert_equal BigDecimal('5800'), partidas.sum { |partida| partida.lado == 'credito' ? partida.importe_funcional : -partida.importe_funcional }
    cxp_lines = DetalleAsientoContable.where(cuenta_contable_auxiliar_id: source.detalle_asiento_contable.cuenta_contable_auxiliar_id,
      tercero_type: 'Suplidor', tercero_id: @suplidor.id, rol_contable: 'cuenta_por_pagar')
      .or(DetalleAsientoContable.where(cuenta_contable_auxiliar_id: source.detalle_asiento_contable.cuenta_contable_auxiliar_id,
        tercero_type: 'Suplidor', tercero_id: @suplidor.id, rol_contable: 'cuenta_por_pagar_fx'))
    assert_equal BigDecimal('5800'), cxp_lines.sum { |linea| linea.valor_credito.to_d - linea.valor_debito.to_d }
    assert_equal 1, ReversionPagoFacturaDivisa.where(pago_factura_id: payment.id).count
  end

  test 'piloto writer: devolución física FX reduce y restaura WAC, existencia y CxP' do
    skip 'El piloto integrado requiere NOVAC_PAGOS_SUPLIDOR_FX_HABILITADOS=true al iniciar el proceso de test.' unless
      Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    source = persist_real_cxp_opening!
    payment_setup = prepare_payment_fx_writer!
    source_wac = MovimientoInventarioValorizado.find_by!(
      articulo_id: @source_detail.articulo_id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id, tipo: 'compra'
    )
    initial_inventory = @opening_inventory_balance
    assert_equal @source_detail.articulo_id, initial_inventory.articulo_id
    assert_equal BigDecimal('100'), source_wac.cantidad_base
    assert_equal BigDecimal('5800'), source_wac.valor_funcional
    assert_equal BigDecimal('100'), initial_inventory.cantidad_base
    assert_equal BigDecimal('5800'), initial_inventory.valor_funcional
    previous_current_user = Thread.current[:current_user]
    begin
      Thread.current[:current_user] = { id: @actor.id }
      payment_request = {
        idempotency_key: SecureRandom.uuid, suplidor_id: @suplidor.id,
        fecha_equivalente: '2026-12-10',
        pago_factura_detalles: [{ cabecera_factura_id: @invoice.id, deposito: '30' }],
        metodos_de_pago: [{ forma_pago: 'Transferencia', monto: '30',
          cuenta_bancaria_id: payment_setup.fetch(:bank_account).id,
          divisa_id: @divisa.id, tasa_cambio_id: @tasa.id }],
        tender_fx: { cuenta_bancaria_id: payment_setup.fetch(:bank_account).id,
          divisa_id: @divisa.id, tasa_cambio_id: @tasa.id }
      }
      payment_service = pago_fx_service(payment_request)
      payment_response = payment_service.crear
      assert_instance_of Response, payment_response
      assert payment_response.status_valid, service_failure_diagnostic(payment_response, payment_service)
      payment = PagoFactura.find_by!(idempotency_key: payment_request[:idempotency_key])
      assert_equal BigDecimal('70'), @invoice.reload.balance.to_d

      note = register(
        idempotency_key: SecureRandom.uuid, numero_documento: 'NC-PILOTO-FISICA-01', importe_divisa: '20',
        detalles: [{ detalle_factura_id: @source_detail.id, naturaleza: 'devolucion_fisica',
          cantidad_documento: '20', importe_base: '20', importe_descuento: '0',
          importe_itbis: '0', importe_otros: '0' }]
      )
      assert_equal BigDecimal('70'), @invoice.reload.balance.to_d

      posting = Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(
        nota: note, usuario_creador_id: @actor.id
      )
      assert posting.persisted?
      cxp_posting_line = posting.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_pagar_fx')
      assert_equal note.importe_funcional_estimado.to_d, cxp_posting_line.valor_debito.to_d
      assert_equal BigDecimal('0'), cxp_posting_line.valor_credito.to_d
      assert_historical_supplier_dimensions!(cxp_posting_line, source.detalle_asiento_contable)
      return_wac = MovimientoInventarioValorizado.find_by!(
        origen_type: 'NotaCreditoCompra', origen_id: note.id,
        tipo: 'devolucion_compra', direccion: 'salida'
      )
      return_stock = MovimientosInventario.find_by!(
        origen_type: 'NotaCreditoCompra', origen_id: note.id, evento: 'nota_credito_compra_devolucion'
      )
      assert_equal BigDecimal('80'), SaldoInventarioValorizado.find_by!(articulo_id: @source_detail.articulo_id).cantidad_base
      assert_equal BigDecimal('4640'), SaldoInventarioValorizado.find_by!(articulo_id: @source_detail.articulo_id).valor_funcional
      assert_equal BigDecimal('80'), @source_detail.articulo.reload.existencia.to_d
      assert_equal BigDecimal('50'), @invoice.reload.balance.to_d

      cxp_lines = DetalleAsientoContable.where(
        cuenta_contable_auxiliar_id: source.detalle_asiento_contable.cuenta_contable_auxiliar_id,
        tercero_type: 'Suplidor', tercero_id: @suplidor.id,
        rol_contable: %w[cuenta_por_pagar cuenta_por_pagar_fx]
      )
      assert_equal BigDecimal('2900'), cxp_lines.sum { |linea| linea.valor_credito.to_d - linea.valor_debito.to_d }
      inventory_line = posting.detalles_asientos_contables.find_by!(rol_contable: 'inventario')
      assert_equal BigDecimal('1160'), inventory_line.valor_credito.to_d
      assert_equal BigDecimal('1160'), return_wac.valor_funcional
      assert_equal BigDecimal('20'), return_stock.cantidad_en_unidades.to_d

      reversal_request = {
        request_key: SecureRandom.uuid, fecha_efectiva: '2026-12-10', motivo: 'Reversa de prueba física sintética'
      }
      reversal = Contabilidad::RevertirNotaCreditoCompraCxpFx.call(
        nota_id: note.id, params: ActionController::Parameters.new(reversal_request), actor: @actor
      )
      assert_equal 'reversa_nota_credito_compra', reversal.evento
      assert_equal BigDecimal('70'), @invoice.reload.balance.to_d
      assert_equal BigDecimal('100'), SaldoInventarioValorizado.find_by!(articulo_id: @source_detail.articulo_id).cantidad_base
      assert_equal BigDecimal('5800'), SaldoInventarioValorizado.find_by!(articulo_id: @source_detail.articulo_id).valor_funcional
      assert_equal BigDecimal('100'), @source_detail.articulo.reload.existencia.to_d
      assert return_wac.reload.reverso.present?
      assert return_stock.reload.reversa.present?
      assert_equal BigDecimal('4060'), cxp_lines.reload.sum { |linea| linea.valor_credito.to_d - linea.valor_debito.to_d }
      assert_equal 0, ReversionPagoFacturaDivisa.where(pago_factura_id: payment.id).count
    ensure
      Thread.current[:current_user] = previous_current_user
    end
  end

  test 'dos líneas físicas de la misma compra y artículo se revierten juntas' do
    skip 'El piloto integrado requiere NOVAC_PAGOS_SUPLIDOR_FX_HABILITADOS=true al iniciar el proceso de test.' unless
      Contabilidad::FeatureGateMonedaExtranjera::PAGOS_SUPLIDOR_FX_HABILITADOS

    persist_real_cxp_opening!(dos_lineas: true)
    prepare_payment_fx_writer! # Publica la plantilla de NC FX del piloto.
    lineas = @invoice.detalle_facturas.order(:id).to_a
    assert_equal 2, lineas.length
    assert_equal 1, lineas.map(&:articulo_id).uniq.length
    note = register(
      idempotency_key: SecureRandom.uuid, numero_documento: 'NC-PILOTO-MULTILINEA', importe_divisa: '20',
      detalles: lineas.map { |linea| { detalle_factura_id: linea.id, naturaleza: 'devolucion_fisica',
        cantidad_documento: '10', importe_base: '10', importe_descuento: '0', importe_itbis: '0', importe_otros: '0' } }
    )
    previous_current_user = Thread.current[:current_user]
    begin
      Thread.current[:current_user] = { id: @actor.id }
      Contabilidad::AsientosAutomaticos::NotaCreditoCompraFx.new.procesar!(nota: note, usuario_creador_id: @actor.id)
      articulo = lineas.first.articulo
      assert_equal 80.to_d, articulo.reload.existencia.to_d
      assert_equal 4640.to_d, SaldoInventarioValorizado.find_by!(articulo_id: articulo.id).valor_funcional
      assert_equal 80.to_d, @invoice.reload.balance.to_d
      originales = note.reload.detalles.map(&:movimiento_wac_devolucion)
      assert_equal 2, originales.length
      request = ActionController::Parameters.new(request_key: SecureRandom.uuid, fecha_efectiva: '2026-12-10', motivo: 'Reversa multilínea')
      reversa = Contabilidad::RevertirNotaCreditoCompraCxpFx.call(nota_id: note.id, params: request, actor: @actor)
      assert_equal 'reversa_nota_credito_compra', reversa.evento
      assert_equal 100.to_d, articulo.reload.existencia.to_d
      assert_equal 5800.to_d, SaldoInventarioValorizado.find_by!(articulo_id: articulo.id).valor_funcional
      assert_equal 100.to_d, @invoice.reload.balance.to_d
      assert originales.all? { |movimiento| movimiento.reload.reverso.present? }
      assert_equal 2, MovimientosInventario.where(origen_type: 'NotaCreditoCompra', origen_id: note.id,
        evento: 'nota_credito_compra_reversa').count
      replay = Contabilidad::RevertirNotaCreditoCompraCxpFx.call(nota_id: note.id, params: request, actor: @actor)
      assert_equal reversa.id, replay.id
    ensure
      Thread.current[:current_user] = previous_current_user
    end
  end

  private

  def register(overrides = {})
    params = {
      idempotency_key: 'capture-1', cabecera_factura_id: @invoice.id, suplidor_id: @suplidor.id,
      numero_documento: 'NC-EXT-001', tipo_documento: 'regular', fecha_documento: '2026-12-10',
      fecha_equivalente: '2026-12-10', importe_divisa: '10', descripcion: 'Ajuste de compra'
    }.merge(overrides)
    Contabilidad::RegistrarNotaCreditoCompra.call(
      params: ActionController::Parameters.new(params), actor: @actor
    )
  end

  def with_source
    original_where = PartidaCuentaPagarDivisa.method(:where)
    source = @source
    PartidaCuentaPagarDivisa.stub(:where, lambda { |*args, **kwargs|
      conditions = args.first || kwargs
      conditions = conditions.to_h.symbolize_keys if conditions.respond_to?(:to_h)
      if conditions[:evento] == 'factura'
        SourceRelation.new(source)
      else
        original_where.call(*args, **kwargs)
      end
    }) do
      PeriodoFiscal.stub(:with_open_period_for!, ->(_date) {}) { yield }
    end
  end

  def with_open_period
    PeriodoFiscal.stub(:with_open_period_for!, ->(_date) { @test_period }) { yield }
  end

  def assert_historical_supplier_dimensions!(line, historical_line)
    assert_equal [historical_line.tercero_type, historical_line.tercero_id],
      [line.tercero_type, line.tercero_id]
    assert_equal [historical_line.entidad_type, historical_line.entidad_id],
      [line.entidad_type, line.entidad_id]
    assert_equal ['Suplidor', @suplidor.id], [line.entidad_type, line.entidad_id]
  end

  # The integrated pilots begin at the same ordinary purchase writer used by
  # POST /cabecera_facturas. Keep this isolated from the synthetic invoice used
  # by the narrower unit tests above.
  def persist_real_cxp_opening!(dos_lineas: false)
    group = insert_test_row(GrupoCuenta, descripcion: 'Test CxP FX real', grupo: 2, origen: 'C', tipo: 'R', estado: true)
    control = insert_test_row(CuentaContable,
      grupo_cuenta_id: group.id, descripcion: 'Test CxP control real', codigo: "TRC-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'C', tipo: 'R', is_control: true, estado: true)
    auxiliary = insert_test_row(CuentaContable,
      grupo_cuenta_id: group.id, descripcion: 'Test CxP auxiliar real', codigo: "TRA-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: 'R', is_control: false, estado: true, cuenta_control_id: control.id)
    inventory_group = insert_test_row(GrupoCuenta, descripcion: 'Test inventario FX real', grupo: 1, origen: 'D', tipo: 'R', estado: true)
    inventory_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: inventory_group.id, descripcion: 'Test inventario control real', codigo: "TIR-C-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'D', tipo: 'R', is_control: true, estado: true)
    inventory_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: inventory_group.id, descripcion: 'Test inventario auxiliar real', codigo: "TIR-A-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: inventory_control.id)

    supplier_account_config = insert_test_row(ConfiguracionEntidadCuenta,
      entidad: 'suplidor', key: 'pagar', descripcion: 'CxP suplidor FX real', cuenta_contable_id: control.id,
      has_individual: true, has_comun: false)
    insert_test_row(EntidadCuentaContable,
      configuracion_entidad_cuenta_id: supplier_account_config.id, origen_entidad_type: 'Suplidor',
      origen_entidad_id: @suplidor.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: auxiliary.id,
      key: 'pagar', is_comun: false)

    apertura_key = "test-compra-fx-apertura-#{SecureRandom.uuid}"
    insert_test_row(AperturaInventario,
      estado: 'aprobada', fecha_corte: Date.new(2026, 1, 1), request_key: apertura_key,
      approval_request_key: "test-compra-fx-aprobacion-#{SecureRandom.uuid}",
      user_creador_id: @actor.id, user_aprobador_id: @actor.id,
      aprobada_at: Time.zone.parse('2026-01-01 00:00:00'))
    article_type = insert_test_row(TipoArticulo,
      descripcion: "Tipo de artículo compra FX real #{SecureRandom.hex(3)}", tipo: TipoArticuloType.venta_normal)
    article = insert_test_row(Articulo, tipo_articulo_id: article_type.id,
      nombre: "Artículo compra FX real #{SecureRandom.hex(3)}", estado: true, existencia: 0,
      costo_principal: 58, precio_principal: 100, medida: 'Unidad', vendido_en: 'Unidad')
    article.update_column(:created_at, Time.zone.parse('2026-01-02 12:00:00'))
    inventory_account_config = insert_test_row(ConfiguracionEntidadCuenta,
      entidad: 'articulo', key: 'inventario', descripcion: 'Inventario FX real', cuenta_contable_id: inventory_control.id,
      has_individual: true, has_comun: false)
    insert_test_row(TipoArticuloCuentaContable,
      origen_tipo_type: 'TipoArticulo', origen_tipo_id: article_type.id,
      configuracion_entidad_cuenta_id: inventory_account_config.id,
      cuenta_contable_control_id: inventory_control.id, cuenta_contable_auxiliar_id: inventory_account.id,
      key: 'inventario', entidad: 'articulo')
    insert_test_row(EntidadCuentaContable,
      configuracion_entidad_cuenta_id: inventory_account_config.id, origen_entidad_type: 'Articulo',
      origen_entidad_id: article.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: inventory_account.id,
      key: 'inventario', is_comun: false)

    insert_test_row(ConfiguracionInventarioCosteo,
      singleton_key: Inventario::ConfiguracionCosteo::SINGLETON_KEY,
      itbis_recuperable: 'separar_credito_fiscal', cargos_indirectos: 'registrar_como_gasto',
      devoluciones_compra: 'promedio_vigente', devoluciones_venta: 'promedio_vigente',
      compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores', inventario_negativo: 'bloquear',
      evento_salida_factura_adelantada: 'al_facturar', existencia_inicial_articulo: 'compra_inicial',
      revision: 1)

    purchase_template = create_published_test_template!('factura_compra_credito_extranjera', [
      { orden: 1, concepto: 'Inventario histórico', lado: 'debito', importe_key: 'valor_funcional',
        ambito: 'detalle', selector_tipo: 'entidad_configurada', selector_entidad: 'articulo',
        selector_key: 'inventario', configuracion_entidad_cuenta_id: inventory_account_config.id,
        omitir_si_cero: true },
      { orden: 2, concepto: 'CxP del suplidor', lado: 'credito', importe_key: 'total',
        ambito: 'documento', selector_tipo: 'entidad_configurada', selector_entidad: 'suplidor',
        selector_key: 'pagar', configuracion_entidad_cuenta_id: supplier_account_config.id,
        omitir_si_cero: false }
    ])
    purchase_template.validar_completa!

    purchase_type = TipoFacturaManagement.get_by_key(TiposFacturasKey.compra)
    purchase_type ||= insert_test_row(TipoFactura,
      descripcion: TiposFacturasDescripcion.compra, key: TiposFacturasKey.compra)
    unless SecuenciaFactura.exists?(tipo_factura_id: purchase_type.id)
      insert_test_row(SecuenciaFactura, tipo_factura_id: purchase_type.id, secuencia: 0)
    end
    @test_period = insert_test_row(PeriodoFiscal,
      fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true)
    insert_test_row(DetallePeriodoFiscal,
      periodo_fiscal_id: @test_period.id, enero: true, febrero: true, marzo: true, abril: true,
      mayo: true, junio: true, julio: true, agosto: true, septiembre: true,
      octubre: true, noviembre: true, diciembre: true)
    request_key = SecureRandom.uuid
    detalle_compra = lambda do |cantidad|
      { articulo_id: article.id, codigo: article.codigo || 'ITEM-FX', unidad: 'Unidad',
        cantidad: cantidad, cantidad_en_unidades: cantidad, total: cantidad, precio: '1', costo: '1',
        itbis: '0', descuento_valor: '0' }
    end
    params = ActionController::Parameters.new({
      idempotency_key: request_key, FACTURA_DE: purchase_type.id, tipo_factura_id: purchase_type.id,
      numero_comprobante: "TEST-COMPRA-FX-#{SecureRandom.hex(3)}",
      tipo: TiposFacturasDescripcion.compra.downcase, condicion: 'Crédito', fecha_equivalente: '2026-12-10',
      suplidor_id: @suplidor.id, divisa_id: @divisa.id,
      total_factura: '100', itbis: '0', descuento: '0', Bruto: '100', balance: '100',
      detalle_facturas: dos_lineas ? [detalle_compra.call('50'), detalle_compra.call('50')] : [detalle_compra.call('100')]
    })
    previous_current_user = Thread.current[:current_user]
    previous_has_contabilidad = Thread.current[:has_contabilidad]
    begin
      Thread.current[:current_user] = @actor
      Thread.current[:has_contabilidad] = true
      response = nil
      replay_response = nil
      with_open_period do
        response = CabeceraFactura.create_factura(params, true)
        replay_response = CabeceraFactura.create_factura(params, true)
      end
      assert response.status_valid, "La compra FX normal debe registrarse: #{response.get_msgs.to_a.join(' | ')}"
      assert replay_response.status_valid, "El reintento de la compra FX debe ser idempotente: #{replay_response.get_msgs.to_a.join(' | ')}"
    ensure
      Thread.current[:current_user] = previous_current_user
      Thread.current[:has_contabilidad] = previous_has_contabilidad
    end

    idempotency_request = Inventario::IdempotencyRequest.find_by!(
      entity_type: 'cabecera_factura', action: 'create', idempotency_key: request_key
    )
    @invoice = CabeceraFactura.find(idempotency_request.record_id)
    @source_detail = @invoice.detalle_facturas.order(:id).first
    cantidad_linea = dos_lineas ? 50.to_d : 100.to_d
    assert_equal BigDecimal('100'), @invoice.total_divisa_decimal
    assert_equal BigDecimal('5800'), @invoice.total_funcional_decimal
    assert_equal cantidad_linea, @source_detail.total_divisa_decimal
    assert_equal BigDecimal('0'), @source_detail.itbis_divisa_decimal
    assert_equal BigDecimal('0'), @source_detail.descuento_divisa_decimal
    assert_equal cantidad_linea * 58, @source_detail.total_funcional_decimal
    assert_equal BigDecimal('0'), @source_detail.itbis_funcional_decimal
    assert_equal BigDecimal('0'), @source_detail.descuento_funcional_decimal
    source = PartidaCuentaPagarDivisa.find_by!(cabecera_factura_id: @invoice.id, evento: 'factura')
    @opening_inventory_balance = SaldoInventarioValorizado.find_by!(articulo_id: article.id)
    physical_entry = MovimientosInventario.find_by!(
      articulo_id: article.id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id,
      evento: 'factura_entrada'
    )
    assert_equal 'DetalleFactura', physical_entry.origen_detalle_type
    assert_equal @source_detail.id, physical_entry.origen_detalle_id
    assert_equal BigDecimal('100'), @source_detail.articulo.reload.existencia.to_d
    source_wac = MovimientoInventarioValorizado.find_by!(
      articulo_id: article.id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id, tipo: 'compra'
    )
    assert_equal cantidad_linea, source_wac.cantidad_base
    assert_equal cantidad_linea * 58, source_wac.valor_funcional
    assert_equal BigDecimal('100'), @opening_inventory_balance.cantidad_base
    assert_equal BigDecimal('5800'), @opening_inventory_balance.valor_funcional
    assert_equal 1, ContabilizacionAutomatica.where(
      evento_key: 'factura_compra_credito_extranjera', origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      estado: 'procesada'
    ).count
    assert_equal 1, PartidaCuentaPagarDivisa.where(cabecera_factura_id: @invoice.id, evento: 'factura').count
    assert_equal 1, MovimientoInventarioValorizado.where(
      articulo_id: article.id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id, tipo: 'compra'
    ).count
    source
  end

  # A persisted synthetic opening and payment ledger row give the capture
  # service the same CxP subledger shape it reads in production. These are
  # test fixtures, not a substitute for the payment writer E2E.
  def persist_cxp_opening!
    now = Time.current
    group = insert_test_row(GrupoCuenta, descripcion: 'Test CxP FX', grupo: 2, origen: 'C', tipo: 'R', estado: true)
    control = insert_test_row(CuentaContable,
      grupo_cuenta_id: group.id, descripcion: 'Test CxP control', codigo: "T#{SecureRandom.hex(4)}",
      nivel: 2, origen: 'C', tipo: 'R', is_control: true, estado: true)
    auxiliary = insert_test_row(CuentaContable,
      grupo_cuenta_id: group.id, descripcion: 'Test CxP auxiliar', codigo: "T#{SecureRandom.hex(4)}",
      nivel: 3, origen: 'C', tipo: 'R', is_control: false, estado: true, cuenta_control_id: control.id)
    inventory_group = insert_test_row(GrupoCuenta, descripcion: 'Test inventario FX', grupo: 1, origen: 'D', tipo: 'R', estado: true)
    inventory_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: inventory_group.id, descripcion: 'Test inventario control', codigo: "TI-C-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'D', tipo: 'R', is_control: true, estado: true)
    inventory_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: inventory_group.id, descripcion: 'Test inventario auxiliar', codigo: "TI-A-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: inventory_control.id)
    article_type = insert_test_row(TipoArticulo,
      descripcion: "Tipo de artículo NC FX #{SecureRandom.hex(3)}", tipo: TipoArticuloType.venta_normal)
    article = insert_test_row(Articulo, tipo_articulo_id: article_type.id,
      nombre: "Artículo NC FX #{SecureRandom.hex(3)}", estado: true, existencia: 100,
      costo_principal: 58, precio_principal: 100, medida: 'Unidad', vendido_en: 'Unidad')
    @source_detail = insert_test_row(DetalleFactura,
      cabecera_factura_id: @invoice.id, articulo_id: article.id, unidad: 'Unidad', cantidad: 100,
      cantidad_en_unidades: 100, total: 100, precio: 1, costo: 58, itbis: 0, descuento_valor: 0,
      total_divisa_decimal: 100, itbis_divisa_decimal: 0, descuento_divisa_decimal: 0,
      total_funcional_decimal: 5800, itbis_funcional_decimal: 0, descuento_funcional_decimal: 0)
    insert_test_row(ConfiguracionInventarioCosteo,
      singleton_key: Inventario::ConfiguracionCosteo::SINGLETON_KEY,
      devoluciones_compra: 'promedio_vigente', existencia_inicial_articulo: 'compra_inicial', revision: 1)
    insert_test_row(MovimientoInventarioValorizado,
      articulo_id: article.id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id,
      fecha_efectiva: Date.new(2026, 12, 10), tipo: 'compra', direccion: 'entrada',
      cantidad_base: 100, costo_unitario_funcional: 58, valor_funcional: 5800,
      user_id: @actor.id, request_key: "test-fx-wac-source-#{SecureRandom.hex(8)}",
      request_fingerprint: 'e' * 64)
    @synthetic_inventory_balance = insert_test_row(SaldoInventarioValorizado,
      articulo_id: article.id, cantidad_base: 100, valor_funcional: 5800, costo_promedio_funcional: 58)
    @test_period = insert_test_row(PeriodoFiscal,
      fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true)
    insert_test_row(DetallePeriodoFiscal,
      periodo_fiscal_id: @test_period.id, enero: true, febrero: true, marzo: true, abril: true,
      mayo: true, junio: true, julio: true, agosto: true, septiembre: true, octubre: true,
      noviembre: true, diciembre: true)
    head = insert_test_row(CabezaAsientoContable,
      usuario_creador_id: @actor.id, periodo_fiscal_id: @test_period.id, tipo: AsientoContable.automatico,
      fecha_equivalente: Date.new(2026, 12, 10), estado: true, is_validated: true)
    detail = insert_test_row(DetalleAsientoContable,
      cabeza_asiento_contable_id: head.id, cuenta_contable_auxiliar_id: auxiliary.id,
      cuenta_contable_control_id: control.id, valor_credito: 5800, valor_credito_decimal: 5800,
      tercero_type: 'Suplidor', tercero_id: @suplidor.id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      cuenta_comun: false, rol_contable: 'cuenta_por_pagar')
    insert_test_row(DetalleAsientoContable,
      cabeza_asiento_contable_id: head.id, cuenta_contable_auxiliar_id: inventory_account.id,
      cuenta_contable_control_id: inventory_control.id, valor_debito: 5800, valor_debito_decimal: 5800,
      entidad_type: 'Articulo', entidad_id: article.id, origen_type: 'CabeceraFactura', origen_id: @invoice.id,
      origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id,
      cuenta_comun: false, rol_contable: 'inventario')
    insert_test_row(ContabilizacionAutomatica,
      idempotency_key: "test-fx-opening-#{SecureRandom.hex(8)}", evento_key: 'factura_compra_credito_extranjera',
      origen_type: 'CabeceraFactura', origen_id: @invoice.id, revision: 1, fingerprint: 'a' * 64,
      plantilla_key: 'factura_compra_credito_extranjera', plantilla_version: 1,
      fecha: Date.new(2026, 12, 10), estado: 'procesada', cabeza_asiento_contable_id: head.id,
      procesado_at: now)
    insert_test_row(PartidaCuentaPagarDivisa,
      cabecera_factura_id: @invoice.id, suplidor_id: @suplidor.id, divisa_id: @divisa.id,
      tasa_cambio_id: @tasa.id, detalle_asiento_contable_id: detail.id, evento: 'factura', lado: 'credito',
      fuente_tasa: 'tasa_cambio_por_fecha', divisa_codigo_snapshot: 'USD',
      idempotency_key: "test-fx-invoice-#{SecureRandom.hex(8)}", revision: 1,
      fecha_operacion: Date.new(2026, 12, 10), fecha_tasa: Date.new(2026, 12, 10),
      importe_divisa: 100, tasa_aplicada: 58, importe_funcional: 5800)
  end

  def persist_payment_cxp_debit!(source, amount_fx:, amount_functional:)
    now = Time.current
    control = source.detalle_asiento_contable.cuenta_contable_control
    auxiliary = source.detalle_asiento_contable.cuenta_contable_auxiliar
    tipo_pago = TipoFactura.create!(descripcion: 'Pago FX sintético', key: "pago-fx-#{SecureRandom.hex(8)}")
    payment = insert_test_row(PagoFactura,
      user_id: @actor.id, suplidor_id: @suplidor.id, tipo_factura_id: tipo_pago.id,
      numero: 1, forma_pago: 'Transferencia', estado: true, total: amount_fx,
      fecha_equivalente: Time.zone.parse('2026-12-10 12:00:00'))
    head = insert_test_row(CabezaAsientoContable,
      usuario_creador_id: @actor.id, periodo_fiscal_id: @test_period.id, tipo: AsientoContable.automatico,
      fecha_equivalente: Date.new(2026, 12, 10), estado: true, is_validated: true)
    detail = insert_test_row(DetalleAsientoContable,
      cabeza_asiento_contable_id: head.id, cuenta_contable_auxiliar_id: auxiliary.id,
      cuenta_contable_control_id: control.id, valor_debito: amount_functional,
      valor_debito_decimal: amount_functional, tercero_type: 'Suplidor', tercero_id: @suplidor.id,
      origen_type: 'PagoFactura', origen_id: payment.id, cuenta_comun: false, rol_contable: 'cuenta_por_pagar_fx')
    payment_detail = insert_test_row(PagoFacturaDetalle,
      pago_factura_id: payment.id, cabecera_factura_id: @invoice.id,
      balance_anterior_factura: 100, balance_factura: 70, deposito: amount_fx, is_ultimo: true)
    application = insert_test_row(AplicacionPagoFacturaDivisa,
      pago_factura_detalle_id: payment_detail.id, pago_factura_id: payment.id,
      cabecera_factura_id: @invoice.id, suplidor_id: @suplidor.id, divisa_id: @divisa.id,
      partida_cuenta_pagar_divisa_id: source.id, divisa_codigo_snapshot: 'USD',
      fecha_operacion: Date.new(2026, 12, 10), importe_aplicado_divisa: amount_fx,
      tasa_carrying_aplicada: 58, importe_funcional_liberado: amount_functional,
      liquida_saldo_restante: false, idempotency_key: "test-fx-application-#{SecureRandom.hex(8)}",
      request_key: "test-fx-request-#{SecureRandom.hex(8)}", request_fingerprint: 'b' * 64)
    payment_rate = TasaCambio.create!(divisa: @divisa, fecha_equivalente: Date.new(2026, 12, 10), valor: 60)
    fx_config = insert_test_row(ConfiguracionMonedaExtranjera,
      version: 900_000 + rand(10_000), vigente_desde: Date.new(2026, 1, 1), motivo: 'Fixture sintético de pago',
      user_creacion_id: @actor.id, publicada_at: now)
    bank = insert_test_row(Banco, nombre: "Banco de prueba #{SecureRandom.hex(3)}", estado: true)
    bank_type = insert_test_row(TipoCuentaBancaria, descripcion: 'Cuenta de prueba', estado: true)
    bank_account = insert_test_row(CuentaBancaria,
      banco_id: bank.id, tipo_cuenta_bancaria_id: bank_type.id, divisa_id: @divisa.id,
      cuenta_contable_id: auxiliary.id, numero_cuenta: "TEST-#{SecureRandom.hex(4)}",
      descripcion: 'Banco sintético', estado: true)
    method = insert_test_row(MetodoDePago,
      metodo_de_pago_able_type: 'PagoFactura', metodo_de_pago_able_id: payment.id,
      forma_pago: 'Transferencia', monto: amount_fx)
    tender = insert_test_row(TenderPagoFacturaDivisa,
      pago_factura_id: payment.id, metodo_de_pago_id: method.id, divisa_id: @divisa.id,
      tasa_cambio_id: payment_rate.id, configuracion_moneda_extranjera_id: fx_config.id,
      divisa_funcional_id: @moneda_funcional.id, cuenta_bancaria_id: bank_account.id,
      cuenta_contable_id: auxiliary.id, detalle_asiento_contable_id: detail.id,
      divisa_codigo_snapshot: 'USD', divisa_funcional_codigo_snapshot: @moneda_funcional.code,
      cuenta_contable_codigo_snapshot: auxiliary.codigo, banco_id_snapshot: bank.id,
      banco_nombre_snapshot: bank.nombre, cuenta_bancaria_numero_snapshot: bank_account.numero_cuenta,
      cuenta_bancaria_descripcion_snapshot: bank_account.descripcion,
      tipo_cuenta_bancaria_descripcion_snapshot: bank_type.descripcion,
      cuenta_contable_control_id_snapshot: control.id, cuenta_contable_control_codigo_snapshot: control.codigo,
      rol_contable_snapshot: 'banco_pago_suplidor_fx', fuente_tasa: 'tasa_cambio_por_fecha',
      idempotency_key: "test-fx-tender-#{SecureRandom.hex(8)}", request_fingerprint: 'c' * 128,
      configuracion_moneda_extranjera_version: fx_config.version, fecha_operacion: Date.new(2026, 12, 10),
      fecha_tasa: Date.new(2026, 12, 10), importe_divisa: amount_fx, tasa_aplicada: 60,
      importe_funcional: (BigDecimal(amount_fx.to_s) * 60).round(6, BigDecimal::ROUND_HALF_UP))
    insert_test_row(ContabilizacionAutomatica,
      idempotency_key: "test-fx-payment-#{SecureRandom.hex(8)}", evento_key: 'pago_suplidor_fx',
      origen_type: 'PagoFactura', origen_id: payment.id, revision: 1, fingerprint: 'd' * 64,
      plantilla_key: 'pago_suplidor_fx', plantilla_version: 1,
      fecha: Date.new(2026, 12, 10), estado: 'procesada', cabeza_asiento_contable_id: head.id,
      procesado_at: now)
    insert_test_row(PartidaCuentaPagarDivisa,
      cabecera_factura_id: @invoice.id, suplidor_id: @suplidor.id, divisa_id: @divisa.id,
      tasa_cambio_id: @tasa.id, detalle_asiento_contable_id: detail.id, evento: 'pago', lado: 'debito',
      fuente_tasa: 'valor_en_libros', divisa_codigo_snapshot: 'USD',
      idempotency_key: "test-fx-partial-payment-#{SecureRandom.hex(8)}", revision: 1,
      fecha_operacion: Date.new(2026, 12, 10), fecha_tasa: Date.new(2026, 12, 10),
      importe_divisa: amount_fx, tasa_aplicada: 58, importe_funcional: amount_functional,
      pago_factura_id: payment.id, pago_factura_detalle_id: payment_detail.id,
      aplicacion_pago_factura_divisa_id: application.id,
      tender_pago_factura_divisa_id: tender.id,
      partida_origen_id: source.id)
  end

  def insert_test_row(model, attributes)
    now = Time.current
    model.transaction do
      row = attributes.merge(created_at: now, updated_at: now)
      if model == SaldoInventarioValorizado
        columns = %i[articulo_id cantidad_base valor_funcional costo_promedio_funcional created_at updated_at]
        connection = model.connection
        column_sql = columns.map { |column| connection.quote_column_name(column) }.join(', ')
        values_sql = columns.map { |column| connection.quote(row.fetch(column)) }.join(', ')
        connection.execute(
          "INSERT INTO #{model.quoted_table_name} (#{column_sql}) VALUES (#{values_sql})"
        )
        next model.find_by!(articulo_id: attributes.fetch(:articulo_id))
      end

      model.insert_all!([row])
      primary_key = model.primary_key
      if primary_key.present? && model.column_names.include?(primary_key)
        key = primary_key.to_sym
        attributes.key?(key) ? model.find_by!(key => attributes.fetch(key)) : model.order(primary_key).last
      else
        raise "No se pudo localizar la fila insertada de #{model.name}: falta clave primaria conocida."
      end
    end
  end

  def prepare_payment_fx_writer!
    nominal_group = insert_test_row(GrupoCuenta, descripcion: 'Test diferencias FX', grupo: 4, origen: 'C', tipo: 'N', estado: true)
    nominal_control = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Control nominal FX', codigo: "TN-C-#{SecureRandom.hex(3)}",
      nivel: 2, origen: 'C', tipo: TipoGrupo.nominal, is_control: true, estado: true)
    gain_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Ganancia FX test', codigo: "TN-G-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    loss_account = insert_test_row(CuentaContable,
      grupo_cuenta_id: nominal_group.id, descripcion: 'Pérdida FX test', codigo: "TN-L-#{SecureRandom.hex(3)}",
      nivel: 3, origen: 'C', tipo: TipoGrupo.nominal, is_control: false, estado: true, cuenta_control_id: nominal_control.id)
    source_account = PartidaCuentaPagarDivisa.find_by!(cabecera_factura_id: @invoice.id, evento: 'factura')
    inventory_line = source_account.detalle_asiento_contable.cabeza_asiento_contable.detalles_asientos_contables.find_by!(
      rol_contable: 'inventario', origen_detalle_type: 'DetalleFactura', origen_detalle_id: @source_detail.id
    )
    asset_group = inventory_line.cuenta_contable_auxiliar.grupo_cuenta
    asset_control = inventory_line.cuenta_contable_control
    bank_accounting = insert_test_row(CuentaContable,
      grupo_cuenta_id: asset_group.id, descripcion: 'Banco FX test', codigo: "TB-#{SecureRandom.hex(4)}",
      nivel: 3, origen: 'D', tipo: 'R', is_control: false, estado: true, cuenta_control_id: asset_control.id)
    bank = insert_test_row(Banco, nombre: "Banco FX #{SecureRandom.hex(3)}", estado: true)
    bank_type = insert_test_row(TipoCuentaBancaria, descripcion: 'Cuenta FX test', estado: true)
    bank_account = insert_test_row(CuentaBancaria,
      banco_id: bank.id, tipo_cuenta_bancaria_id: bank_type.id, divisa_id: @divisa.id,
      cuenta_contable_id: bank_accounting.id, numero_cuenta: "TEST-#{SecureRandom.hex(4)}",
      descripcion: 'Banco FX sintético', estado: true)

    fx_config = insert_test_row(ConfiguracionMonedaExtranjera,
      version: 800_000 + rand(10_000), vigente_desde: Date.new(2026, 1, 1),
      motivo: 'Fixture sintético para prueba writer FX', user_creacion_id: @actor.id, publicada_at: Time.current)
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: fx_config.id, evento_key: 'factura_venta',
      fuente_tasa: 'tasa_cambio_por_fecha')
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: fx_config.id, evento_key: 'recibo_ingreso',
      fuente_tasa: 'tasa_cambio_por_fecha', cuenta_ganancia_realizada_id: gain_account.id,
      cuenta_perdida_realizada_id: loss_account.id)
    insert_test_row(PoliticaMonedaExtranjera,
      configuracion_moneda_extranjera_id: fx_config.id, evento_key: 'pago_suplidor_fx',
      fuente_tasa: 'tasa_cambio_por_fecha', cuenta_ganancia_realizada_id: gain_account.id,
      cuenta_perdida_realizada_id: loss_account.id)

    payment_type = TipoFactura.find_by(key: TiposFacturasKey.pago_factura)
    unless payment_type
      payment_type = insert_test_row(TipoFactura,
        key: TiposFacturasKey.pago_factura, descripcion: 'Pago a suplidor FX')
    end
    unless SecuenciaFactura.exists?(tipo_factura_id: payment_type.id)
      insert_test_row(SecuenciaFactura, tipo_factura_id: payment_type.id, secuencia: 0)
    end

    payment_template = create_published_test_template!('pago_suplidor_fx', [
      { orden: 1, concepto: 'Aplicación CxP FX', lado: 'debito', importe_key: 'valor_funcional_cxp_liberado',
        ambito: 'aplicacion', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar_fx', omitir_si_cero: true },
      { orden: 2, concepto: 'Banco FX', lado: 'credito', importe_key: 'valor_funcional_pagado',
        ambito: 'pago', selector_tipo: 'cuenta_bancaria', selector_key: 'banco_pago_suplidor_fx', omitir_si_cero: false },
      { orden: 3, concepto: 'Ganancia realizada', lado: 'credito', importe_key: 'ganancia_perdida_realizada',
        ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'ganancia_realizada', omitir_si_cero: true },
      { orden: 4, concepto: 'Pérdida realizada', lado: 'debito', importe_key: 'ganancia_perdida_realizada',
        ambito: 'documento', selector_tipo: 'cuenta_politica_fx', selector_key: 'perdida_realizada', omitir_si_cero: true }
    ])
    payment_template.validar_completa!

    note_template = create_published_test_template!('nota_credito_compra_fx', [
      { orden: 1, concepto: 'CxP histórica', lado: 'debito', importe_key: 'total',
        ambito: 'documento', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar_fx', omitir_si_cero: false },
      { orden: 2, concepto: 'Inventario histórico', lado: 'credito', importe_key: 'wac_devolucion_compra',
        ambito: 'detalle', selector_tipo: 'cuenta_origen', selector_key: 'inventario', omitir_si_cero: false }
    ])
    note_template.validar_completa!
    cxp_line = note_template.lineas_plantillas_asientos_automaticos.find_by!(selector_key: 'cuenta_por_pagar_fx')
    assert_equal 'total', cxp_line.importe_key

    { bank_account: bank_account, fx_config: fx_config }
  end

  def create_published_test_template!(key, lines)
    template = insert_test_row(PlantillaAsientoAutomatico,
      key: key, nombre: "Fixture #{key}", version: 1, vigente_desde: Date.new(2026, 1, 1),
      estado: true, publicada_at: Time.current)
    lines.each do |line|
      insert_test_row(LineaPlantillaAsientoAutomatico,
        plantilla_asiento_automatico_id: template.id, selector_entidad: nil,
        cuenta_contable_id: nil, configuracion_entidad_cuenta_id: nil, **line)
    end
    template.reload
  end

  def pago_fx_service(params)
    service = Contabilidad::PagoSuplidorFx.new(params)
    actor_id = @actor.id
    service.define_singleton_method(:get_current_user) { { id: actor_id } }
    service
  end

  def service_failure_diagnostic(response, service)
    error = service.instance_variable_get(:@last_error)
    record = error.respond_to?(:record) ? error.record : nil
    details = [
      error&.class&.name,
      ("record=#{record.class.name}" if record),
      record&.errors&.full_messages,
      error&.message
    ].flatten.compact_blank
    (response.get_msgs.to_a + details).uniq.join(' | ')
  end

  def create_source_invoice_line
    line = DetalleFactura.new(
      cabecera_factura_id: @invoice.id, unidad: 'Unidad', cantidad: 10,
      cantidad_en_unidades: BigDecimal('10'), total: 100, codigo: 'ITEM-X',
      total_divisa_decimal: BigDecimal('100'), itbis_divisa_decimal: BigDecimal('10'),
      descuento_divisa_decimal: BigDecimal('20'), total_funcional_decimal: BigDecimal('5800'),
      itbis_funcional_decimal: BigDecimal('580'), descuento_funcional_decimal: BigDecimal('1160'),
      calcular_itbis_snapshot: true
    )
    line.save!(validate: false)
    line
  end

  def prepare_detail_capture(line, cantidad:, base:, discount:, tax:, other: '0')
    params = ActionController::Parameters.new(detalles: [{
      detalle_factura_id: line.id, naturaleza: 'devolucion_fisica', cantidad_documento: cantidad,
      importe_base: base, importe_descuento: discount, importe_itbis: tax, importe_otros: other
    }])
    service = Contabilidad::RegistrarNotaCreditoCompra.new(params: params, actor: @actor)
    movement = OpenStruct.new(
      id: 1, origen_detalle_id: line.id, cantidad_base: BigDecimal('10'),
      costo_unitario_funcional: BigDecimal('580'), valor_funcional: BigDecimal('5800')
    )
    relation = Object.new
    relation.define_singleton_method(:order) { |*| self }
    relation.define_singleton_method(:lock) { self }
    relation.define_singleton_method(:to_a) { [movement] }

    MovimientoInventarioValorizado.stub(:where, relation) do
      service.send(:prepare_detail_rows, invoice: @invoice)
    end
  end
end
