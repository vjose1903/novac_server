require 'date'
require 'digest'
require 'json'
require 'bigdecimal'

class GeneralizeValuedInventoryMovements < ActiveRecord::Migration[7.2]
  def up
    add_column :movimientos_inventario_valorizados, :origen_type, :string
    add_column :movimientos_inventario_valorizados, :origen_id, :bigint
    add_column :movimientos_inventario_valorizados, :origen_detalle_type, :string
    add_column :movimientos_inventario_valorizados, :origen_detalle_id, :bigint
    add_column :movimientos_inventario_valorizados, :direccion, :string
    add_column :movimientos_inventario_valorizados, :request_fingerprint, :string
    add_reference :movimientos_inventario_valorizados, :reversa_de,
      index: false, foreign_key: { to_table: :movimientos_inventario_valorizados }

    movimientos_legacy.each do |row|
      payload = {
        source_type: 'AperturaInventario',
        source_id: row.fetch('origen_id').to_i,
        source_detail_type: 'AperturaInventarioDetalle',
        source_detail_id: row.fetch('origen_detalle_id').to_i,
        articulo_id: row.fetch('articulo_id').to_i,
        fecha_efectiva: Date.iso8601(row.fetch('fecha_efectiva').to_s),
        tipo: row.fetch('tipo'),
        direccion: 'entrada',
        cantidad_base: BigDecimal(row.fetch('cantidad_base').to_s),
        costo_unitario_funcional: BigDecimal(row.fetch('costo_unitario_funcional').to_s),
        valor_funcional: BigDecimal(row.fetch('valor_funcional').to_s)
      }
      fingerprint = fingerprint_v1(payload)

      execute <<~SQL
        UPDATE movimientos_inventario_valorizados
        SET origen_type = 'AperturaInventario',
            origen_id = #{quote(payload[:source_id])},
            origen_detalle_type = 'AperturaInventarioDetalle',
            origen_detalle_id = #{quote(payload[:source_detail_id])},
            direccion = 'entrada',
            request_fingerprint = #{quote(fingerprint)}
        WHERE id = #{quote(row.fetch('id').to_i)}
      SQL
    end

    change_column_null :movimientos_inventario_valorizados, :apertura_inventario_detalle_id, true
    change_column_null :movimientos_inventario_valorizados, :origen_type, false
    change_column_null :movimientos_inventario_valorizados, :origen_id, false
    change_column_null :movimientos_inventario_valorizados, :origen_detalle_type, false
    change_column_null :movimientos_inventario_valorizados, :origen_detalle_id, false
    change_column_null :movimientos_inventario_valorizados, :direccion, false
    change_column_null :movimientos_inventario_valorizados, :request_fingerprint, false

    remove_index :movimientos_inventario_valorizados,
      name: 'idx_movimientos_inventario_valorizados_detalle'
    add_index :movimientos_inventario_valorizados, :apertura_inventario_detalle_id,
      unique: true, where: 'apertura_inventario_detalle_id IS NOT NULL',
      name: 'idx_movimientos_inventario_valorizados_detalle'
    add_index :movimientos_inventario_valorizados, %i[origen_type origen_id],
      name: 'idx_mov_inv_valorizados_origen'
    add_index :movimientos_inventario_valorizados, %i[origen_detalle_type origen_detalle_id],
      name: 'idx_mov_inv_valorizados_origen_detalle'
    add_index :movimientos_inventario_valorizados, :reversa_de_id,
      unique: true, where: 'reversa_de_id IS NOT NULL',
      name: 'idx_mov_inv_valorizados_una_reversa'

    add_check_constraint :movimientos_inventario_valorizados,
      "direccion IN ('entrada', 'salida')",
      name: 'chk_mov_inv_valorizados_direccion'
  end

  def down
    remove_check_constraint :movimientos_inventario_valorizados,
      name: 'chk_mov_inv_valorizados_direccion'
    remove_index :movimientos_inventario_valorizados, name: 'idx_mov_inv_valorizados_una_reversa'
    remove_index :movimientos_inventario_valorizados, name: 'idx_mov_inv_valorizados_origen_detalle'
    remove_index :movimientos_inventario_valorizados, name: 'idx_mov_inv_valorizados_origen'
    remove_index :movimientos_inventario_valorizados,
      name: 'idx_movimientos_inventario_valorizados_detalle'
    add_index :movimientos_inventario_valorizados, :apertura_inventario_detalle_id,
      unique: true, name: 'idx_movimientos_inventario_valorizados_detalle'
    change_column_null :movimientos_inventario_valorizados, :apertura_inventario_detalle_id, false
    remove_reference :movimientos_inventario_valorizados, :reversa_de,
      index: false, foreign_key: { to_table: :movimientos_inventario_valorizados }
    remove_column :movimientos_inventario_valorizados, :request_fingerprint
    remove_column :movimientos_inventario_valorizados, :direccion
    remove_column :movimientos_inventario_valorizados, :origen_detalle_id
    remove_column :movimientos_inventario_valorizados, :origen_detalle_type
    remove_column :movimientos_inventario_valorizados, :origen_id
    remove_column :movimientos_inventario_valorizados, :origen_type
  end

  private

  def movimientos_legacy
    select_all(<<~SQL).to_a
      SELECT movimiento.id,
             movimiento.articulo_id,
             detalle.apertura_inventario_id AS origen_id,
             detalle.id AS origen_detalle_id,
             movimiento.fecha_efectiva,
             movimiento.tipo,
             movimiento.cantidad_base,
             movimiento.costo_unitario_funcional,
             movimiento.valor_funcional
      FROM movimientos_inventario_valorizados AS movimiento
      JOIN apertura_inventario_detalles AS detalle
        ON detalle.id = movimiento.apertura_inventario_detalle_id
    SQL
  end

  # Frozen v1 canonicalization; keep in sync with Inventario::Ledger#fingerprint.
  def fingerprint_v1(payload)
    Digest::SHA256.hexdigest(JSON.generate(canonicalizar_v1(payload)))
  end

  def canonicalizar_v1(value)
    case value
    when Hash
      value.keys.sort_by(&:to_s).to_h { |key| [key.to_s, canonicalizar_v1(value[key])] }
    when Array
      value.map { |item| canonicalizar_v1(item) }
    when BigDecimal
      value.to_s('F')
    when Date, Time, DateTime
      value.iso8601(6)
    else
      value
    end
  end
end
