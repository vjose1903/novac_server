require 'test_helper'
require_relative '../../db/migrate/20261126230000_generalize_valued_inventory_movements'

class GeneralizeValuedInventoryMovementsTest < ActiveSupport::TestCase
  test 'migration preserva aperturas, crea identidad canonica y limita reversos' do
    migration = File.read(Rails.root.join('db/migrate/20261126230000_generalize_valued_inventory_movements.rb'))

    assert_includes migration, "origen_type = 'AperturaInventario'"
    assert_includes migration, "origen_detalle_type = 'AperturaInventarioDetalle'"
    assert_includes migration, "direccion = 'entrada'"
    assert_includes migration, 'request_fingerprint = #{quote(fingerprint)}'
    assert_includes migration, "where: 'reversa_de_id IS NOT NULL'"
    assert_includes migration, "where: 'apertura_inventario_detalle_id IS NOT NULL'"
    assert_includes migration, "direccion IN ('entrada', 'salida')"
    refute_includes migration, 'empresa_id'
  end

  test 'fingerprint de backfill coincide con el contrato runtime v1' do
    payload = {
      source_type: 'AperturaInventario',
      source_id: 7,
      source_detail_type: 'AperturaInventarioDetalle',
      source_detail_id: 12,
      articulo_id: 4,
      fecha_efectiva: Date.new(2026, 11, 26),
      tipo: 'apertura',
      direccion: 'entrada',
      cantidad_base: BigDecimal('1.250000'),
      costo_unitario_funcional: BigDecimal('15.50'),
      valor_funcional: BigDecimal('19.37500000')
    }
    migration = GeneralizeValuedInventoryMovements.new

    assert_equal Inventario::Ledger.fingerprint(payload), migration.send(:fingerprint_v1, payload)
  end
end
