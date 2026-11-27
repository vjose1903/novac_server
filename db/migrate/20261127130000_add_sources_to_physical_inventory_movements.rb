class AddSourcesToPhysicalInventoryMovements < ActiveRecord::Migration[7.2]
  def up
    add_column :movimientos_inventarios, :origen_type, :string
    add_column :movimientos_inventarios, :origen_id, :bigint
    add_column :movimientos_inventarios, :origen_snapshot, :jsonb
    add_column :movimientos_inventarios, :origen_detalle_type, :string
    add_column :movimientos_inventarios, :origen_detalle_id, :bigint
    add_column :movimientos_inventarios, :origen_detalle_snapshot, :jsonb
    add_column :movimientos_inventarios, :reversa_de_id, :bigint
    add_column :movimientos_inventarios, :fecha_efectiva, :datetime
    add_column :movimientos_inventarios, :evento, :string
    add_column :movimientos_inventarios, :request_key, :string
    add_column :movimientos_inventarios, :request_fingerprint, :string

    execute <<~SQL
      UPDATE movimientos_inventarios
      SET origen_type = 'MovimientosInventario',
          origen_id = id,
          origen_snapshot = jsonb_build_object('legacy', true, 'movimiento_inventario_id', id),
          fecha_efectiva = created_at,
          evento = 'legacy',
          request_key = 'legacy-movimiento-' || id::text,
          request_fingerprint = 'legacy:' || id::text
    SQL

    add_foreign_key :movimientos_inventarios, :movimientos_inventarios,
      column: :reversa_de_id,
      name: 'fk_movimientos_inventario_reversa'

    add_index :movimientos_inventarios, :request_key,
      unique: true,
      where: 'request_key IS NOT NULL',
      name: 'index_movimientos_inventarios_on_request_key'
    add_index :movimientos_inventarios, [:origen_type, :origen_id, :origen_detalle_type, :origen_detalle_id],
      name: 'index_movimientos_inventarios_on_origen_y_detalle'
    add_index :movimientos_inventarios, :reversa_de_id,
      unique: true,
      where: 'reversa_de_id IS NOT NULL',
      name: 'index_movimientos_inventarios_on_reversa_de_id'
    add_check_constraint :movimientos_inventarios,
      "origen_id IS NULL OR origen_type IS NOT NULL",
      name: 'movimientos_inventario_origen_identidad_consistente'
    add_check_constraint :movimientos_inventarios,
      "origen_detalle_id IS NULL OR origen_detalle_type IS NOT NULL",
      name: 'movimientos_inventario_detalle_identidad_consistente'
  end

  def down
    remove_check_constraint :movimientos_inventarios, name: 'movimientos_inventario_detalle_identidad_consistente'
    remove_check_constraint :movimientos_inventarios, name: 'movimientos_inventario_origen_identidad_consistente'
    remove_index :movimientos_inventarios, name: 'index_movimientos_inventarios_on_reversa_de_id'
    remove_index :movimientos_inventarios, name: 'index_movimientos_inventarios_on_origen_y_detalle'
    remove_index :movimientos_inventarios, name: 'index_movimientos_inventarios_on_request_key'
    remove_foreign_key :movimientos_inventarios, name: 'fk_movimientos_inventario_reversa'
    remove_columns :movimientos_inventarios, :origen_type, :origen_id, :origen_snapshot,
      :origen_detalle_type, :origen_detalle_id, :reversa_de_id,
      :origen_detalle_snapshot, :fecha_efectiva, :evento, :request_key, :request_fingerprint
  end
end
