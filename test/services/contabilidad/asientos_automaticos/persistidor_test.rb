require 'test_helper'

class ContabilidadAsientosAutomaticosPersistidorTest < ActiveSupport::TestCase
  def setup
    ahora = Time.current
    user_uid = SecureRandom.uuid
    @usuario_id = User.insert_all!([{
      uid: user_uid,
      provider: 'email',
      email: "asiento-#{user_uid}@example.test",
      usuario: "asiento-#{user_uid}",
      nombre: 'Test',
      apellido: 'Contabilidad',
      sexo: 'M',
      telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1),
      estado: true,
      created_at: ahora,
      updated_at: ahora
    }], returning: %w[id]).rows.first.first

    grupo_id = GrupoCuenta.insert_all!([{
      descripcion: "Grupo test #{user_uid}", grupo: 1, origen: 'test', tipo: 'test',
      estado: true, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    @cuenta_control_id = CuentaContable.insert_all!([{
      grupo_cuenta_id: grupo_id, descripcion: "CONTROL #{user_uid}", codigo: "T-#{user_uid.first(8)}",
      nivel: 1, origen: 'test', tipo: 'test', is_control: true, estado: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    @cuenta_debito_id, @cuenta_credito_id = CuentaContable.insert_all!([
      { grupo_cuenta_id: grupo_id, descripcion: "Débito #{user_uid}", codigo: "D-#{user_uid.first(8)}",
        nivel: 2, origen: 'test', tipo: 'test', is_control: false, estado: true,
        cuenta_control_id: @cuenta_control_id, created_at: ahora, updated_at: ahora },
      { grupo_cuenta_id: grupo_id, descripcion: "Crédito #{user_uid}", codigo: "C-#{user_uid.first(8)}",
        nivel: 2, origen: 'test', tipo: 'test', is_control: false, estado: true,
        cuenta_control_id: @cuenta_control_id, created_at: ahora, updated_at: ahora }
    ], returning: %w[id]).rows.map(&:first)

    @periodo_id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31),
      estado: true, is_open: true, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    DetallePeriodoFiscal.insert_all!([{
      periodo_fiscal_id: @periodo_id, enero: true, created_at: ahora, updated_at: ahora
    }])

    @persistidor = Contabilidad::AsientosAutomaticos::Persistidor.new
  end

  test 'persiste una vez, reintenta sin duplicar y conserva la atribución por línea' do
    propuesta = propuesta_valida

    primero = @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    replay = @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    contabilizacion = ContabilizacionAutomatica.find_by!(idempotency_key: propuesta[:idempotency_key])
    detalles = primero.detalles_asientos_contables.order(:id)

    assert_equal primero.id, replay.id
    assert_equal primero.codigo, replay.codigo
    assert_equal 1, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
    assert_equal 1, ContabilizacionAutomatica.where(idempotency_key: propuesta[:idempotency_key]).count
    assert_equal 'procesada', contabilizacion.estado
    assert_equal 1, contabilizacion.intentos
    assert_equal primero.id, contabilizacion.cabeza_asiento_contable_id
    primer_detalle = detalles.first
    assert_equal ['Cliente', 25, 'DetalleFactura', 81, 'Articulo', 7], [
      primer_detalle.tercero_type, primer_detalle.tercero_id, primer_detalle.origen_detalle_type,
      primer_detalle.origen_detalle_id, primer_detalle.entidad_type, primer_detalle.entidad_id
    ]
    assert_equal true, primer_detalle.cuenta_comun
  end

  test 'rechaza una fecha de mes cerrado y registra el intento sin asiento parcial' do
    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo_id).update_all(enero: false)
    propuesta = propuesta_valida

    assert_raises(Contabilidad::AsientosAutomaticos::PeriodoCerradoError) do
      @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    end

    evento = ContabilizacionAutomatica.find_by!(idempotency_key: propuesta[:idempotency_key])
    assert_equal 'fallida', evento.estado
    assert_equal 1, evento.intentos
    assert_includes evento.ultimo_error, 'cerrado'
    assert_nil evento.cabeza_asiento_contable_id
    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
  end

  test 'revierte asiento y detalles cuando una cuenta de la propuesta ya no existe' do
    propuesta = propuesta_valida
    propuesta[:lineas].last[:cuenta_contable_auxiliar_id] = -1
    recalcular_fingerprint!(propuesta)

    assert_raises(Contabilidad::AsientosAutomaticos::ErrorPersistencia) do
      @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    end

    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
    assert_equal 0, DetalleAsientoContable.count
    assert_equal 'fallida', ContabilizacionAutomatica.find_by!(idempotency_key: propuesta[:idempotency_key]).estado
  end

  test 'el savepoint elimina escrituras parciales aunque el caller rescate y confirme su transaccion' do
    propuesta = propuesta_valida
    persistidor = @persistidor
    persistidor.stub(:marcar_procesado!, ->(*) { raise Contabilidad::AsientosAutomaticos::ErrorPersistencia, 'fallo al finalizar el evento' }) do
      ActiveRecord::Base.transaction do
        assert_raises(Contabilidad::AsientosAutomaticos::ErrorPersistencia) do
          persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
        end

        assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
        assert_equal 0, DetalleAsientoContable.count
        evento = ContabilizacionAutomatica.find_by!(idempotency_key: propuesta[:idempotency_key])
        assert_equal 'fallida', evento.estado
        assert_equal 1, evento.intentos
        assert_nil evento.cabeza_asiento_contable_id
      end
    end

    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
    assert_equal 'fallida', ContabilizacionAutomatica.find_by!(idempotency_key: propuesta[:idempotency_key]).estado
  end

  test 'el asiento y el evento exitosos siguen sujetos al rollback del caller' do
    propuesta = propuesta_valida

    ActiveRecord::Base.transaction do
      @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
      raise ActiveRecord::Rollback
    end

    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
    assert_equal 0, ContabilizacionAutomatica.where(idempotency_key: propuesta[:idempotency_key]).count
  end

  test 'la identidad y auditoria de una contabilizacion procesada son inmutables' do
    propuesta = propuesta_valida
    @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    evento = ContabilizacionAutomatica.find_by!(idempotency_key: propuesta[:idempotency_key])
    identidad_original = ContabilizacionAutomatica::IDENTIDAD_INMUTABLE.index_with { |atributo| evento.public_send(atributo) }

    ContabilizacionAutomatica::IDENTIDAD_INMUTABLE.each do |atributo|
      valor_alterado = case atributo
      when 'revision', 'plantilla_version', 'origen_id', 'cabeza_asiento_contable_id' then 99
      when 'fecha' then Date.new(2026, 1, 16)
      when 'procesado_at' then evento.procesado_at + 1.second
      else "alterado-#{atributo}"
      end
      error = assert_raises(ActiveRecord::RecordInvalid, "#{atributo} debe permanecer inmutable") do
        evento.update!(atributo => valor_alterado)
      end
      assert_includes error.record.errors.full_messages, 'La identidad de una contabilización procesada es inmutable.'
      evento.reload
      assert_equal identidad_original[atributo], evento.public_send(atributo), "#{atributo} no debió cambiar"
    end

    error = assert_raises(ActiveRecord::RecordInvalid) do
      evento.update!(procesado_at: nil, fingerprint: 'cambiado')
    end
    assert_includes error.record.errors.full_messages, 'La identidad de una contabilización procesada es inmutable.'
    evento.reload

    error = assert_raises(ActiveRecord::RecordInvalid) { evento.update!(estado: 'fallida') }
    assert_includes error.record.errors.full_messages, 'La identidad de una contabilización procesada es inmutable.'
    evento.reload
    assert_raises(ActiveRecord::RecordInvalid) { evento.update!(fingerprint: 'cambiado') }
    evento.procesado_at = nil
    assert_raises(ActiveRecord::RecordNotDestroyed) { evento.destroy! }
    assert ContabilizacionAutomatica.exists?(evento.id)

    replay = @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    assert_equal identidad_original['cabeza_asiento_contable_id'], replay.id
    assert_equal 1, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
  end

  test 'rechaza reutilizar la identidad con otro payload' do
    propuesta = propuesta_valida
    @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    propuesta[:lineas].first[:valor_debito] = BigDecimal('12.00')
    propuesta[:lineas].last[:valor_credito] = BigDecimal('12.00')
    propuesta[:total_debito] = BigDecimal('12.00')
    propuesta[:total_credito] = BigDecimal('12.00')
    recalcular_fingerprint!(propuesta)

    assert_raises(Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError) do
      @persistidor.procesar(propuesta: propuesta, usuario_creador_id: @usuario_id)
    end

    assert_equal 1, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).count
  end

  test 'serializa la secuencia mensual al crear eventos distintos' do
    primero = @persistidor.procesar(propuesta: propuesta_valida(origen_id: 501), usuario_creador_id: @usuario_id)
    segundo = @persistidor.procesar(propuesta: propuesta_valida(origen_id: 502), usuario_creador_id: @usuario_id)

    assert_equal 'ED-2026-01-001', primero.codigo
    assert_equal 'ED-2026-01-002', segundo.codigo
  end

  private

  def propuesta_valida(origen_id: 500)
    propuesta = {
      evento_key: 'factura_emitida', origen_type: 'CabeceraFactura', origen_id: origen_id, revision: 1,
      plantilla_key: 'venta', plantilla_version: 1, fecha: Date.new(2026, 1, 15),
      total_debito: BigDecimal('10.25'), total_credito: BigDecimal('10.25'),
      lineas: [
        { orden: 1, concepto: 'Por cobrar', cuenta_contable_auxiliar_id: @cuenta_debito_id,
          cuenta_contable_control_id: @cuenta_control_id, valor_debito: BigDecimal('10.25'), valor_credito: nil,
          cuenta_comun: true, tercero_type: 'Cliente', tercero_id: 25, origen_type: 'CabeceraFactura', origen_id: origen_id,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: 81, entidad_type: 'Articulo', entidad_id: 7 },
        { orden: 2, concepto: 'Ingreso', cuenta_contable_auxiliar_id: @cuenta_credito_id,
          cuenta_contable_control_id: @cuenta_control_id, valor_debito: nil, valor_credito: BigDecimal('10.25'),
          cuenta_comun: false, tercero_type: 'Cliente', tercero_id: 25, origen_type: 'CabeceraFactura', origen_id: origen_id,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: 82, entidad_type: 'Articulo', entidad_id: 7 }
      ]
    }
    propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(
      evento_key: propuesta[:evento_key], origen_type: propuesta[:origen_type],
      origen_id: propuesta[:origen_id], revision: propuesta[:revision]
    )
    recalcular_fingerprint!(propuesta)
    propuesta
  end

  def recalcular_fingerprint!(propuesta)
    propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
  end
end
