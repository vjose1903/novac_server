class CreateAdopcionesMigracionesContables < ActiveRecord::Migration[7.2]
  def up
    unless table_exists?(:adopciones_migraciones_contables)
      execute <<~SQL
        CREATE TABLE adopciones_migraciones_contables (
          id varchar PRIMARY KEY, adopted_versions jsonb NOT NULL, previous_versions jsonb NOT NULL,
          manifest_digest varchar NOT NULL, evidence_digest varchar NOT NULL, evidence jsonb NOT NULL,
          reviewer varchar NOT NULL, adopted_at timestamptz NOT NULL, rolled_back_at timestamptz
        )
      SQL
    end

    expected = {
      'id' => ['character varying', 'NO'], 'adopted_versions' => ['jsonb', 'NO'],
      'previous_versions' => ['jsonb', 'NO'], 'manifest_digest' => ['character varying', 'NO'],
      'evidence_digest' => ['character varying', 'NO'], 'evidence' => ['jsonb', 'NO'],
      'reviewer' => ['character varying', 'NO'], 'adopted_at' => ['timestamp with time zone', 'NO'],
      'rolled_back_at' => ['timestamp with time zone', 'YES']
    }
    actual = connection.select_rows(<<~SQL).to_h { |name, type, nullable| [name, [type, nullable]] }
      SELECT column_name, data_type, is_nullable FROM information_schema.columns
      WHERE table_schema = current_schema() AND table_name = 'adopciones_migraciones_contables'
    SQL
    raise 'La tabla de auditoría de adopción no coincide con el contrato.' unless
      actual == expected && connection.primary_key(:adopciones_migraciones_contables) == 'id'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'La evidencia de adopción se conserva para auditoría.'
  end
end
