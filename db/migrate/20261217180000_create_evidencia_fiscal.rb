class CreateEvidenciaFiscal < ActiveRecord::Migration[7.2]
  def change
    add_column :transiciones_mensuales_periodos_fiscales, :mes, :integer
    add_check_constraint :transiciones_mensuales_periodos_fiscales, 'mes IS NULL OR mes BETWEEN 1 AND 12', name: 'transicion_fiscal_mes_valido'
    create_table :configuraciones_fiscales do |t|
      t.integer :version, null: false
      t.date :vigente_desde, null: false
      t.string :rnc, null: false
      t.string :regimen, null: false
      t.string :modo_emisor, null: false
      t.boolean :usa_itbis, null: false
      t.boolean :presenta_606, null: false
      t.boolean :presenta_607, null: false
      t.jsonb :cuentas, null: false, default: {}
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :configuraciones_fiscales, :version, unique: true
    add_index :configuraciones_fiscales, :vigente_desde, unique: true

    create_table :evidencias_fiscales do |t|
      t.string :documento_type, null: false
      t.bigint :documento_id, null: false
      t.integer :version, null: false
      t.string :formato, null: false
      t.jsonb :datos, null: false
      t.jsonb :detalle_itbis_ids, null: false, default: []
      t.string :motivo_exclusion
      t.jsonb :documento_snapshot, null: false
      t.string :huella_documento, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :evidencias_fiscales, [:documento_type, :documento_id, :version], unique: true, name: 'idx_evidencia_fiscal_documento_version'

    create_table :retenciones_fiscales do |t|
      t.references :evidencia_fiscal, null: false, foreign_key: { to_table: :evidencias_fiscales }
      t.references :detalle_asiento_contable, null: false, foreign_key: true, index: { unique: true }
      t.references :reversa_de, foreign_key: { to_table: :retenciones_fiscales }, index: { unique: true }
      t.string :tipo, null: false
      t.string :codigo_isr
      t.date :fecha, null: false
      t.decimal :monto, precision: 20, scale: 6, null: false
      t.jsonb :linea_snapshot, null: false
      t.text :motivo
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end

    create_table :declaraciones_fiscales do |t|
      t.references :periodo_fiscal, null: false, foreign_key: true
      t.references :configuracion_fiscal, null: false, foreign_key: { to_table: :configuraciones_fiscales }
      t.integer :mes, null: false
      t.integer :version, null: false
      t.jsonb :snapshot, null: false
      t.string :huella, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_index :declaraciones_fiscales, [:periodo_fiscal_id, :mes, :version], unique: true, name: 'idx_declaracion_fiscal_version'
    add_check_constraint :declaraciones_fiscales, 'mes BETWEEN 1 AND 12', name: 'declaracion_fiscal_mes_valido'
  end
end
