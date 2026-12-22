class AllowGroupedBankMatches < ActiveRecord::Migration[7.2]
  def up
    remove_index :conciliaciones_bancarias_matches, name: 'idx_conciliacion_match_partida_activa'
    add_index :conciliaciones_bancarias_matches, :partida_extracto_bancario_id,
      where: 'desvinculado_at IS NULL', name: 'idx_conciliacion_match_partida_activa'
  end

  def down
    remove_index :conciliaciones_bancarias_matches, name: 'idx_conciliacion_match_partida_activa'
    add_index :conciliaciones_bancarias_matches, :partida_extracto_bancario_id, unique: true,
      where: 'desvinculado_at IS NULL', name: 'idx_conciliacion_match_partida_activa'
  end
end
