class CreateReservasConversionesInformativas < ActiveRecord::Migration[7.2]
  def change
    create_table :reservas_conversiones_informativas do |t|
      t.references :origen, null: false, foreign_key: { to_table: :cabecera_facturas }
      t.references :destino, null: false, foreign_key: { to_table: :cabecera_facturas }, index: { unique: true }
      t.references :configuracion_conversion_informativa, null: false, foreign_key: { to_table: :configuraciones_conversiones_informativas }, index: { name: 'idx_res_conversion_info_config' }
      t.references :reconocimiento_venta_electronica, null: false, foreign_key: { to_table: :reconocimientos_ventas_electronicas }, index: { name: 'idx_res_conversion_info_recon', unique: true }
      t.jsonb :snapshot, null: false
      t.string :huella, null: false
      t.string :estado, null: false, default: 'pendiente'
      t.datetime :resuelto_at
      t.timestamps
    end
    add_index :reservas_conversiones_informativas, :origen_id, unique: true,
      where: "estado = 'pendiente'", name: 'idx_res_conversion_info_origen_pendiente'
  end
end
