require 'test_helper'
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
    CabeceraFactura.insert!({
      tipo_factura_id: tipo.id, suplidor_id: @suplidor.id, user_id: @actor.id,
      numero_factura: 812_000 + rand(10_000), condicion: 'Crédito', estado: true, tipo: 'compra',
      divisa_id: @divisa.id, tasa_cambio_id: @tasa.id, tasa_aplicada: 58.0,
      tasa_fecha_aplicada: Date.new(2026, 12, 10), divisa_codigo_snapshot: 'USD',
      fecha_equivalente: Time.zone.parse('2026-12-10 12:00:00'), total_factura: 100.0,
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
end
