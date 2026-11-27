require 'test_helper'

class CreateProductionIngredientSnapshotsTest < ActiveSupport::TestCase
  test 'crea snapshots de insumos tanto para producción normal como histórica' do
    migration = File.read(Rails.root.join('db/migrate/20261127090000_create_production_ingredient_snapshots.rb'))
    schema = File.read(Rails.root.join('db/schema.rb'))

    assert_includes migration, 'create_table :detalles_produccion_ingredientes'
    assert_includes migration, 'create_table :historico_produccion_ingredientes'
    assert_includes migration, 't.references :articulo, null: false, foreign_key: true'
    assert_includes migration, 't.decimal :cantidad_en_unidades, precision: 20, scale: 6, null: false'
    assert_includes schema, 'create_table "detalles_produccion_ingredientes"'
    assert_includes schema, 'create_table "historico_produccion_ingredientes"'
  end
end
