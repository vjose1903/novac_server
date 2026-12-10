class AddDisposicionToNotasCreditoCompras < ActiveRecord::Migration[7.2]
  def up
    duplicados_normalizados = select_value(<<~SQL).to_i
      SELECT COUNT(*) FROM (
        SELECT 1 FROM notas_credito_compras
        GROUP BY suplidor_id, UPPER(REGEXP_REPLACE(numero_documento, '[[:space:]]+', '', 'g'))
        HAVING COUNT(*) > 1
      ) duplicados
    SQL
    if duplicados_normalizados.positive?
      raise ActiveRecord::MigrationError, 'Hay números de documento duplicados tras normalizarlos por suplidor; deben revisarse antes de migrar las reservas.'
    end

    remove_index :notas_credito_compras, name: 'idx_notas_credito_compras_documento_suplidor'

    create_table :nota_credito_compra_reservas_documentos do |t|
      t.references :nota_credito_compra, null: false,
        foreign_key: { to_table: :notas_credito_compras, on_delete: :restrict }
      t.references :suplidor, null: false, foreign_key: { on_delete: :restrict }
      t.string :numero_documento, null: false, limit: 100
      t.string :numero_documento_normalizado, null: false, limit: 100
      t.timestamps
    end
    add_index :nota_credito_compra_reservas_documentos, :nota_credito_compra_id, unique: true,
      name: 'idx_ncc_reservas_nota_unica'
    add_index :nota_credito_compra_reservas_documentos, %i[suplidor_id numero_documento_normalizado], unique: true,
      name: 'idx_ncc_reservas_documento_activo'

    execute <<~SQL
      INSERT INTO nota_credito_compra_reservas_documentos
        (nota_credito_compra_id, suplidor_id, numero_documento, numero_documento_normalizado, created_at, updated_at)
      SELECT id, suplidor_id, numero_documento,
        UPPER(REGEXP_REPLACE(numero_documento, '[[:space:]]+', '', 'g')), CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM notas_credito_compras
    SQL

    create_table :disposiciones_notas_credito_compras do |t|
      t.references :nota_credito_compra, null: false,
        foreign_key: { to_table: :notas_credito_compras, on_delete: :restrict }
      t.references :user, null: false, foreign_key: { on_delete: :restrict }
      t.string :request_key, null: false, limit: 128
      t.string :request_fingerprint, null: false, limit: 64
      t.date :fecha_disposicion, null: false
      t.text :motivo, null: false
      t.timestamps
    end
    add_index :disposiciones_notas_credito_compras, :nota_credito_compra_id, unique: true,
      name: 'idx_disposiciones_ncc_nota_unica'
    add_index :disposiciones_notas_credito_compras, :request_key, unique: true,
      name: 'idx_disposiciones_ncc_request_key'
    add_check_constraint :disposiciones_notas_credito_compras,
      "length(trim(motivo)) > 0 AND length(trim(request_key)) > 0 AND length(trim(request_fingerprint)) = 64",
      name: 'disposicion_ncc_auditoria_valida'
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
      'Las notas capturadas pueden tener números reutilizados tras disposición; no se puede restaurar la unicidad histórica de forma segura.'
  end
end
