require 'test_helper'

class ContabilidadAperturaContableTest < ActiveSupport::TestCase
  setup do
    ahora = Time.current
    token = SecureRandom.hex(6)
    @actor_id = User.insert_all!([{
      uid: SecureRandom.uuid, provider: 'email', email: "apertura-#{token}@example.test", usuario: "apertura-#{token}",
      nombre: 'Apertura', apellido: 'Prueba', sexo: 'i', telefono: '0000000000', fecha_nacimiento: Date.new(1990, 1, 1),
      estado: true, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    @actor = User.find(@actor_id)
    @anterior = periodo(2025, false, ahora)
    @periodo = periodo(2026, true, ahora)
    DetallePeriodoFiscal.insert_all!([Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { nil }
      .merge('enero' => true, 'periodo_fiscal_id' => @periodo, 'created_at' => ahora, 'updated_at' => ahora)])
    grupo = GrupoCuenta.insert_all!([{
      descripcion: "Patrimonio #{token}", grupo: 3, origen: 'test', tipo: 'test', estado: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    control = cuenta(grupo, "C-#{token}", true, nil, ahora)
    @cuentas = [cuenta(grupo, "A-#{token}", false, control, ahora), cuenta(grupo, "B-#{token}", false, control, ahora)]
    @cuentas.each do |id|
      ClasificacionFinancieraCuenta.create!(cuenta_contable_id: id, vigente_desde: Date.new(2025, 1, 1),
        balance_categoria: 'patrimonio', actor: @actor, motivo: 'Clasificación sintética')
    end
    @asiento = CabezaAsientoContable.insert_all!([{
      usuario_creador_id: @actor_id, periodo_fiscal_id: @anterior, tipo: AsientoContable.manual,
      fecha_equivalente: Date.new(2025, 12, 31), estado: true, is_validated: true,
      codigo: "AP-#{token}", comentario: 'APERTURA CONTABLE: prueba sintética', created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    DetalleAsientoContable.insert_all!([
      { cabeza_asiento_contable_id: @asiento, cuenta_contable_auxiliar_id: @cuentas.first, cuenta_contable_control_id: control,
        valor_debito_decimal: 100, valor_credito_decimal: nil, cuenta_comun: false, created_at: ahora, updated_at: ahora },
      { cabeza_asiento_contable_id: @asiento, cuenta_contable_auxiliar_id: @cuentas.last, cuenta_contable_control_id: control,
        valor_debito_decimal: nil, valor_credito_decimal: 100, cuenta_comun: false, created_at: ahora, updated_at: ahora }
    ])
    @servicio = Contabilidad::AperturaContable.new
  end

  test 'captura y aprueba sin duplicar GL, conserva evidencia e impide alteraciones' do
    assert_no_difference(['CabezaAsientoContable.count', 'DetalleAsientoContable.count']) do
      borrador = crear('crear-1')
      assert_equal borrador.id, crear('crear-1').id
      assert_equal %w[patrimonio patrimonio], borrador.lineas.order(:id).map { |l| l.snapshot.dig('evidencia', 'tipo') }
      aprobada = @servicio.aprobar!(apertura_id: borrador.id, request_key: 'aprobar-1', actor: @actor)
      assert_equal 'aprobada', aprobada.estado
      assert_equal aprobada.id, @servicio.aprobar!(apertura_id: aprobada.id, request_key: 'aprobar-1', actor: @actor).id
      assert_raises(Contabilidad::AperturaContable::Error) do
        @servicio.aprobar!(apertura_id: aprobada.id, request_key: 'otra', actor: @actor)
      end
      linea = DetalleAsientoContable.find_by!(cabeza_asiento_contable_id: @asiento, cuenta_contable_auxiliar_id: @cuentas.first)
      assert_raises(ActiveRecord::RecordNotSaved) { linea.update!(valor_debito: 1) }
    end
  end

  test 'rechaza auxiliares sin evidencia y no deja borradores parciales' do
    ClasificacionFinancieraCuenta.where(cuenta_contable_id: @cuentas.last).delete_all
    error = assert_raises(Contabilidad::AperturaContable::Error) { crear('sin-evidencia') }
    assert_includes error.message, 'falta evidencia'
    assert_equal 0, AperturaContable.where(periodo_fiscal_id: @periodo).count
  end

  test 'revalida el GL al aprobar y conserva el borrador al detectar cambios' do
    borrador = crear('crear-drift')
    DetalleAsientoContable.where(cabeza_asiento_contable_id: @asiento, cuenta_contable_auxiliar_id: @cuentas.first)
      .update_all(valor_debito_decimal: 99)
    assert_raises(Contabilidad::AperturaContable::Error) do
      @servicio.aprobar!(apertura_id: borrador.id, request_key: 'aprobar-drift', actor: @actor)
    end
    assert_equal 'borrador', borrador.reload.estado
    descartada = @servicio.descartar!(apertura_id: borrador.id, request_key: 'descartar-1', motivo: 'Corregir GL', actor: @actor)
    assert_equal 'descartada', descartada.estado
    assert_equal descartada.id, @servicio.descartar!(apertura_id: borrador.id, request_key: 'descartar-1', motivo: 'Corregir GL', actor: @actor).id
  end

  private

  def crear(clave)
    @servicio.crear!(periodo_id: @periodo, asiento_ids: [@asiento], request_key: clave, actor: @actor)
  end

  def periodo(anio, abierto, ahora)
    PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(anio, 1, 1), fecha_cierre: Date.new(anio, 12, 31), estado: true, is_open: abierto,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
  end

  def cuenta(grupo, codigo, control, padre, ahora)
    CuentaContable.insert_all!([{
      grupo_cuenta_id: grupo, descripcion: codigo, codigo: codigo, nivel: control ? 1 : 2, origen: 'C', tipo: 'R',
      is_control: control, estado: true, cuenta_control_id: padre, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
  end
end
