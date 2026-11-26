require 'test_helper'
require_relative '../../db/migrate/20261126220000_add_stock_event_snapshot_to_advanced_invoices'

class AddStockEventSnapshotToAdvancedInvoicesTest < ActiveSupport::TestCase
  test 'backfill de retirado usa solo conduces activos de facturas adelantadas' do
    sql = AddStockEventSnapshotToAdvancedInvoices::RETIRADO_ACTIVO_BACKFILL_SQL

    assert_match(/SUM\(detalle_conduces\.cantidad_en_unidades\)/, sql)
    assert_match(/cabecera_conduces\.estado = TRUE/, sql)
    assert_match(/COALESCE\(/, sql)
    assert_match(/cabecera_facturas\.is_adelantada = TRUE/, sql)
  end
end
