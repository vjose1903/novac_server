class CreateAperturaAuxiliarDocumentos < ActiveRecord::Migration[7.2]
  def change
    create_table :apertura_auxiliar_documentos do |t|
      t.references :apertura_contable_linea, null: false, foreign_key: true, index: { name: 'idx_ap_aux_linea' }
      t.references :cabecera_factura, foreign_key: true, index: { unique: true, name: 'idx_ap_aux_factura' }
      t.string :entidad_type, null: false
      t.bigint :entidad_id, null: false
      t.string :numero_documento, null: false
      t.date :fecha_documento, null: false
      t.date :fecha_vencimiento
      t.references :divisa, null: false, foreign_key: true
      t.references :divisa_funcional, null: false, foreign_key: { to_table: :divisas }, index: { name: 'idx_ap_aux_divisa_funcional' }
      t.string :divisa_codigo, null: false, limit: 30
      t.string :divisa_funcional_codigo, null: false, limit: 30
      t.string :tipo, null: false, limit: 10
      t.date :fecha_corte, null: false
      t.date :fecha_tasa, null: false
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :tasa_aplicada, precision: 20, scale: 10, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.jsonb :snapshot, null: false
      t.timestamps
      t.index %i[entidad_type entidad_id], name: 'idx_ap_aux_entidad'
      t.index %i[tipo entidad_type entidad_id numero_documento], name: 'idx_ap_aux_documento'
      t.check_constraint "tipo IN ('cxc', 'cxp') AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0", name: 'ap_aux_importes_validos'
    end

    create_table :apertura_auxiliar_aplicaciones do |t|
      t.references :apertura_auxiliar_documento, null: false, foreign_key: true, index: { name: 'idx_ap_aux_ap_doc' }
      t.string :origen_type, null: false
      t.bigint :origen_id, null: false
      t.string :evento, null: false
      t.bigint :aplicacion_origen_id
      t.references :detalle_asiento_contable, null: false, foreign_key: { to_table: :detalles_asientos_contables }, index: { unique: true, name: 'idx_ap_aux_ap_gl' }
      t.decimal :importe_divisa, precision: 20, scale: 6, null: false
      t.decimal :importe_funcional, precision: 20, scale: 6, null: false
      t.date :fecha_operacion, null: false
      t.timestamps
      t.index %i[apertura_auxiliar_documento_id origen_type origen_id evento], unique: true, name: 'idx_ap_aux_ap_origen'
      t.index :aplicacion_origen_id, unique: true, name: 'idx_ap_aux_ap_reversa'
      t.check_constraint "evento IN ('liquidacion', 'reversa') AND importe_divisa > 0 AND importe_funcional > 0", name: 'ap_aux_ap_validos'
    end
    add_foreign_key :apertura_auxiliar_aplicaciones, :apertura_auxiliar_aplicaciones, column: :aplicacion_origen_id
    create_table :reversiones_pago_aperturas do |t|
      t.references :pago_factura, null: false, foreign_key: true, index: { unique: true, name: 'idx_rev_ap_pago' }
      t.references :contabilizacion_automatica_original, null: false, foreign_key: { to_table: :contabilizaciones_automaticas }, index: { name: 'idx_rev_ap_evento' }
      t.references :cabeza_asiento_reverso, null: false, foreign_key: { to_table: :cabezas_asientos_contables }, index: { unique: true, name: 'idx_rev_ap_asiento' }
      t.references :user, null: false, foreign_key: true
      t.date :fecha_efectiva, null: false
      t.text :motivo, null: false
      t.string :request_key, null: false, index: { unique: true }
      t.string :request_fingerprint, null: false
      t.timestamps
    end
    add_reference :detalle_recibos, :apertura_auxiliar_documento, foreign_key: true, index: { name: 'idx_recibo_ap_aux' }
    add_reference :pago_factura_detalles, :apertura_auxiliar_documento, foreign_key: true, index: { name: 'idx_pago_ap_aux' }
    add_column :cabecera_facturas, :es_apertura_auxiliar, :boolean, null: false, default: false
    add_reference :partidas_cuentas_cobrar_divisas, :apertura_auxiliar_documento, foreign_key: true, index: { unique: true, name: 'idx_cxc_ap_aux' }
    add_reference :partidas_cuentas_pagar_divisas, :apertura_auxiliar_documento, foreign_key: true, index: { unique: true, name: 'idx_cxp_ap_aux' }
    change_column_null :partidas_cuentas_pagar_divisas, :tasa_cambio_id, true
    change_column_null :partidas_cuentas_pagar_divisas, :detalle_asiento_contable_id, true
    reversible do |dir|
      dir.up do
        agregar_apertura_a_constraint(:partidas_cuentas_cobrar_divisas, 'partida_cxc_divisa_snapshot_valido', <<~SQL.squish)
          evento = 'apertura' AND lado = 'debito' AND fuente_tasa = 'apertura' AND apertura_auxiliar_documento_id IS NOT NULL
          AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0
        SQL
        agregar_apertura_a_constraint(:partidas_cuentas_pagar_divisas, 'partida_cxp_divisa_snapshot_valido', <<~SQL.squish)
          evento = 'apertura' AND lado = 'credito' AND fuente_tasa = 'apertura' AND apertura_auxiliar_documento_id IS NOT NULL
          AND importe_divisa > 0 AND tasa_aplicada > 0 AND importe_funcional > 0 AND revision > 0
          AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL
          AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL
          AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL
        SQL
      end
      dir.down { raise ActiveRecord::IrreversibleMigration, 'Las aperturas conservan evidencia histórica.' }
    end
  end

  private

  def agregar_apertura_a_constraint(tabla, nombre, nueva)
    anterior = connection.select_value("SELECT pg_get_expr(conbin, conrelid) FROM pg_constraint WHERE conname = #{connection.quote(nombre)} AND conrelid = #{connection.quote(tabla.to_s)}::regclass")
    raise "No existe la restricción #{nombre}" unless anterior
    remove_check_constraint tabla, name: nombre
    add_check_constraint tabla, "(#{anterior}) OR (#{nueva})", name: nombre
  end
end
