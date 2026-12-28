class ScopeReconocimientoVentasContado < ActiveRecord::Migration[7.2]
  def change
    add_column :configuraciones_reconocimiento_electronico, :alcance, :string, null: false, default: 'credito'
    add_column :configuraciones_reconocimiento_electronico, :pago, :string
    remove_index :configuraciones_reconocimiento_electronico, name: 'idx_recon_electronico_vigencia', column: :vigente_desde, unique: true
    add_index :configuraciones_reconocimiento_electronico, [:alcance, :vigente_desde], unique: true, name: 'idx_recon_electronico_alcance_vigencia'
  end
end
