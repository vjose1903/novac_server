require 'test_helper'

class UseDecimalPhysicalInventoryQuantitiesTest < ActiveSupport::TestCase
  test 'migration conserva doce decimales en existencia y movimientos físicos' do
    migration = File.read(Rails.root.join('db/migrate/20261127120000_use_decimal_physical_inventory_quantities.rb'))

    assert_includes migration, 'change_column :articulos, :existencia, :decimal'
    assert_includes migration, 'change_column :movimientos_inventarios, :cantidad_en_unidades, :decimal'
    assert_includes migration, 'precision: 30'
    assert_includes migration, 'scale: 12'
    assert_includes migration, 'ROUND(existencia::numeric, 12)'
    assert_includes migration, 'ActiveRecord::IrreversibleMigration'
  end

  test 'schema declara numeric 30 12 para existencia y cantidad física' do
    schema = File.read(Rails.root.join('db/schema.rb'))

    assert_match(/t\.decimal "existencia", precision: 30, scale: 12/, schema)
    assert_match(/t\.decimal "cantidad_en_unidades", precision: 30, scale: 12/, schema)
  end
end
