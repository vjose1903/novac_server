require 'test_helper'

class PeriodoFiscalSerializerTest < ActiveSupport::TestCase
  test 'un período heredado sin detalle mensual se serializa sin inventar un mes abierto' do
    ahora = Time.current
    id = PeriodoFiscal.insert_all!([{
      fecha_inicio: Date.new(2088, 1, 1), fecha_cierre: Date.new(2088, 12, 31),
      estado: true, is_open: false, created_at: ahora, updated_at: ahora
    }], returning: %w[id]).rows.first.first
    periodo = PeriodoFiscal.find(id)

    assert_nil periodo.get_first_null_month
    assert_nil periodo.get_actual_open_month
    assert_nil periodo.prev_month_open
    assert_nil periodo.actual_month_open
    assert_nil periodo.next_month_open
    serializado = fast_serialize_parser([periodo], { all: true }).first
    assert_nil serializado[:detalle_periodo_fiscal]
    assert_nil serializado[:actual_month_open]
  end
end
