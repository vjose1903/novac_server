require 'test_helper'

class AddSourcesToPhysicalInventoryMovementsTest < ActiveSupport::TestCase
  test 'legacy movements quedan identificados como legado sin inferir el documento desde motivo' do
    migration = File.read(Rails.root.join('db/migrate/20261127130000_add_sources_to_physical_inventory_movements.rb'))

    assert_includes migration, "origen_type = 'MovimientosInventario'"
    assert_includes migration, 'origen_id = id'
    assert_includes migration, "evento = 'legacy'"
    assert_includes migration, "request_key = 'legacy-movimiento-' || id::text"
    refute_includes migration, 'motivo'
  end

  test 'movimientos nuevos pueden conservar origen, snapshot, fecha y reverso con unicidad' do
    migration = File.read(Rails.root.join('db/migrate/20261127130000_add_sources_to_physical_inventory_movements.rb'))

    %w[origen_type origen_id origen_snapshot origen_detalle_type origen_detalle_id origen_detalle_snapshot fecha_efectiva evento request_key request_fingerprint].each do |column|
      assert_includes migration, ":#{column}"
    end
    assert_includes migration, 'add_foreign_key :movimientos_inventarios, :movimientos_inventarios'
    assert_includes migration, "where: 'reversa_de_id IS NOT NULL'"
    assert_includes migration, "where: 'request_key IS NOT NULL'"
  end
end
