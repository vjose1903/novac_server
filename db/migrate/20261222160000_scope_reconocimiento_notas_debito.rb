class ScopeReconocimientoNotasDebito < ActiveRecord::Migration[7.2]
  def up
    add_column :configuraciones_reconocimiento_notas_credito, :alcance, :string, null: false, default: 'credito'
    remove_index :configuraciones_reconocimiento_notas_credito, name: 'idx_cfg_nota_elec_vigencia'
    add_index :configuraciones_reconocimiento_notas_credito, [:alcance, :vigente_desde], unique: true, name: 'idx_cfg_nota_elec_alcance_vigencia'
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Las políticas de débito conservan evidencia histórica.'
  end
end
