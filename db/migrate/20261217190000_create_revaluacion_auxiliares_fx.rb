class CreateRevaluacionAuxiliaresFx < ActiveRecord::Migration[7.2]
  def up
    create_table :configuraciones_revaluacion_auxiliares_fx do |t|
      t.integer :version, null: false, index: { unique: true }
      t.date :vigente_desde, null: false, index: { unique: true }
      t.string :fuente_tasa, :politica_reversa, null: false
      t.references :cuenta_ganancia, null: false, foreign_key: { to_table: :cuentas_contables }
      t.references :cuenta_perdida, null: false, foreign_key: { to_table: :cuentas_contables }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.timestamps
    end
    create_table :revaluaciones_auxiliares_fx do |t|
      t.references :configuracion_revaluacion_auxiliar_fx, null: false, foreign_key: { to_table: :configuraciones_revaluacion_auxiliares_fx }, index: { name: 'idx_reval_fx_config' }
      t.references :periodo_fiscal, null: false, foreign_key: true
      t.references :divisa_funcional, null: false, foreign_key: { to_table: :divisas }, index: { name: 'idx_reval_fx_funcional' }
      t.references :reversa_de, foreign_key: { to_table: :revaluaciones_auxiliares_fx }, index: { unique: true, name: 'idx_reval_fx_reversa_unica' }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.date :fecha, null: false
      t.string :request_key, :request_fingerprint, null: false
      t.text :motivo
      t.jsonb :snapshot, null: false
      t.timestamps
      t.index :request_key, unique: true, name: 'idx_reval_fx_request'
      t.index :fecha, name: 'idx_reval_fx_fecha'
    end
    create_table :lineas_revaluacion_auxiliares_fx do |t|
      t.references :revaluacion_auxiliar_fx, null: false, foreign_key: { to_table: :revaluaciones_auxiliares_fx }, index: { name: 'idx_reval_fx_linea_cab' }
      t.references :cabecera_factura, null: false, foreign_key: true, index: { name: 'idx_reval_fx_linea_doc' }
      t.references :divisa, null: false, foreign_key: true
      t.references :tasa_cambio, foreign_key: { to_table: :tasas_de_cambio }
      t.references :cuenta_contable, null: false, foreign_key: { to_table: :cuentas_contables }
      t.string :tipo, :entidad_type, null: false
      t.bigint :entidad_id, null: false
      t.decimal :saldo_divisa, :saldo_funcional_antes, :saldo_funcional_despues, :diferencia, precision: 20, scale: 6, null: false
      t.decimal :tasa, precision: 20, scale: 10, null: false
      t.date :fecha_tasa, null: false
      t.text :motivo_tasa
      t.timestamps
      t.index %i[revaluacion_auxiliar_fx_id tipo cabecera_factura_id], unique: true, name: 'idx_reval_fx_linea_doc_unica'
      t.check_constraint "tipo IN ('cxc','cxp') AND saldo_divisa > 0 AND tasa > 0 AND saldo_funcional_antes > 0 AND saldo_funcional_despues > 0 AND saldo_funcional_despues = saldo_funcional_antes + diferencia", name: 'reval_fx_linea_importes'
    end
    { partidas_cuentas_cobrar_divisas: 'partida_cxc_divisa_snapshot_valido',
      partidas_cuentas_pagar_divisas: 'partida_cxp_divisa_snapshot_valido' }.each do |tabla, nombre|
      add_reference tabla, :linea_revaluacion_auxiliar_fx, foreign_key: { to_table: :lineas_revaluacion_auxiliares_fx },
        index: { unique: true, name: tabla == :partidas_cuentas_cobrar_divisas ? 'idx_cxc_reval_fx_linea' : 'idx_cxp_reval_fx_linea' }
      anterior = connection.select_value("SELECT pg_get_expr(conbin, conrelid) FROM pg_constraint WHERE conname = #{connection.quote(nombre)} AND conrelid = #{connection.quote(tabla.to_s)}::regclass")
      raise "No existe #{nombre}" unless anterior
      remove_check_constraint tabla, name: nombre
      add_check_constraint tabla, "(#{anterior}) OR (evento IN ('revaluacion','reversa_revaluacion') AND fuente_tasa IN ('tasa_cambio_por_fecha','captura_manual','reversa') AND lado IN ('debito','credito') AND importe_divisa = 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0 AND linea_revaluacion_auxiliar_fx_id IS NOT NULL AND length(trim(divisa_codigo_snapshot)) > 0 AND length(trim(idempotency_key)) > 0)", name: nombre
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Las revaluaciones conservan evidencia histórica.'
  end
end
