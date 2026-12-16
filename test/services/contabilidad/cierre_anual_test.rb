require 'test_helper'
require 'minitest/mock'

class ContabilidadCierreAnualTest < ActiveSupport::TestCase
  def setup
    ahora = Time.current
    token = SecureRandom.hex(6)
    @usuario_id = crear_usuario(ahora, token)
    grupo_id = GrupoCuenta.insert_all!([{
      descripcion: "Grupo cierre #{token}", grupo: 9, origen: 'test', tipo: 'test', estado: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first

    @control_real_id = crear_cuenta(grupo_id, "Control real #{token}", "CR-#{token}", 'R', true, nil, ahora)
    @control_nominal_id = crear_cuenta(grupo_id, "Control nominal #{token}", "CN-#{token}", 'N', true, nil, ahora)
    @puente_id = crear_cuenta(grupo_id, "Puente #{token}", "P-#{token}", 'R', false, @control_real_id, ahora)
    @acumulacion_id = crear_cuenta(grupo_id, "Acumulación #{token}", "A-#{token}", 'R', false, @control_real_id, ahora)
    @efectivo_id = crear_cuenta(grupo_id, "Efectivo #{token}", "E-#{token}", 'R', false, @control_real_id, ahora)
    @ingreso_id = crear_cuenta(grupo_id, "Ingreso #{token}", "I-#{token}", 'N', false, @control_nominal_id, ahora)
    @gasto_id = crear_cuenta(grupo_id, "Gasto #{token}", "G-#{token}", 'N', false, @control_nominal_id, ahora)

    @periodo_id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    meses_cerrados = Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { false }
    DetallePeriodoFiscal.insert_all!([meses_cerrados.merge(periodo_fiscal_id: @periodo_id, created_at: ahora, updated_at: ahora)])
    crear_asiento_origen(ahora)
    ConfiguracionCierreAnual.create!(
      singleton_key: 'principal', cuenta_puente_id: @puente_id, cuenta_acumulacion_id: @acumulacion_id,
      alcance_cuentas_nominales: 'todas_nominales', fecha_reverso: 'periodo_original',
      tratamiento_dimensiones: 'por_entidad', nominal_inactiva: 'incluir_saldo', user_actualizacion_id: @usuario_id
    )
  end

  test 'cierra nominales con puente y acumulación, replay es idempotente y reabrir crea el inverso exacto' do
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre validado', request_key: 'close-2026-001')
    replay = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre validado', request_key: 'close-2026-001')
    periodo = PeriodoFiscal.find(@periodo_id)
    asientos_cierre = cierre.asientos_cierre.includes(:detalles_asientos_contables).order(:id).to_a
    detalles_cierre = asientos_cierre.flat_map { |asiento| asiento.detalles_asientos_contables.to_a }

    assert_instance_of ::CierreAnual, cierre
    assert_equal 'cerrado', cierre.estado
    assert_equal cierre.id, replay.id
    assert_equal false, periodo.is_open
    assert_equal 2, asientos_cierre.length
    assert_equal 4, asientos_cierre.first.detalles_asientos_contables.count
    assert_equal 2, asientos_cierre.last.detalles_asientos_contables.count
    asientos_cierre.each do |asiento|
      assert_equal asiento.detalles_asientos_contables.sum { |linea| linea.valor_debito || 0 },
        asiento.detalles_asientos_contables.sum { |linea| linea.valor_credito || 0 }
    end
    assert_equal @acumulacion_id, asientos_cierre.last.detalles_asientos_contables.find_by!(valor_credito_decimal: BigDecimal('40')).cuenta_contable_auxiliar_id

    reabierto = servicio.ejecutar(periodo_id: @periodo_id, accion: 'reopen_year', actor: User.find(@usuario_id), motivo: 'Corrección aprobada', request_key: 'reopen-2026-001')
    assert_instance_of ::CierreAnual, reabierto
    assert_equal 'reabierto', reabierto.estado
    asientos_reverso = reabierto.asientos_reverso.includes(:detalles_asientos_contables).to_a
    assert_equal 2, asientos_reverso.length
    detalles_cierre.each do |original|
      inverso = DetalleAsientoContable.find_by!(
        cabeza_asiento_contable_id: asientos_reverso.map(&:id),
        origen_detalle_type: 'DetalleAsientoContable',
        origen_detalle_id: original.id
      )
      assert_equal original.valor_debito, inverso.valor_credito
      assert_equal original.valor_credito, inverso.valor_debito
      assert_equal [original.entidad_type, original.entidad_id, original.cuenta_comun], [inverso.entidad_type, inverso.entidad_id, inverso.cuenta_comun]
    end
    assert_equal true, PeriodoFiscal.find(@periodo_id).is_open
    assert_equal true, DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @periodo_id).diciembre
    assert_equal true, CabezaAsientoContable.find(asientos_cierre.first.id).persisted?
    assert_raises(ActiveRecord::RecordNotSaved) { asientos_cierre.first.update!(comentario: 'alterado') }
    assert_raises(ActiveRecord::RecordNotSaved) { asientos_cierre.first.update!(cierre_anual_id: nil, comentario: 'bypass') }
    assert_raises(ActiveRecord::RecordNotDestroyed) { asientos_cierre.first.destroy! }
    detalle_cierre = asientos_cierre.first.detalles_asientos_contables.first
    assert_raises(ActiveRecord::RecordNotSaved) { detalle_cierre.update!(valor_debito: BigDecimal('1')) }
    asiento_regular_id = CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).where.not(id: asientos_cierre.map(&:id)).first.id
    assert_raises(ActiveRecord::RecordNotSaved) do
      detalle_cierre.update!(cabeza_asiento_contable_id: asiento_regular_id, valor_debito: BigDecimal('1'))
    end
    assert_raises(ActiveRecord::RecordNotDestroyed) { detalle_cierre.destroy! }

    assert_equal BigDecimal('0'), saldo_puente_hasta(Date.new(2026, 12, 31))
    DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @periodo_id).update!(diciembre: false)
    segundo_cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Re cierre tras reverso', request_key: 'close-2026-after-reopen')
    assert_equal 'cerrado', segundo_cierre.estado
    assert_equal BigDecimal('0'), saldo_puente_hasta(Date.new(2026, 12, 31))
  end

  test 'ciclo mensual, cierre y ajuste en el ejercicio siguiente conservan los estados históricos' do
    actor = User.find(@usuario_id)
    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo_id).update_all(
      Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { nil }
    )
    {
      @ingreso_id => ['C', 'ingreso', nil], @gasto_id => ['D', 'gasto', nil],
      @efectivo_id => ['D', nil, 'activo'], @acumulacion_id => ['C', nil, 'patrimonio'],
      @puente_id => ['D', nil, 'activo']
    }.each do |id, (origen, resultado, balance)|
      CuentaContable.where(id: id).update_all(origen: origen)
      ClasificacionFinancieraCuenta.create!(cuenta_contable_id: id, vigente_desde: Date.new(2026, 1, 1),
        estado_resultados_categoria: resultado, balance_categoria: balance, actor: actor, motivo: 'Clasificación sintética del ciclo')
    end
    meses = Contabilidad::TransicionMensualPeriodoFiscal::MESES
    meses.each_with_index do |_mes, indice|
      %w[open_month close_month].each do |accion|
        respuesta = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: @periodo_id, mes: indice + 1,
          accion: accion, actor: actor, motivo: 'Ciclo sintético').ejecutar
        assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' ')
      end
    end
    assert_equal 24, TransicionMensualPeriodoFiscal.where(periodo_fiscal_id: @periodo_id).count

    reportes = Contabilidad::ReportesContables.new
    resultado_antes = reportes.estado_resultados(periodo_fiscal_id: @periodo_id).dig(:totales, :resultado_neto)
    balance_antes = reportes.balance_general(periodo_fiscal_id: @periodo_id).fetch(:totales)
    assert_equal 40.to_d, resultado_antes.to_d
    assert_equal 40.to_d, balance_antes.fetch(:resultado_no_cerrado).to_d
    ConfiguracionCierreAnual.find_by!(singleton_key: 'principal').update!(fecha_reverso: 'siguiente_periodo_abierto')
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: actor, motivo: 'Cierre', request_key: 'ciclo-cierre')
    assert_equal resultado_antes, reportes.estado_resultados(periodo_fiscal_id: @periodo_id).dig(:totales, :resultado_neto)
    balance_cerrado = reportes.balance_general(periodo_fiscal_id: @periodo_id).fetch(:totales)
    assert_equal 0.to_d, balance_cerrado.fetch(:resultado_no_cerrado).to_d
    assert_equal 40.to_d, balance_cerrado.fetch(:patrimonio).to_d

    TasaCambio.stub(:register_tasas_of_new_year, -> { flunk 'Preparar el período no debe inventar tasas históricas' }) do
      2.times do
        respuesta = PeriodoFiscal.open_new_periodo
        assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' ')
      end
    end
    siguiente = PeriodoFiscal.find_by!(fecha_inicio: Date.new(2027, 1, 1))
    assert_equal 1, PeriodoFiscal.where(fecha_inicio: Date.new(2027, 1, 1)).count
    refute PeriodoFiscal.exists?(fecha_inicio: Date.new(2028, 1, 1))
    apertura = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: siguiente.id, mes: 1,
      accion: 'open_month', actor: actor).ejecutar
    assert apertura.status_valid, apertura.get_msgs.to_a.join(' ')
    ajuste = servicio.ejecutar(periodo_id: @periodo_id, accion: 'reverse_close', actor: actor,
      motivo: 'Ajuste autorizado', request_key: 'ciclo-ajuste')
    assert_equal cierre.id, ajuste.reversa_de_id
    assert_equal Date.new(2027, 1, 1), ajuste.fecha_aplicacion
    assert_equal resultado_antes, reportes.estado_resultados(periodo_fiscal_id: @periodo_id).dig(:totales, :resultado_neto)
    assert_equal balance_cerrado, reportes.balance_general(periodo_fiscal_id: @periodo_id).fetch(:totales)
    assert_equal 0.to_d, reportes.estado_resultados(periodo_fiscal_id: siguiente.id).dig(:totales, :resultado_neto).to_d
    assert_equal balance_antes, reportes.balance_general(fecha_corte: '2027-01-01').fetch(:totales)
  end

  test 'una secuencia mensual heredada inconsistente bloquea la transición sin auditoría' do
    detalle = DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @periodo_id)
    detalle.update!(enero: nil, febrero: true, marzo: false)
    respuesta = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: @periodo_id, mes: 2,
      accion: 'close_month', actor: User.find(@usuario_id), motivo: 'Cierre').ejecutar
    refute respuesta.status_valid
    assert_includes respuesta.get_msgs.to_a.join(' '), 'secuencia mensual'
    assert_equal true, detalle.reload.febrero
    assert_equal 0, TransicionMensualPeriodoFiscal.where(periodo_fiscal_id: @periodo_id).count
  end

  test 'reabrir el último mes conserva cada transición y bloquea saltos' do
    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo_id).update_all(
      Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { nil }
    )
    actor = User.find(@usuario_id)
    transicionar = lambda do |mes, accion|
      Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: @periodo_id, mes: mes,
        accion: accion, actor: actor, motivo: 'Corrección mensual').ejecutar
    end
    refute transicionar.call(2, 'open_month').status_valid
    %w[open_month close_month reopen_month close_month].each do |accion|
      respuesta = transicionar.call(1, accion)
      assert respuesta.status_valid, respuesta.get_msgs.to_a.join(' ')
    end
    transiciones = TransicionMensualPeriodoFiscal.where(periodo_fiscal_id: @periodo_id).order(:id)
    assert_equal [[nil, true], [true, false], [false, true], [true, false]],
      transiciones.pluck(:estado_anterior, :estado_nuevo)
    assert_equal [actor.id], transiciones.pluck(:actor_id).uniq
    assert_equal false, DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @periodo_id).enero
  end

  test 'crear un ejercicio no acepta rangos parciales ni superpuestos' do
    [
      { fecha_inicio: '2027-02-01', fecha_cierre: '2027-12-31' },
      { fecha_inicio: '2026-01-01', fecha_cierre: '2026-12-31' }
    ].each do |rango|
      respuesta = PeriodoFiscal.create_periodo_fiscal(rango, true)
      refute respuesta.status_valid
    end
    assert_equal 1, PeriodoFiscal.where(fecha_inicio: Date.new(2026, 1, 1)).count
    refute PeriodoFiscal.exists?(fecha_inicio: Date.new(2027, 2, 1))
  end

  test 'el cierre anual rechaza rangos heredados incompletos' do
    PeriodoFiscal.where(id: @periodo_id).update_all(fecha_inicio: Date.new(2026, 2, 1))
    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) { cerrar_periodo_original('cierre-rango-incompleto') }
    assert_includes error.message, 'enero a diciembre'
    assert_equal true, PeriodoFiscal.find(@periodo_id).is_open
    assert_equal 0, CierreAnual.where(periodo_fiscal_id: @periodo_id).count
  end

  test 'bloquea si la cuenta puente tiene saldo acumulado validado de ejercicios anteriores' do
    ahora = Time.current
    periodo_anterior_id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2025, 1, 1), fecha_cierre: Date.new(2025, 12, 31), estado: true, is_open: false,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    crear_movimiento_puente(periodo_anterior_id, Date.new(2025, 11, 30), 'debito', 25)

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      cerrar_periodo_original('close-with-prior-bridge-balance')
    end

    assert_includes error.message, 'P-'
    assert_includes error.message, 'saldo acumulado de 25.0'
    assert_includes error.message, 'cuenta puente vacía'
    assert_equal 0, CierreAnual.count
    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id, tipo: AsientoContable.cierre_anual).count
  end

  test 'bloquea si existe un movimiento ajeno validado en la cuenta puente durante el ejercicio' do
    crear_movimiento_puente(@periodo_id, Date.new(2026, 5, 15), 'credito', 12.5)

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      cerrar_periodo_original('close-with-current-bridge-movement')
    end

    assert_includes error.message, 'saldo acumulado de -12.5'
    assert_equal 0, CierreAnual.count
    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id, tipo: AsientoContable.cierre_anual).count
  end

  test 'el reverso conserva la cuenta control original aunque la auxiliar cambie de padre' do
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-historical-control')
    control_nuevo_id = crear_cuenta(GrupoCuenta.first.id, 'Control nominal nuevo', 'CN-NUEVO', 'N', true, nil, Time.current)
    CuentaContable.where(id: @ingreso_id).update_all(cuenta_control_id: control_nuevo_id)

    reverso = servicio.ejecutar(periodo_id: @periodo_id, accion: 'reopen_year', actor: User.find(@usuario_id), motivo: 'Reverso', request_key: 'reopen-historical-control')
    detalle_original = cierre.asientos_cierre.flat_map(&:detalles_asientos_contables).find do |detalle|
      detalle.cuenta_contable_auxiliar_id == @ingreso_id
    end
    detalle_reverso = reverso.asientos_reverso.flat_map(&:detalles_asientos_contables).find do |detalle|
      detalle.origen_detalle_id == detalle_original.id
    end

    assert_equal @control_nominal_id, detalle_reverso.cuenta_contable_control_id
    refute_equal control_nuevo_id, detalle_reverso.cuenta_contable_control_id
  end

  test 'no permite reabrir con política de período original si un período posterior cerrado tiene actividad' do
    cerrar_periodo_original('reopen-activity-guard')
    posterior_id = crear_periodo_fiscal_cerrado(2027, Time.current)
    crear_asiento_origen_en_periodo(posterior_id, Date.new(2027, 12, 31), Time.current)
    periodo = PeriodoFiscal.find(@periodo_id)

    error_guard = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.send(:validar_ultimo_ejercicio!, periodo)
    end
    assert_includes error_guard.message, 'actividad contable'

    error_operacion = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'reopen_year', actor: User.find(@usuario_id), motivo: 'Reapertura', request_key: 'reopen-after-activity')
    end
    assert_includes error_operacion.message, 'Revierta o regularice'
    assert_equal false, periodo.reload.is_open
  end

  test 'no permite reabrir con política de período original si existe cierre anual posterior cerrado' do
    cerrar_periodo_original('reopen-later-close-guard')
    posterior_id = crear_periodo_fiscal_cerrado(2027, Time.current)
    CierreAnual.create!(
      periodo_fiscal_id: posterior_id, actor_id: @usuario_id, generacion: 1,
      request_key: 'posterior-cierre', request_fingerprint: 'posterior-cierre-fingerprint',
      accion: 'close_year', estado: 'cerrado', motivo: 'Cierre posterior',
      configuracion_snapshot: {}, fecha_aplicacion: Date.new(2027, 12, 31)
    )

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'reopen_year', actor: User.find(@usuario_id), motivo: 'Reapertura', request_key: 'reopen-after-later-close')
    end

    assert_includes error.message, 'cierre anual'
    assert_equal false, PeriodoFiscal.find(@periodo_id).is_open
  end

  test 'siguiente período abierto registra ajuste reverso sin reabrir el ejercicio histórico' do
    configuracion = ConfiguracionCierreAnual.find_by!(singleton_key: 'principal')
    configuracion.update!(fecha_reverso: 'siguiente_periodo_abierto')
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-next-001')
    ahora = Time.current
    periodo_siguiente_id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2027, 1, 1), fecha_cierre: Date.new(2027, 12, 31), estado: true, is_open: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    detalle = Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with do |mes|
      mes == 'enero' ? true : nil
    end
    DetallePeriodoFiscal.insert_all!([detalle.merge(periodo_fiscal_id: periodo_siguiente_id, created_at: ahora, updated_at: ahora)])

    ajuste = servicio.ejecutar(periodo_id: @periodo_id, accion: 'reverse_close', actor: User.find(@usuario_id), motivo: 'Ajuste autorizado', request_key: 'reverse-next-001')
    asiento_original = cierre.asientos_cierre.first
    asiento_ajuste = ajuste.asientos_reverso.first

    assert_equal 'ajuste_registrado', ajuste.estado
    assert_equal Date.new(2027, 1, 1), ajuste.fecha_aplicacion
    assert_equal Date.new(2027, 1, 1), asiento_ajuste.fecha_equivalente
    assert_equal false, PeriodoFiscal.find(@periodo_id).is_open
    assert_equal true, CabezaAsientoContable.exists?(asiento_original.id)
  end

  test 'el destino del ajuste exige meses cerrados previos, un solo mes abierto y meses posteriores pendientes' do
    cerrar_con_reverso_posterior
    posterior_id = crear_periodo_fiscal_abierto(2027, Time.current)
    configurar_mes_abierto(posterior_id, 'febrero', enero: false, marzo: nil)

    ajuste = servicio.ejecutar(periodo_id: @periodo_id, accion: 'reverse_close', actor: User.find(@usuario_id), motivo: 'Ajuste', request_key: 'reverse-sequential-month')

    assert_equal Date.new(2027, 2, 1), ajuste.fecha_aplicacion
    assert_equal Date.new(2027, 2, 1), ajuste.asientos_reverso.first.fecha_equivalente
  end

  test 'el destino del ajuste bloquea estados mensuales múltiples o fuera de secuencia' do
    cerrar_con_reverso_posterior
    posterior_id = crear_periodo_fiscal_abierto(2027, Time.current)
    detalle = DetallePeriodoFiscal.find_by!(periodo_fiscal_id: posterior_id)
    casos_invalidos = [
      { enero: true, febrero: true },
      { enero: nil, febrero: true },
      { enero: false, febrero: true, marzo: false }
    ]

    casos_invalidos.each_with_index do |cambios, indice|
      configurar_mes_abierto(posterior_id, 'febrero', **cambios)
      error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
        servicio.ejecutar(periodo_id: @periodo_id, accion: 'reverse_close', actor: User.find(@usuario_id), motivo: 'Ajuste', request_key: "reverse-invalid-sequence-#{indice}")
      end
      assert_includes error.message, 'secuencia'
    end
    assert_equal true, PeriodoFiscal.find(posterior_id).is_open
    assert_equal true, DetallePeriodoFiscal.find(detalle.id).febrero
  end

  test 'el destino del ajuste bloquea varios ejercicios posteriores abiertos' do
    cerrar_con_reverso_posterior
    posterior_id = crear_periodo_fiscal_abierto(2027, Time.current)
    configurar_mes_abierto(posterior_id, 'enero')
    crear_periodo_fiscal_abierto(2028, Time.current)

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'reverse_close', actor: User.find(@usuario_id), motivo: 'Ajuste', request_key: 'reverse-multiple-destinations')
    end

    assert_includes error.message, 'exactamente un ejercicio posterior abierto'
    assert_equal 0, CierreAnual.where(periodo_fiscal_id: @periodo_id, accion: 'reverse_close').count
  end

  test 'el mes de destino debe estar completo dentro del rango fiscal' do
    cerrar_con_reverso_posterior
    ahora = Time.current
    periodo_id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2027, 1, 15), fecha_cierre: Date.new(2027, 12, 31), estado: true, is_open: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    meses = Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with do |mes|
      mes == 'enero' ? true : nil
    end
    DetallePeriodoFiscal.insert_all!([meses.merge(periodo_fiscal_id: periodo_id, created_at: ahora, updated_at: ahora)])

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'reverse_close', actor: User.find(@usuario_id), motivo: 'Ajuste', request_key: 'reverse-incomplete-month')
    end

    assert_includes error.message, 'debe estar completo'
  end

  test 'bloquea asiento activo con is_validated null' do
    CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).update_all(is_validated: nil)
    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-null-001')
    end

    assert_includes error.message, 'sin validar'
    assert_equal 0, CierreAnual.count
  end

  test 'el cierre mensual bloquea asientos activos sin validar incluso con valor null' do
    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo_id).update_all(
      Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { false }.merge('diciembre' => true)
    )
    CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id).update_all(is_validated: nil)
    respuesta = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: @periodo_id, mes: 12,
      accion: 'close_month', actor: User.find(@usuario_id), motivo: 'Cierre').ejecutar

    refute respuesta.status_valid
    assert_includes respuesta.get_msgs.to_a.join(' '), 'sin validar'
    assert_equal true, DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @periodo_id).diciembre
    assert_equal 0, TransicionMensualPeriodoFiscal.where(periodo_fiscal_id: @periodo_id).count
  end

  test 'rechaza un mes pendiente y una configuración incompleta' do
    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo_id).update_all(noviembre: nil)
    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-month-pending')
    end
    assert_includes error.message, '12 meses'

    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo_id).update_all(noviembre: false)
    ConfiguracionCierreAnual.find_by!(singleton_key: 'principal').update!(fecha_reverso: nil)
    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-config-incomplete')
    end
    assert_includes error.message, 'incompleta'
  end

  test 'bloquea contabilizaciones automáticas pendientes' do
    ahora = Time.current
    ContabilizacionAutomatica.insert_all!([{
      idempotency_key: 'cierre-pendiente-test', evento_key: 'factura_venta', origen_type: 'CabeceraFactura', origen_id: 999,
      revision: 1, fingerprint: 'fingerprint', plantilla_key: 'factura_venta', plantilla_version: 1,
      fecha: Date.new(2026, 12, 20), estado: 'pendiente', intentos: 0, created_at: ahora, updated_at: ahora
    }])

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-pending-auto')
    end
    assert_includes error.message, 'contabilizaciones automáticas pendientes'
  end

  test 'alcance manual bloquea saldo inactivo fuera de selección incluso si se cancela entre entidades' do
    inactiva_id = crear_cuenta(GrupoCuenta.first.id, 'Inactiva fuera de selección', 'INACTIVA-MANUAL', 'N', false, @control_nominal_id, Time.current, estado: false)
    crear_asiento_nominal_dimensional(inactiva_id, 'debito', 'Cliente', 101, 10)
    crear_asiento_nominal_dimensional(inactiva_id, 'credito', 'Cliente', 202, 10)
    configurar_alcance_manual([@ingreso_id, @gasto_id])

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre manual', request_key: 'close-manual-inactive-outside')
    end
    assert_includes error.message, 'INACTIVA-MANUAL'
    assert_includes error.message, 'Amplíe la selección o regularice'
    assert_equal 0, CierreAnual.count
    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id, tipo: AsientoContable.cierre_anual).count

    crear_asiento_nominal_dimensional(inactiva_id, 'credito', 'Cliente', 101, 10)
    crear_asiento_nominal_dimensional(inactiva_id, 'debito', 'Cliente', 202, 10)
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre manual regularizado', request_key: 'close-manual-inactive-regularized')
    refute_includes cierre.configuracion_snapshot['cuentas_nominales_procesadas'].map { |cuenta| cuenta['id'] }, inactiva_id
  end

  test 'alcance manual bloquea saldos activos fuera de selección por dimensión y permite cerrar al seleccionarlas' do
    activa_id = crear_cuenta(GrupoCuenta.first.id, 'Activa fuera de selección', 'ACTIVA-MANUAL', 'N', false, @control_nominal_id, Time.current)
    crear_asiento_nominal_dimensional(activa_id, 'debito', 'Cliente', 101, 10)
    crear_asiento_nominal_dimensional(activa_id, 'credito', 'Cliente', 202, 10)
    configurar_alcance_manual([@ingreso_id, @gasto_id])

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre manual', request_key: 'close-manual-active-outside')
    end
    assert_includes error.message, 'ACTIVA-MANUAL'
    assert_equal 0, CierreAnual.count
    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo_id, tipo: AsientoContable.cierre_anual).count

    configurar_alcance_manual([@ingreso_id, @gasto_id, activa_id])
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre manual ampliado', request_key: 'close-manual-active-selected')
    assert_includes cierre.configuracion_snapshot['cuentas_nominales_procesadas'].map { |cuenta| cuenta['id'] }, activa_id
  end

  test 'incluye saldo nominal inactivo si la política lo permite y bloquea si se selecciona el control' do
    inactiva_id = crear_cuenta(GrupoCuenta.first.id, 'Ingreso inactivo', 'INACTIVA-ALL', 'N', false, @control_nominal_id, Time.current, estado: false)
    estado_nulo_id = crear_cuenta(GrupoCuenta.first.id, 'Ingreso sin estado', 'ESTADO-NULL', 'N', false, @control_nominal_id, Time.current, estado: nil)
    crear_asiento_inactivo(inactiva_id, Time.current)
    crear_asiento_inactivo(estado_nulo_id, Time.current)
    configuracion = ConfiguracionCierreAnual.find_by!(singleton_key: 'principal')
    configuracion.update!(nominal_inactiva: 'bloquear_con_saldo')

    error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
      servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-block-inactive')
    end
    assert_includes error.message, 'INACTIVA-ALL'
    assert_includes error.message, 'ESTADO-NULL'
    assert_equal 0, CierreAnual.count

    configuracion.update!(nominal_inactiva: 'incluir_saldo')
    cierre = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-include-inactive')
    assert_includes cierre.configuracion_snapshot['cuentas_nominales_procesadas'].map { |cuenta| cuenta['id'] }, inactiva_id
    assert_includes cierre.configuracion_snapshot['cuentas_nominales_procesadas'].map { |cuenta| cuenta['id'] }, estado_nulo_id
  end

  test 'consolidado agrupa la entidad y por_entidad conserva la entidad y cuenta común' do
    crear_asiento_origen_en_periodo(@periodo_id, Date.new(2026, 12, 31), Time.current,
      entidad: ['Cliente', 771], cuenta_comun: true)
    configuracion = ConfiguracionCierreAnual.find_by!(singleton_key: 'principal')
    configuracion.update!(tratamiento_dimensiones: 'consolidado')
    consolidado = servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre consolidado', request_key: 'close-consolidated')
    detalles_consolidados = consolidado.asientos_cierre.flat_map { |asiento| asiento.detalles_asientos_contables.to_a }
    assert detalles_consolidados.all? { |detalle| detalle.entidad_type.nil? && detalle.entidad_id.nil? }

    # Se crea otro ejercicio aislado para comprobar la política por entidad.
    periodo_id = crear_periodo_fiscal_abierto(2027, Time.current)
    crear_asiento_origen_en_periodo(periodo_id, Date.new(2027, 12, 31), Time.current, entidad: ['Cliente', 771], cuenta_comun: true)
    configuracion.update!(tratamiento_dimensiones: 'por_entidad')
    cierre_por_entidad = servicio.ejecutar(periodo_id: periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre por entidad', request_key: 'close-by-entity')
    detalle_atribuido = cierre_por_entidad.asientos_cierre.flat_map { |asiento| asiento.detalles_asientos_contables.to_a }
      .find { |detalle| detalle.entidad_type == 'Cliente' && detalle.entidad_id == 771 }
    assert_equal true, detalle_atribuido&.cuenta_comun
  end

  test 'revierte asiento y auditoría juntos aunque un caller rescate la excepción' do
    contabilizador = servicio
    contabilizador.stub(:crear_asiento!, ->(*) { raise Contabilidad::CierreAnual::ErrorCierre, 'fallo simulado' }) do
      ActiveRecord::Base.transaction do
        assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
          contabilizador.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: 'close-failure-atomic')
        end
        assert_equal 0, CierreAnual.count
        assert_equal true, PeriodoFiscal.find(@periodo_id).is_open
      end
    end
    assert_equal 0, CabezaAsientoContable.where(cierre_anual_id: CierreAnual.select(:id)).count
  end

  private

  def servicio
    Contabilidad::CierreAnual.new
  end

  def cerrar_periodo_original(request_key)
    servicio.ejecutar(periodo_id: @periodo_id, accion: 'close_year', actor: User.find(@usuario_id), motivo: 'Cierre', request_key: request_key)
  end

  def cerrar_con_reverso_posterior
    ConfiguracionCierreAnual.find_by!(singleton_key: 'principal').update!(fecha_reverso: 'siguiente_periodo_abierto')
    cerrar_periodo_original('close-before-reverse-destination')
  end

  def crear_periodo_fiscal_cerrado(anio, ahora)
    periodo_id = crear_periodo_fiscal_abierto(anio, ahora)
    PeriodoFiscal.where(id: periodo_id).update_all(is_open: false)
    periodo_id
  end

  def configurar_mes_abierto(periodo_id, mes_abierto, **cambios)
    indice_abierto = Contabilidad::TransicionMensualPeriodoFiscal::MESES.index(mes_abierto)
    valores = Contabilidad::TransicionMensualPeriodoFiscal::MESES.each_with_index.to_h do |mes, indice|
      [mes, indice == indice_abierto ? true : (indice < indice_abierto ? false : nil)]
    end
    DetallePeriodoFiscal.where(periodo_fiscal_id: periodo_id).update_all(valores.merge(cambios.transform_keys(&:to_s)))
  end

  def configurar_alcance_manual(cuenta_ids)
    configuracion = ConfiguracionCierreAnual.find_by!(singleton_key: 'principal')
    configuracion.alcance_cuentas_nominales = 'seleccion_manual'
    configuracion.tratamiento_dimensiones = 'por_entidad'
    configuracion.cuentas_nominales_cierre_anual = cuenta_ids.map do |id|
      CuentaNominalCierreAnual.new(cuenta_contable_id: id)
    end
    configuracion.save!
  end

  def crear_asiento_nominal_dimensional(cuenta_id, lado, entidad_type, entidad_id, monto)
    ahora = Time.current
    cuenta = CuentaContable.find(cuenta_id)
    asiento_id = CabezaAsientoContable.insert_all!([{
      usuario_creador_id: @usuario_id, periodo_fiscal_id: @periodo_id, tipo: AsientoContable.manual,
      fecha_equivalente: Date.new(2026, 11, 30), estado: true, is_validated: true, codigo: "TEST-MANUAL-DIM-#{SecureRandom.hex(4)}",
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    valor_debito = lado == 'debito' ? monto : nil
    valor_credito = lado == 'credito' ? monto : nil
    efectivo_debito = lado == 'credito' ? monto : nil
    efectivo_credito = lado == 'debito' ? monto : nil
    DetalleAsientoContable.insert_all!([
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: cuenta_id, cuenta_contable_control_id: cuenta.cuenta_control_id,
        valor_debito: valor_debito, valor_credito: valor_credito, valor_debito_decimal: valor_debito, valor_credito_decimal: valor_credito,
        entidad_type: entidad_type, entidad_id: entidad_id, cuenta_comun: true, created_at: ahora, updated_at: ahora },
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @efectivo_id, cuenta_contable_control_id: @control_real_id,
        valor_debito: efectivo_debito, valor_credito: efectivo_credito, valor_debito_decimal: efectivo_debito, valor_credito_decimal: efectivo_credito,
        entidad_type: nil, entidad_id: nil, cuenta_comun: false, created_at: ahora, updated_at: ahora }
    ])
  end

  def crear_movimiento_puente(periodo_id, fecha, lado, monto)
    ahora = Time.current
    asiento_id = CabezaAsientoContable.insert_all!([{
      usuario_creador_id: @usuario_id, periodo_fiscal_id: periodo_id, tipo: AsientoContable.manual,
      fecha_equivalente: fecha, estado: true, is_validated: true, codigo: "TEST-PUENTE-#{SecureRandom.hex(4)}",
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    debito_puente = lado == 'debito' ? monto : nil
    credito_puente = lado == 'credito' ? monto : nil
    debito_efectivo = lado == 'credito' ? monto : nil
    credito_efectivo = lado == 'debito' ? monto : nil
    DetalleAsientoContable.insert_all!([
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @puente_id, cuenta_contable_control_id: @control_real_id,
        valor_debito: debito_puente, valor_credito: credito_puente, valor_debito_decimal: debito_puente, valor_credito_decimal: credito_puente,
        created_at: ahora, updated_at: ahora },
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @efectivo_id, cuenta_contable_control_id: @control_real_id,
        valor_debito: debito_efectivo, valor_credito: credito_efectivo, valor_debito_decimal: debito_efectivo, valor_credito_decimal: credito_efectivo,
        created_at: ahora, updated_at: ahora }
    ])
  end

  def saldo_puente_hasta(fecha_corte)
    movimientos = DetalleAsientoContable.joins(:cabeza_asiento_contable)
      .where(cuenta_contable_auxiliar_id: @puente_id)
      .where(cabezas_asientos_contables: { estado: true, is_validated: true })
      .where('cabezas_asientos_contables.fecha_equivalente <= ?', fecha_corte)
      .pluck(:valor_debito_decimal, :valor_credito_decimal, :valor_debito, :valor_credito)
    movimientos.sum(BigDecimal('0')) do |debito_decimal, credito_decimal, debito_float, credito_float|
      debito = BigDecimal((debito_decimal.nil? ? debito_float || 0 : debito_decimal).to_s)
      credito = BigDecimal((credito_decimal.nil? ? credito_float || 0 : credito_decimal).to_s)
      debito - credito
    end
  end

  def crear_usuario(ahora, token)
    User.insert_all!([{
      uid: SecureRandom.uuid, provider: 'email', email: "cierre-#{token}@example.test", usuario: "cierre-#{token}",
      nombre: 'Test', apellido: 'Cierre', sexo: 'M', telefono: '0000000000', fecha_nacimiento: Date.new(1990, 1, 1),
      estado: true, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
  end

  def crear_cuenta(grupo_id, descripcion, codigo, tipo, control, control_id, ahora, estado: true)
    CuentaContable.insert_all!([{
      grupo_cuenta_id: grupo_id, descripcion: descripcion, codigo: codigo, nivel: control ? 1 : 2,
      origen: 'test', tipo: tipo, is_control: control, estado: estado, cuenta_control_id: control_id,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
  end

  def crear_asiento_origen(ahora)
    crear_asiento_origen_en_periodo(@periodo_id, Date.new(2026, 12, 31), ahora)
  end

  def crear_asiento_origen_en_periodo(periodo_id, fecha, ahora, entidad: nil, cuenta_comun: false)
    asiento_id = CabezaAsientoContable.insert_all!([{
      usuario_creador_id: @usuario_id, periodo_fiscal_id: periodo_id, tipo: AsientoContable.manual,
      fecha_equivalente: fecha, estado: true, is_validated: true, codigo: "TEST-CIERRE-ORIGEN-#{fecha.year}-#{SecureRandom.hex(3)}",
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    entidad_type, entidad_id = entidad
    DetalleAsientoContable.insert_all!([
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @gasto_id, cuenta_contable_control_id: @control_nominal_id,
        valor_debito: 60.0, valor_debito_decimal: BigDecimal('60'), valor_credito: nil, valor_credito_decimal: nil, entidad_type: entidad_type, entidad_id: entidad_id,
        cuenta_comun: cuenta_comun, created_at: ahora, updated_at: ahora },
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @efectivo_id, cuenta_contable_control_id: @control_real_id,
        valor_debito: 40.0, valor_debito_decimal: BigDecimal('40'), valor_credito: nil, valor_credito_decimal: nil,
        entidad_type: nil, entidad_id: nil, cuenta_comun: false, created_at: ahora, updated_at: ahora },
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @ingreso_id, cuenta_contable_control_id: @control_nominal_id,
        valor_debito: nil, valor_debito_decimal: nil, valor_credito: 100.0, valor_credito_decimal: BigDecimal('100'), entidad_type: entidad_type, entidad_id: entidad_id,
        cuenta_comun: cuenta_comun, created_at: ahora, updated_at: ahora }
    ])
  end

  def crear_asiento_inactivo(cuenta_id, ahora)
    asiento_id = CabezaAsientoContable.insert_all!([{
      usuario_creador_id: @usuario_id, periodo_fiscal_id: @periodo_id, tipo: AsientoContable.manual,
      fecha_equivalente: Date.new(2026, 11, 30), estado: true, is_validated: true, codigo: "TEST-INACTIVA-#{SecureRandom.hex(3)}",
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    DetalleAsientoContable.insert_all!([
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: cuenta_id, cuenta_contable_control_id: @control_nominal_id,
        valor_debito: 10.0, valor_debito_decimal: BigDecimal('10'), valor_credito: nil, valor_credito_decimal: nil, created_at: ahora, updated_at: ahora },
      { cabeza_asiento_contable_id: asiento_id, cuenta_contable_auxiliar_id: @efectivo_id, cuenta_contable_control_id: @control_real_id,
        valor_debito: nil, valor_debito_decimal: nil, valor_credito: 10.0, valor_credito_decimal: BigDecimal('10'), created_at: ahora, updated_at: ahora }
    ])
  end

  def crear_periodo_fiscal_abierto(anio, ahora)
    periodo_id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(anio, 1, 1), fecha_cierre: Date.new(anio, 12, 31), estado: true, is_open: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    meses = Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { false }
    DetallePeriodoFiscal.insert_all!([meses.merge(periodo_fiscal_id: periodo_id, created_at: ahora, updated_at: ahora)])
    periodo_id
  end
end
