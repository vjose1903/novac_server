require 'test_helper'
require 'minitest/mock'

class ContabilidadCierreFaltantesFiscalTest < ActiveSupport::TestCase
  setup do
    ahora = Time.current
    token = SecureRandom.hex(6)
    actor_id = User.insert_all!([{
      uid: SecureRandom.uuid, provider: 'email', email: "faltantes-#{token}@example.test", usuario: "faltantes-#{token}",
      nombre: 'Faltantes', apellido: 'Prueba', sexo: 'i', telefono: '0000000000', fecha_nacimiento: Date.new(1990, 1, 1),
      estado: true, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    @actor = User.find(actor_id)
    @periodo = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2041, 1, 1), fecha_cierre: Date.new(2041, 12, 31), estado: true, is_open: true,
      created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    DetallePeriodoFiscal.insert_all!([Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { nil }
      .merge('enero' => true, 'periodo_fiscal_id' => @periodo, 'created_at' => ahora, 'updated_at' => ahora)])
    @control = Object.new
    @control.define_singleton_method(:verificar!) do |fecha_corte:|
      raise Inventario::ControlCierreFaltantes::Error, "Faltante pendiente al #{fecha_corte}"
    end
  end

  test 'el cierre mensual conserva el mes abierto cuando faltantes bloquean el corte' do
    Inventario::ControlCierreFaltantes.stub(:new, @control) do
      respuesta = Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id: @periodo, mes: 1,
        accion: 'close_month', actor: @actor, motivo: 'Cierre').ejecutar
      refute respuesta.status_valid
      assert_includes respuesta.get_msgs.to_a.join(' '), '2041-01-31'
    end
    assert_equal true, DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @periodo).enero
    assert_equal 0, TransicionMensualPeriodoFiscal.where(periodo_fiscal_id: @periodo).count
  end

  test 'el cierre anual no crea asiento ni operación si faltantes bloquean el corte' do
    DetallePeriodoFiscal.where(periodo_fiscal_id: @periodo).update_all(
      Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { false }
    )
    Inventario::ControlCierreFaltantes.stub(:new, @control) do
      error = assert_raises(Contabilidad::CierreAnual::ErrorCierre) do
        Contabilidad::CierreAnual.new.ejecutar(periodo_id: @periodo, accion: 'close_year', actor: @actor,
          motivo: 'Cierre', request_key: 'cierre-faltantes')
      end
      assert_includes error.message, '2041-12-31'
    end
    assert_equal true, PeriodoFiscal.find(@periodo).is_open
    assert_equal 0, CierreAnual.where(periodo_fiscal_id: @periodo).count
    assert_equal 0, CabezaAsientoContable.where(periodo_fiscal_id: @periodo).count
  end
end
