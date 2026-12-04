class CreateEvidenciasMonedaDetallesAsientos < ActiveRecord::Migration[7.2]
  def change
    create_table :evidencias_moneda_detalles_asientos do |t|
      t.references :detalle_asiento_contable, null: false,
        foreign_key: { to_table: :detalles_asientos_contables, on_delete: :restrict }
      t.references :linea_plantilla_asiento_automatico, null: false,
        foreign_key: { to_table: :lineas_plantillas_asientos_automaticos, on_delete: :restrict }
      t.references :divisa, null: false, foreign_key: { on_delete: :restrict }
      t.references :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio, on_delete: :restrict }
      t.string :divisa_codigo_snapshot, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.date :fecha_tasa, null: false
      t.boolean :es_moneda_funcional_snapshot, null: false
      t.string :fuente_tasa, null: false
      t.timestamps
    end

    add_index :evidencias_moneda_detalles_asientos, :detalle_asiento_contable_id, unique: true,
      name: 'idx_evidencia_moneda_detalle_unica'
    add_check_constraint :evidencias_moneda_detalles_asientos,
      "importe_divisa > 0 AND tasa_aplicada > 0 AND length(trim(divisa_codigo_snapshot)) > 0 AND es_moneda_funcional_snapshot IN (TRUE, FALSE) AND fuente_tasa IN ('snapshot_operativo', 'tasa_documento', 'manual', 'reversa', 'apertura')",
      name: 'evidencia_moneda_snapshot_valida'
  end
end
