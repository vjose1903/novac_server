# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.2].define(version: 2026_12_22_320000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_trgm"
  enable_extension "pgcrypto"
  enable_extension "plpgsql"
  enable_extension "unaccent"

  # schema.rb cannot dump SQL functions, but these are required before loading
  # the expression indexes below that call immutable_unaccent.
  execute <<~SQL
    CREATE OR REPLACE FUNCTION immutable_unaccent(text)
    RETURNS text
    LANGUAGE sql
    IMMUTABLE
    PARALLEL SAFE
    AS $$
      SELECT public.unaccent('public.unaccent', $1)
    $$
  SQL

  create_table "transitos_bancarios", force: :cascade do |t|
    t.bigint "conciliacion_bancaria_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "usuario_id", null: false
    t.string "tipo", null: false
    t.string "motivo", null: false
    t.string "request_key", null: false
    t.decimal "monto_snapshot", precision: 20, scale: 6, null: false
    t.date "fecha_snapshot", null: false
    t.string "codigo_snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "divisa_id_snapshot"
    t.string "divisa_codigo_snapshot"
    t.decimal "monto_divisa_snapshot", precision: 20, scale: 6
    t.decimal "tasa_snapshot", precision: 20, scale: 10
    t.date "fecha_tasa_snapshot"
    t.index ["conciliacion_bancaria_id", "detalle_asiento_contable_id"], name: "idx_transito_con_detalle", unique: true
    t.index ["conciliacion_bancaria_id", "request_key"], name: "idx_transito_con_clave", unique: true
    t.index ["usuario_id"], name: "index_transitos_bancarios_on_usuario_id"
    t.check_constraint "divisa_id_snapshot IS NULL AND divisa_codigo_snapshot IS NULL AND monto_divisa_snapshot IS NULL AND tasa_snapshot IS NULL AND fecha_tasa_snapshot IS NULL OR divisa_id_snapshot IS NOT NULL AND divisa_codigo_snapshot IS NOT NULL AND monto_divisa_snapshot IS NOT NULL AND monto_divisa_snapshot <> 0::numeric AND tasa_snapshot > 0::numeric AND fecha_tasa_snapshot IS NOT NULL", name: "chk_transito_fx_completo"
  end

  create_table "importaciones_extractos_bancarios", force: :cascade do |t|
    t.bigint "conciliacion_bancaria_id", null: false
    t.bigint "usuario_id", null: false
    t.string "request_key", null: false
    t.string "huella", null: false
    t.text "archivo_csv", null: false
    t.jsonb "partida_ids", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conciliacion_bancaria_id", "request_key"], name: "idx_import_extracto_clave", unique: true
    t.index ["usuario_id"], name: "index_importaciones_extractos_bancarios_on_usuario_id"
  end

  create_table "adopciones_migraciones_contables", id: :string, limit: nil, force: :cascade do |t|
    t.jsonb "adopted_versions", null: false
    t.jsonb "previous_versions", null: false
    t.string "manifest_digest", null: false
    t.string "evidence_digest", null: false
    t.jsonb "evidence", null: false
    t.string "reviewer", null: false
    t.timestamptz "adopted_at", null: false
    t.timestamptz "rolled_back_at"
  end

  create_table "identificaciones_cargos_bancarios", force: :cascade do |t|
    t.bigint "partida_extracto_bancario_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "cuenta_contrapartida_id", null: false
    t.bigint "usuario_id", null: false
    t.string "tipo", null: false
    t.string "motivo", limit: 500, null: false
    t.string "request_key", null: false
    t.decimal "monto_snapshot", precision: 20, scale: 6, null: false
    t.date "fecha_libro", null: false
    t.string "codigo_asiento", null: false
    t.jsonb "clasificacion_snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contrapartida_id"], name: "idx_cargo_banco_contrapartida"
    t.index ["detalle_asiento_contable_id"], name: "idx_cargo_banco_detalle"
    t.index ["partida_extracto_bancario_id"], name: "idx_cargo_banco_partida", unique: true
    t.index ["request_key"], name: "idx_cargo_banco_clave", unique: true
    t.index ["usuario_id"], name: "index_identificaciones_cargos_bancarios_on_usuario_id"
    t.check_constraint "tipo::text = ANY (ARRAY['comision'::character varying, 'interes'::character varying]::text[])", name: "chk_cargo_banco_tipo"
  end

  create_table "acciones", force: :cascade do |t|
    t.string "nombre"
    t.string "descripcion"
    t.string "metodo"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "mostrar_front"
  end

  create_table "ajustes_cobros_contables", force: :cascade do |t|
    t.bigint "cabecera_factura_id", null: false
    t.bigint "cliente_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "detalle_asiento_factura_id", null: false
    t.bigint "cuenta_contable_documento_id", null: false
    t.bigint "cuenta_contable_descuento_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "monto", precision: 18, scale: 2, null: false
    t.decimal "saldo_documento_anterior", precision: 18, scale: 2, null: false
    t.decimal "saldo_documento_posterior", precision: 18, scale: 2, null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "evidencia", null: false
    t.text "motivo", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "index_ajustes_cobros_contables_on_cabecera_factura_id"
    t.index ["cliente_id"], name: "index_ajustes_cobros_contables_on_cliente_id"
    t.index ["cuenta_contable_descuento_id"], name: "idx_ajuste_cobro_cuenta_descuento"
    t.index ["cuenta_contable_documento_id"], name: "idx_ajuste_cobro_cuenta_documento"
    t.index ["detalle_asiento_factura_id"], name: "idx_ajuste_cobro_detalle_factura"
    t.index ["divisa_id"], name: "index_ajustes_cobros_contables_on_divisa_id"
    t.index ["request_key"], name: "idx_ajuste_cobro_request", unique: true
    t.index ["usuario_id"], name: "index_ajustes_cobros_contables_on_usuario_id"
    t.check_constraint "monto > 0::numeric AND (saldo_documento_anterior - monto) = saldo_documento_posterior AND saldo_documento_posterior >= 0::numeric", name: "chk_ajuste_cobro_importes"
  end

  create_table "ajustes_existencia_iniciales", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional", precision: 24, scale: 10, null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, null: false
    t.decimal "existencia_snapshot", precision: 30, scale: 12, null: false
    t.datetime "articulo_updated_at_snapshot", null: false
    t.text "motivo", null: false
    t.string "estado", default: "borrador", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.string "approval_request_key"
    t.datetime "aprobada_at"
    t.bigint "user_creador_id", null: false
    t.bigint "user_actualizador_id"
    t.bigint "user_aprobador_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approval_request_key"], name: "idx_ajustes_existencia_iniciales_approval_key", unique: true
    t.index ["articulo_id"], name: "index_ajustes_existencia_iniciales_on_articulo_id"
    t.index ["estado", "fecha_efectiva"], name: "idx_ajustes_existencia_iniciales_estado_fecha"
    t.index ["request_fingerprint"], name: "idx_ajustes_existencia_iniciales_fingerprint"
    t.index ["request_key"], name: "idx_ajustes_existencia_iniciales_request_key", unique: true
    t.index ["user_actualizador_id"], name: "index_ajustes_existencia_iniciales_on_user_actualizador_id"
    t.index ["user_aprobador_id"], name: "index_ajustes_existencia_iniciales_on_user_aprobador_id"
    t.index ["user_creador_id"], name: "index_ajustes_existencia_iniciales_on_user_creador_id"
  end

  create_table "ajustes_inventario", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.string "clase_ajuste", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "cantidad_indicada", precision: 30, scale: 12, null: false
    t.decimal "cantidad_snapshot", precision: 30, scale: 12, null: false
    t.decimal "valor_snapshot", precision: 24, scale: 8, null: false
    t.bigint "ultimo_movimiento_wac_id"
    t.decimal "costo_entrada", precision: 24, scale: 10
    t.string "estado", default: "borrador", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.string "approval_request_key"
    t.datetime "aprobada_at"
    t.bigint "user_creador_id", null: false
    t.bigint "user_aprobador_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approval_request_key"], name: "index_ajustes_inventario_on_approval_request_key", unique: true
    t.index ["articulo_id"], name: "index_ajustes_inventario_on_articulo_id"
    t.index ["request_key"], name: "index_ajustes_inventario_on_request_key", unique: true
    t.index ["ultimo_movimiento_wac_id"], name: "index_ajustes_inventario_on_ultimo_movimiento_wac_id"
    t.index ["user_aprobador_id"], name: "index_ajustes_inventario_on_user_aprobador_id"
    t.index ["user_creador_id"], name: "index_ajustes_inventario_on_user_creador_id"
    t.check_constraint "cantidad_indicada >= 0::numeric AND cantidad_snapshot >= 0::numeric AND valor_snapshot >= 0::numeric", name: "chk_ajustes_inventario_saldos"
    t.check_constraint "clase_ajuste::text = ANY (ARRAY['conteo'::character varying, 'merma'::character varying]::text[])", name: "chk_ajustes_inventario_clase"
    t.check_constraint "estado::text = ANY (ARRAY['borrador'::character varying, 'aprobada'::character varying]::text[])", name: "chk_ajustes_inventario_estado"
  end

  create_table "anticipos_contables", force: :cascade do |t|
    t.string "tipo", null: false
    t.string "tercero_type", null: false
    t.string "codigo_divisa", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "tercero_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "usuario_id", null: false
    t.bigint "cuenta_contable_anticipo_id", null: false
    t.bigint "cuenta_contable_efectivo_id"
    t.bigint "nota_credito_id"
    t.date "fecha_efectiva", null: false
    t.decimal "monto", precision: 18, scale: 2, null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contable_anticipo_id"], name: "idx_anticipo_cuenta_anticipo"
    t.index ["cuenta_contable_efectivo_id"], name: "idx_anticipo_cuenta_efectivo"
    t.index ["divisa_id"], name: "index_anticipos_contables_on_divisa_id"
    t.index ["nota_credito_id"], name: "idx_anticipo_nota_credito", unique: true
    t.index ["request_key"], name: "idx_anticipo_request", unique: true
    t.index ["usuario_id"], name: "index_anticipos_contables_on_usuario_id"
    t.check_constraint "monto > 0::numeric AND (tipo::text = 'cliente'::text AND tercero_type::text = 'Cliente'::text OR tipo::text = 'suplidor'::text AND tercero_type::text = 'Suplidor'::text)", name: "chk_anticipo_tipo_monto"
    t.check_constraint "nota_credito_id IS NULL AND cuenta_contable_efectivo_id IS NOT NULL OR nota_credito_id IS NOT NULL AND cuenta_contable_efectivo_id IS NULL AND tipo::text = 'cliente'::text", name: "chk_anticipo_origen_nota"
  end

  create_table "apertura_auxiliar_aplicaciones", force: :cascade do |t|
    t.bigint "apertura_auxiliar_documento_id", null: false
    t.string "origen_type", null: false
    t.bigint "origen_id", null: false
    t.string "evento", null: false
    t.bigint "aplicacion_origen_id"
    t.bigint "detalle_asiento_contable_id", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.date "fecha_operacion", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["apertura_auxiliar_documento_id", "origen_type", "origen_id", "evento"], name: "idx_ap_aux_ap_origen", unique: true
    t.index ["apertura_auxiliar_documento_id"], name: "idx_ap_aux_ap_doc"
    t.index ["aplicacion_origen_id"], name: "idx_ap_aux_ap_reversa", unique: true
    t.index ["detalle_asiento_contable_id"], name: "idx_ap_aux_ap_gl", unique: true
    t.check_constraint "(evento::text = ANY (ARRAY['liquidacion'::character varying, 'reversa'::character varying]::text[])) AND importe_divisa > 0::numeric AND importe_funcional > 0::numeric", name: "ap_aux_ap_validos"
  end

  create_table "apertura_auxiliar_documentos", force: :cascade do |t|
    t.bigint "apertura_contable_linea_id", null: false
    t.bigint "cabecera_factura_id"
    t.string "entidad_type", null: false
    t.bigint "entidad_id", null: false
    t.string "numero_documento", null: false
    t.date "fecha_documento", null: false
    t.date "fecha_vencimiento"
    t.bigint "divisa_id", null: false
    t.bigint "divisa_funcional_id", null: false
    t.string "divisa_codigo", limit: 30, null: false
    t.string "divisa_funcional_codigo", limit: 30, null: false
    t.string "tipo", limit: 10, null: false
    t.date "fecha_corte", null: false
    t.date "fecha_tasa", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.jsonb "snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["apertura_contable_linea_id"], name: "idx_ap_aux_linea"
    t.index ["cabecera_factura_id"], name: "idx_ap_aux_factura", unique: true
    t.index ["divisa_funcional_id"], name: "idx_ap_aux_divisa_funcional"
    t.index ["divisa_id"], name: "index_apertura_auxiliar_documentos_on_divisa_id"
    t.index ["entidad_type", "entidad_id"], name: "idx_ap_aux_entidad"
    t.index ["tipo", "entidad_type", "entidad_id", "numero_documento"], name: "idx_ap_aux_documento"
    t.check_constraint "(tipo::text = ANY (ARRAY['cxc'::character varying, 'cxp'::character varying]::text[])) AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric", name: "ap_aux_importes_validos"
  end

  create_table "apertura_contable_lineas", force: :cascade do |t|
    t.bigint "apertura_contable_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.jsonb "snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["apertura_contable_id", "detalle_asiento_contable_id"], name: "idx_apertura_contable_linea_unica", unique: true
    t.index ["detalle_asiento_contable_id"], name: "idx_apertura_contable_gl"
  end

  create_table "apertura_efectivo_divisa_detalles", force: :cascade do |t|
    t.bigint "apertura_efectivo_divisa_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.string "cuenta_codigo_snapshot", null: false
    t.string "cuenta_descripcion_snapshot", null: false
    t.date "fecha_gl_snapshot", null: false
    t.bigint "divisa_id", null: false
    t.string "divisa_codigo_snapshot", null: false
    t.decimal "unidades", precision: 30, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.date "fecha_tasa", null: false
    t.string "fuente_tasa", null: false
    t.decimal "importe_funcional", precision: 24, scale: 6, null: false
    t.datetime "liberada_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["apertura_efectivo_divisa_id", "cuenta_contable_id", "divisa_id"], name: "idx_apertura_efectivo_cuenta_divisa_unica", unique: true
    t.index ["apertura_efectivo_divisa_id"], name: "idx_on_apertura_efectivo_divisa_id_cdf9023da0"
    t.index ["cuenta_contable_id"], name: "index_apertura_efectivo_divisa_detalles_on_cuenta_contable_id"
    t.index ["detalle_asiento_contable_id"], name: "idx_apertura_efectivo_detalle_gl_unico", unique: true, where: "(liberada_at IS NULL)"
    t.index ["detalle_asiento_contable_id"], name: "idx_on_detalle_asiento_contable_id_9a2f71322f"
    t.index ["divisa_id"], name: "index_apertura_efectivo_divisa_detalles_on_divisa_id"
    t.check_constraint "length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND unidades > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND fuente_tasa::text = 'manual'::text", name: "apertura_efectivo_divisa_detalle_valido"
  end

  create_table "apertura_inventario_detalles", force: :cascade do |t|
    t.bigint "apertura_inventario_id", null: false
    t.bigint "articulo_id", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional", precision: 41, scale: 27, null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, null: false
    t.decimal "existencia_snapshot", precision: 30, scale: 12, null: false
    t.datetime "articulo_updated_at_snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["apertura_inventario_id", "articulo_id"], name: "idx_apertura_inventario_detalles_unique", unique: true
    t.index ["apertura_inventario_id"], name: "index_apertura_inventario_detalles_on_apertura_inventario_id"
    t.index ["articulo_id"], name: "index_apertura_inventario_detalles_on_articulo_id"
  end

  create_table "apertura_inventarios", force: :cascade do |t|
    t.string "estado", default: "borrador", null: false
    t.date "fecha_corte", null: false
    t.string "request_key", null: false
    t.string "approval_request_key"
    t.bigint "user_creador_id", null: false
    t.bigint "user_actualizador_id"
    t.bigint "user_aprobador_id"
    t.datetime "aprobada_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approval_request_key"], name: "idx_aperturas_inventario_approval_key", unique: true
    t.index ["estado"], name: "idx_aperturas_inventario_una_aprobada", unique: true, where: "((estado)::text = 'aprobada'::text)"
    t.index ["request_key"], name: "idx_aperturas_inventario_request_key", unique: true
    t.index ["user_actualizador_id"], name: "index_apertura_inventarios_on_user_actualizador_id"
    t.index ["user_aprobador_id"], name: "index_apertura_inventarios_on_user_aprobador_id"
    t.index ["user_creador_id"], name: "index_apertura_inventarios_on_user_creador_id"
  end

  create_table "aperturas_importaciones_contables", force: :cascade do |t|
    t.bigint "apertura_contable_id", null: false
    t.bigint "actor_id", null: false
    t.string "lote", null: false
    t.string "huella", null: false
    t.date "fecha_asiento", null: false
    t.binary "archivo", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_aperturas_importaciones_contables_on_actor_id"
    t.index ["apertura_contable_id"], name: "idx_on_apertura_contable_id_9862f5a738", unique: true
    t.index ["lote"], name: "index_aperturas_importaciones_contables_on_lote", unique: true
  end

  create_table "aperturas_contables", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "user_creador_id", null: false
    t.bigint "user_aprobador_id"
    t.bigint "user_descartador_id"
    t.string "estado", default: "borrador", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.string "snapshot_fingerprint", null: false
    t.string "approval_request_key"
    t.string "discard_request_key"
    t.string "motivo_descarte"
    t.datetime "aprobada_at"
    t.datetime "descartada_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approval_request_key"], name: "idx_apertura_contable_approval", unique: true
    t.index ["discard_request_key"], name: "idx_apertura_contable_discard", unique: true
    t.index ["periodo_fiscal_id"], name: "idx_apertura_contable_activa", unique: true, where: "((estado)::text = ANY ((ARRAY['borrador'::character varying, 'aprobada'::character varying])::text[]))"
    t.index ["request_key"], name: "idx_apertura_contable_request", unique: true
    t.check_constraint "estado::text = ANY (ARRAY['borrador'::character varying, 'aprobada'::character varying, 'descartada'::character varying]::text[])", name: "apertura_contable_estado"
  end

  create_table "aperturas_efectivo_divisas", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "configuracion_flujo_efectivo_id", null: false
    t.string "estado", default: "borrador", null: false
    t.string "request_key", null: false
    t.string "approval_request_key"
    t.bigint "user_creador_id", null: false
    t.bigint "user_actualizador_id"
    t.bigint "user_aprobador_id"
    t.datetime "aprobada_at"
    t.bigint "user_descartador_id"
    t.datetime "descartada_at"
    t.string "discard_request_key"
    t.string "motivo_descarte"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["approval_request_key"], name: "idx_apertura_efectivo_divisa_approval_request", unique: true
    t.index ["configuracion_flujo_efectivo_id"], name: "idx_on_configuracion_flujo_efectivo_id_9163433c55"
    t.index ["discard_request_key"], name: "idx_apertura_efectivo_divisa_discard_request", unique: true
    t.index ["estado"], name: "idx_apertura_efectivo_divisa_un_borrador", unique: true, where: "((estado)::text = 'borrador'::text)"
    t.index ["estado"], name: "idx_apertura_efectivo_divisa_una_aprobada", unique: true, where: "((estado)::text = 'aprobada'::text)"
    t.index ["periodo_fiscal_id"], name: "index_aperturas_efectivo_divisas_on_periodo_fiscal_id"
    t.index ["request_key"], name: "idx_apertura_efectivo_divisa_request", unique: true
    t.index ["user_actualizador_id"], name: "index_aperturas_efectivo_divisas_on_user_actualizador_id"
    t.index ["user_aprobador_id"], name: "index_aperturas_efectivo_divisas_on_user_aprobador_id"
    t.index ["user_creador_id"], name: "index_aperturas_efectivo_divisas_on_user_creador_id"
    t.index ["user_descartador_id"], name: "index_aperturas_efectivo_divisas_on_user_descartador_id"
    t.check_constraint "estado::text = 'borrador'::text AND user_aprobador_id IS NULL AND aprobada_at IS NULL AND approval_request_key IS NULL AND user_descartador_id IS NULL AND descartada_at IS NULL AND discard_request_key IS NULL AND motivo_descarte IS NULL OR estado::text = 'aprobada'::text AND user_aprobador_id IS NOT NULL AND aprobada_at IS NOT NULL AND approval_request_key IS NOT NULL AND user_descartador_id IS NULL AND descartada_at IS NULL AND discard_request_key IS NULL AND motivo_descarte IS NULL OR estado::text = 'descartada'::text AND user_aprobador_id IS NULL AND aprobada_at IS NULL AND approval_request_key IS NULL AND user_descartador_id IS NOT NULL AND descartada_at IS NOT NULL AND discard_request_key IS NOT NULL AND length(TRIM(BOTH FROM motivo_descarte)) > 0", name: "apertura_efectivo_divisa_estado_valido"
  end

  create_table "aplicaciones_anticipos_contables", force: :cascade do |t|
    t.bigint "anticipo_contable_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "detalle_asiento_factura_id", null: false
    t.bigint "cuenta_contable_documento_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "monto", precision: 18, scale: 2, null: false
    t.decimal "saldo_documento_anterior", precision: 18, scale: 2, null: false
    t.decimal "saldo_documento_posterior", precision: 18, scale: 2, null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["anticipo_contable_id"], name: "index_aplicaciones_anticipos_contables_on_anticipo_contable_id"
    t.index ["cabecera_factura_id"], name: "index_aplicaciones_anticipos_contables_on_cabecera_factura_id"
    t.index ["cuenta_contable_documento_id"], name: "idx_aplicacion_anticipo_cuenta"
    t.index ["detalle_asiento_factura_id"], name: "idx_aplicacion_anticipo_gl"
    t.index ["request_key"], name: "idx_aplicacion_anticipo_request", unique: true
    t.index ["usuario_id"], name: "index_aplicaciones_anticipos_contables_on_usuario_id"
    t.check_constraint "monto > 0::numeric", name: "chk_aplicacion_anticipo_monto"
  end

  create_table "aplicaciones_notas_credito_compra_locales", force: :cascade do |t|
    t.bigint "nota_credito_compra_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "detalle_asiento_cxp_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "monto", precision: 20, scale: 6, null: false
    t.decimal "saldo_anterior", precision: 20, scale: 6, null: false
    t.decimal "saldo_posterior", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "idx_on_cabecera_factura_id_c74b333f5d"
    t.index ["contabilizacion_automatica_id"], name: "idx_aplicacion_nc_compra_posting"
    t.index ["detalle_asiento_cxp_id"], name: "idx_aplicacion_nc_compra_cxp"
    t.index ["nota_credito_compra_id"], name: "idx_aplicacion_nc_compra_local_nota", unique: true
    t.index ["usuario_id"], name: "index_aplicaciones_notas_credito_compra_locales_on_usuario_id"
    t.check_constraint "monto > 0::numeric AND (saldo_anterior - monto) = saldo_posterior AND saldo_posterior >= 0::numeric", name: "chk_aplicacion_nc_compra_local"
  end

  create_table "aplicaciones_pago_factura_divisas", force: :cascade do |t|
    t.bigint "pago_factura_detalle_id", null: false
    t.bigint "pago_factura_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "suplidor_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "partida_cuenta_pagar_divisa_id", null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.date "fecha_operacion", null: false
    t.decimal "importe_aplicado_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_carrying_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional_liberado", precision: 20, scale: 6, null: false
    t.boolean "liquida_saldo_restante", default: false, null: false
    t.string "idempotency_key", limit: 180, null: false
    t.string "request_key", limit: 180, null: false
    t.string "request_fingerprint", limit: 128, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "index_aplicaciones_pago_factura_divisas_on_cabecera_factura_id"
    t.index ["divisa_id"], name: "index_aplicaciones_pago_factura_divisas_on_divisa_id"
    t.index ["pago_factura_detalle_id"], name: "idx_app_cxp_fx_detalle_unico", unique: true
    t.index ["pago_factura_id", "cabecera_factura_id"], name: "idx_app_cxp_fx_pago_factura"
    t.index ["pago_factura_id", "pago_factura_detalle_id", "idempotency_key"], name: "idx_app_cxp_fx_idempotencia_pago_detalle", unique: true
    t.index ["pago_factura_id", "request_key", "pago_factura_detalle_id"], name: "idx_app_cxp_fx_request_detalle", unique: true
    t.index ["pago_factura_id"], name: "idx_app_cxp_fx_pago"
    t.index ["partida_cuenta_pagar_divisa_id"], name: "idx_app_cxp_fx_partida_factura"
    t.index ["suplidor_id"], name: "index_aplicaciones_pago_factura_divisas_on_suplidor_id"
    t.check_constraint "importe_aplicado_divisa > 0::numeric AND tasa_carrying_aplicada > 0::numeric AND importe_funcional_liberado > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0", name: "app_cxp_fx_snapshot_valido"
  end

  create_table "aplicaciones_recibo_divisas", force: :cascade do |t|
    t.bigint "detalle_recibo_id", null: false
    t.bigint "recibos_ingreso_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "cliente_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "partida_cuenta_cobrar_divisa_id", null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.date "fecha_operacion", null: false
    t.decimal "importe_aplicado_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_carrying_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional_liberado", precision: 20, scale: 6, null: false
    t.string "idempotency_key", limit: 180, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "index_aplicaciones_recibo_divisas_on_cabecera_factura_id"
    t.index ["cliente_id"], name: "index_aplicaciones_recibo_divisas_on_cliente_id"
    t.index ["detalle_recibo_id"], name: "idx_aplicacion_recibo_divisa_detalle_unico", unique: true
    t.index ["detalle_recibo_id"], name: "index_aplicaciones_recibo_divisas_on_detalle_recibo_id"
    t.index ["divisa_id"], name: "index_aplicaciones_recibo_divisas_on_divisa_id"
    t.index ["idempotency_key"], name: "idx_aplicacion_recibo_divisa_idempotencia", unique: true
    t.index ["partida_cuenta_cobrar_divisa_id"], name: "idx_aplicacion_recibo_divisa_partida_unica", unique: true
    t.index ["partida_cuenta_cobrar_divisa_id"], name: "idx_on_partida_cuenta_cobrar_divisa_id_cfcb351bf5"
    t.index ["recibos_ingreso_id", "cabecera_factura_id"], name: "idx_on_recibos_ingreso_id_cabecera_factura_id_0aef1a8a5d"
    t.index ["recibos_ingreso_id"], name: "index_aplicaciones_recibo_divisas_on_recibos_ingreso_id"
    t.check_constraint "importe_aplicado_divisa > 0::numeric AND tasa_carrying_aplicada > 0::numeric AND importe_funcional_liberado > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0", name: "aplicacion_recibo_divisa_snapshot_valido"
  end

  create_table "articulos", force: :cascade do |t|
    t.bigint "imagen_id"
    t.bigint "tipo_articulo_id"
    t.string "nombre"
    t.float "costo_principal"
    t.float "precio_principal"
    t.decimal "existencia", precision: 30, scale: 12
    t.integer "aviso_existencia"
    t.string "codigo"
    t.date "fecha_ingreso"
    t.string "medida"
    t.boolean "is_detallable"
    t.string "medida_alerta"
    t.boolean "calcular_itbis"
    t.boolean "estado"
    t.boolean "is_combo"
    t.float "otros_costos"
    t.string "vendido_en"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "is_materia_prima"
    t.boolean "calcular_saco"
    t.bigint "sub_tipo_articulo_id"
    t.index ["estado", "nombre"], name: "index_articulos_on_estado_and_nombre", unique: true, where: "(estado = true)"
    t.index ["imagen_id"], name: "index_articulos_on_imagen_id"
    t.index ["sub_tipo_articulo_id"], name: "index_articulos_on_sub_tipo_articulo_id"
    t.index ["tipo_articulo_id"], name: "index_articulos_on_tipo_articulo_id"
  end

  create_table "asignaciones_conduces_facturas", force: :cascade do |t|
    t.bigint "detalle_factura_id", null: false
    t.bigint "detalle_conduce_id", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "valor_funcional_reclasificacion", precision: 20, scale: 6
    t.bigint "cuenta_contable_transitoria_id"
    t.bigint "cuenta_contable_costo_ventas_id"
    t.string "modo_cogs"
    t.decimal "valor_wac_asignado", precision: 24, scale: 8
    t.bigint "cuenta_contable_contrapartida_id"
    t.bigint "cuenta_contable_inventario_id"
    t.index ["cuenta_contable_contrapartida_id"], name: "idx_on_cuenta_contable_contrapartida_id_16aec9c417"
    t.index ["cuenta_contable_costo_ventas_id"], name: "idx_on_cuenta_contable_costo_ventas_id_33294985df"
    t.index ["cuenta_contable_inventario_id"], name: "idx_on_cuenta_contable_inventario_id_2f9b80b0e2"
    t.index ["cuenta_contable_transitoria_id"], name: "idx_on_cuenta_contable_transitoria_id_e39578a115"
    t.index ["detalle_conduce_id"], name: "idx_asig_conduce_factura_despacho"
    t.index ["detalle_conduce_id"], name: "index_asignaciones_conduces_facturas_on_detalle_conduce_id"
    t.index ["detalle_factura_id", "detalle_conduce_id"], name: "idx_asig_conduce_factura_par_unico", unique: true
    t.index ["detalle_factura_id"], name: "index_asignaciones_conduces_facturas_on_detalle_factura_id"
    t.check_constraint "cantidad_base > 0::numeric", name: "asig_conduce_factura_cantidad_positiva"
    t.check_constraint "modo_cogs IS NULL AND valor_wac_asignado IS NULL AND cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_inventario_id IS NULL AND (valor_funcional_reclasificacion IS NULL AND cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR valor_funcional_reclasificacion > 0::numeric AND cuenta_contable_transitoria_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL) OR modo_cogs::text = 'sin_contabilidad'::text AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0::numeric AND valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion = 0::numeric AND cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_transitoria_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR modo_cogs::text = 'al_conducir'::text AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0::numeric AND valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0::numeric AND cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_transitoria_id IS NULL AND (cuenta_contable_inventario_id IS NULL OR cuenta_contable_inventario_id = cuenta_contable_contrapartida_id) OR modo_cogs::text = 'al_facturar_directo'::text AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0::numeric AND valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0::numeric AND cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_inventario_id = cuenta_contable_contrapartida_id AND cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_transitoria_id IS NULL OR modo_cogs::text = 'al_facturar_diferido'::text AND valor_wac_asignado IS NOT NULL AND valor_wac_asignado > 0::numeric AND valor_funcional_reclasificacion IS NOT NULL AND valor_funcional_reclasificacion > 0::numeric AND cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_transitoria_id = cuenta_contable_contrapartida_id AND cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_inventario_id <> cuenta_contable_contrapartida_id", name: "asig_conduce_factura_modo_cogs_snapshot_consistente"
  end

  create_table "asignaciones_despachos_notas_credito", force: :cascade do |t|
    t.bigint "detalle_factura_nota_id", null: false
    t.bigint "detalle_conduce_id", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "asignacion_conduce_factura_id"
    t.string "modo_cogs"
    t.string "snapshot_contable_estado"
    t.decimal "valor_wac_devuelto", precision: 24, scale: 8
    t.decimal "valor_funcional_cogs_devuelto", precision: 20, scale: 6
    t.bigint "cuenta_contable_contrapartida_id"
    t.bigint "cuenta_contable_costo_ventas_id"
    t.index ["asignacion_conduce_factura_id"], name: "idx_on_asignacion_conduce_factura_id_05d0a67ec2"
    t.index ["cuenta_contable_contrapartida_id"], name: "idx_on_cuenta_contable_contrapartida_id_ec50f9dace"
    t.index ["cuenta_contable_costo_ventas_id"], name: "idx_on_cuenta_contable_costo_ventas_id_71d0a4c1ac"
    t.index ["detalle_conduce_id"], name: "idx_on_detalle_conduce_id_2a5a0ba1d8"
    t.index ["detalle_factura_nota_id", "detalle_conduce_id"], name: "idx_asig_desp_nota_credito_unica", unique: true
    t.index ["detalle_factura_nota_id"], name: "idx_on_detalle_factura_nota_id_c343b93ef9"
    t.check_constraint "cantidad_base > 0::numeric", name: "asig_desp_nota_credito_cantidad_positiva"
    t.check_constraint "snapshot_contable_estado IS NULL AND asignacion_conduce_factura_id IS NULL AND modo_cogs IS NULL AND valor_wac_devuelto IS NULL AND valor_funcional_cogs_devuelto IS NULL AND cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR snapshot_contable_estado::text = 'pendiente'::text AND (modo_cogs::text = ANY (ARRAY['al_conducir'::character varying, 'al_facturar_diferido'::character varying, 'al_facturar_directo'::character varying]::text[])) AND valor_wac_devuelto IS NULL AND valor_funcional_cogs_devuelto IS NULL AND cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL OR snapshot_contable_estado::text = 'pendiente'::text AND modo_cogs::text = 'sin_contabilidad'::text AND valor_wac_devuelto IS NULL AND valor_funcional_cogs_devuelto IS NULL AND cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR snapshot_contable_estado::text = 'capturado'::text AND (modo_cogs::text = ANY (ARRAY['al_conducir'::character varying, 'al_facturar_diferido'::character varying, 'al_facturar_directo'::character varying]::text[])) AND valor_wac_devuelto > 0::numeric AND valor_funcional_cogs_devuelto > 0::numeric AND cuenta_contable_contrapartida_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL OR snapshot_contable_estado::text = 'capturado'::text AND modo_cogs::text = 'sin_contabilidad'::text AND valor_wac_devuelto > 0::numeric AND valor_funcional_cogs_devuelto = 0::numeric AND cuenta_contable_contrapartida_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL", name: "asig_nota_credito_snapshot_contable_consistente"
  end

  create_table "asignaciones_faltantes_notas_credito", force: :cascade do |t|
    t.bigint "nota_id", null: false
    t.bigint "detalle_factura_nota_id", null: false
    t.bigint "faltante_inventario_valorizado_id", null: false
    t.bigint "asignacion_regularizacion_faltante_id"
    t.bigint "reversa_de_id"
    t.bigint "movimiento_fisico_id"
    t.bigint "movimiento_wac_id"
    t.bigint "cuenta_contable_inventario_id"
    t.bigint "cuenta_contable_costo_ventas_id"
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "tipo", null: false
    t.string "segmento", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "valor_wac_snapshot", precision: 24, scale: 8, null: false
    t.decimal "valor_funcional_cogs_snapshot", precision: 20, scale: 6, null: false
    t.boolean "contabilidad_habilitada_snapshot", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "estado", null: false
    t.decimal "costo_unitario_wac_snapshot", precision: 29, scale: 27
    t.boolean "cuenta_comun_inventario_snapshot"
    t.string "entidad_type_inventario_snapshot"
    t.bigint "entidad_id_inventario_snapshot"
    t.boolean "cuenta_comun_cogs_snapshot"
    t.string "entidad_type_cogs_snapshot"
    t.bigint "entidad_id_cogs_snapshot"
    t.index ["asignacion_regularizacion_faltante_id"], name: "idx_on_asignacion_regularizacion_faltante_id_be646e2de7"
    t.index ["cuenta_contable_costo_ventas_id"], name: "idx_on_cuenta_contable_costo_ventas_id_f660369ed3"
    t.index ["cuenta_contable_inventario_id"], name: "idx_on_cuenta_contable_inventario_id_8d5a18907b"
    t.index ["detalle_factura_nota_id"], name: "idx_on_detalle_factura_nota_id_15c91c16c2"
    t.index ["faltante_inventario_valorizado_id"], name: "idx_on_faltante_inventario_valorizado_id_551d94c78e"
    t.index ["movimiento_fisico_id"], name: "idx_asig_faltante_nc_fisico_unico", unique: true, where: "(movimiento_fisico_id IS NOT NULL)"
    t.index ["movimiento_fisico_id"], name: "idx_on_movimiento_fisico_id_b419f76864"
    t.index ["movimiento_wac_id"], name: "idx_asig_faltante_nc_wac_unico", unique: true, where: "(movimiento_wac_id IS NOT NULL)"
    t.index ["movimiento_wac_id"], name: "idx_on_movimiento_wac_id_734d7f1f91"
    t.index ["nota_id", "detalle_factura_nota_id", "faltante_inventario_valorizado_id", "segmento", "asignacion_regularizacion_faltante_id"], name: "idx_asig_faltante_nc_nota_regularizacion_unica", unique: true, where: "(((tipo)::text = 'asignacion'::text) AND (asignacion_regularizacion_faltante_id IS NOT NULL))"
    t.index ["nota_id", "detalle_factura_nota_id", "faltante_inventario_valorizado_id", "segmento"], name: "idx_asig_faltante_nc_nota_tramo_unico", unique: true, where: "(((tipo)::text = 'asignacion'::text) AND (asignacion_regularizacion_faltante_id IS NULL))"
    t.index ["nota_id"], name: "index_asignaciones_faltantes_notas_credito_on_nota_id"
    t.index ["request_key"], name: "idx_asig_faltantes_nota_credito_request", unique: true
    t.index ["reversa_de_id"], name: "idx_asig_faltante_nc_reversa_unica", unique: true, where: "(reversa_de_id IS NOT NULL)"
    t.index ["reversa_de_id"], name: "index_asignaciones_faltantes_notas_credito_on_reversa_de_id"
    t.index ["user_id"], name: "index_asignaciones_faltantes_notas_credito_on_user_id"
    t.check_constraint "(cuenta_comun_inventario_snapshot IS NULL AND entidad_type_inventario_snapshot IS NULL AND entidad_id_inventario_snapshot IS NULL OR (cuenta_comun_inventario_snapshot = ANY (ARRAY[true, false])) AND (entidad_type_inventario_snapshot IS NULL AND entidad_id_inventario_snapshot IS NULL OR entidad_type_inventario_snapshot IS NOT NULL AND entidad_id_inventario_snapshot IS NOT NULL) AND (cuenta_comun_inventario_snapshot = false OR entidad_id_inventario_snapshot IS NOT NULL)) AND (cuenta_comun_cogs_snapshot IS NULL AND entidad_type_cogs_snapshot IS NULL AND entidad_id_cogs_snapshot IS NULL OR (cuenta_comun_cogs_snapshot = ANY (ARRAY[true, false])) AND (entidad_type_cogs_snapshot IS NULL AND entidad_id_cogs_snapshot IS NULL OR entidad_type_cogs_snapshot IS NOT NULL AND entidad_id_cogs_snapshot IS NOT NULL) AND (cuenta_comun_cogs_snapshot = false OR entidad_id_cogs_snapshot IS NOT NULL))", name: "asig_faltante_nc_dimensiones_coherentes"
    t.check_constraint "cantidad_base > 0::numeric AND valor_wac_snapshot >= 0::numeric AND valor_funcional_cogs_snapshot >= 0::numeric AND (tipo::text = 'asignacion'::text AND reversa_de_id IS NULL OR tipo::text = 'reversa'::text AND reversa_de_id IS NOT NULL) AND (segmento::text = 'pendiente_no_entregado'::text AND estado::text = 'sellada'::text AND asignacion_regularizacion_faltante_id IS NULL AND movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND valor_wac_snapshot = 0::numeric AND valor_funcional_cogs_snapshot = 0::numeric AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR segmento::text = 'cubierto_wac'::text AND estado::text = 'sellada'::text AND asignacion_regularizacion_faltante_id IS NULL AND movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0::numeric OR segmento::text = 'regularizado'::text AND estado::text = 'sellada'::text AND asignacion_regularizacion_faltante_id IS NOT NULL AND movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND valor_wac_snapshot > 0::numeric OR segmento::text = 'regularizado'::text AND estado::text = 'pendiente'::text AND tipo::text = 'asignacion'::text AND reversa_de_id IS NULL AND asignacion_regularizacion_faltante_id IS NOT NULL AND movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND valor_wac_snapshot > 0::numeric AND costo_unitario_wac_snapshot > 0::numeric)", name: "asig_faltante_nc_snapshot_coherente"
    t.check_constraint "estado::text = ANY (ARRAY['pendiente'::character varying, 'sellada'::character varying]::text[])", name: "asig_faltante_nc_estado_valido"
    t.check_constraint "segmento::text = 'pendiente_no_entregado'::text AND valor_funcional_cogs_snapshot = 0::numeric AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR segmento::text <> 'pendiente_no_entregado'::text AND contabilidad_habilitada_snapshot = false AND valor_funcional_cogs_snapshot = 0::numeric AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL OR segmento::text <> 'pendiente_no_entregado'::text AND contabilidad_habilitada_snapshot = true AND valor_funcional_cogs_snapshot > 0::numeric AND cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL", name: "asig_faltante_nc_cuentas_contables_coherentes"
    t.check_constraint "segmento::text = ANY (ARRAY['cubierto_wac'::character varying, 'pendiente_no_entregado'::character varying, 'regularizado'::character varying]::text[])", name: "asig_faltante_nc_segmento_valido"
    t.check_constraint "tipo::text = ANY (ARRAY['asignacion'::character varying, 'reversa'::character varying]::text[])", name: "asig_faltante_nc_tipo_valido"
  end

  create_table "asignaciones_recepciones_compras", force: :cascade do |t|
    t.bigint "recepcion_compra_detalle_id", null: false
    t.bigint "detalle_factura_id", null: false
    t.bigint "detalle_asiento_recepcion_id", null: false
    t.bigint "cuenta_contable_recepcion_id", null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contable_recepcion_id"], name: "idx_asignacion_recepcion_cuenta"
    t.index ["detalle_asiento_recepcion_id"], name: "idx_asignacion_recepcion_asiento"
    t.index ["detalle_factura_id"], name: "index_asignaciones_recepciones_compras_on_detalle_factura_id", unique: true
    t.index ["recepcion_compra_detalle_id"], name: "idx_asignacion_recepcion_detalle"
  end

  create_table "asignaciones_regularizacion_faltantes", force: :cascade do |t|
    t.bigint "faltante_inventario_valorizado_id", null: false
    t.bigint "movimiento_compra_valorizado_id", null: false
    t.bigint "reversa_de_id"
    t.bigint "user_id", null: false
    t.bigint "cuenta_contable_inventario_id"
    t.bigint "cuenta_contable_costo_ventas_id"
    t.bigint "contabilizacion_automatica_id"
    t.bigint "cabeza_asiento_contable_id"
    t.date "fecha_efectiva", null: false
    t.string "tipo", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional_snapshot", precision: 24, scale: 10, null: false
    t.decimal "valor_wac_snapshot", precision: 24, scale: 8, null: false
    t.decimal "valor_funcional_contable_snapshot", precision: 20, scale: 6, null: false
    t.boolean "contabilidad_habilitada_snapshot", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "movimiento_fisico_id"
    t.bigint "movimiento_wac_id"
    t.bigint "fuente_asiento_inventario_compra_id"
    t.index ["cabeza_asiento_contable_id"], name: "idx_asig_regularizacion_asiento_unico", unique: true, where: "(((tipo)::text = 'regularizacion'::text) AND (cabeza_asiento_contable_id IS NOT NULL))"
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_791ed23312"
    t.index ["contabilizacion_automatica_id"], name: "idx_asig_regularizacion_posting_unico", unique: true, where: "(((tipo)::text = 'regularizacion'::text) AND (contabilizacion_automatica_id IS NOT NULL))"
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_ee7d8186b9"
    t.index ["cuenta_contable_costo_ventas_id"], name: "idx_on_cuenta_contable_costo_ventas_id_e7063510d5"
    t.index ["cuenta_contable_inventario_id"], name: "idx_on_cuenta_contable_inventario_id_b1def3848c"
    t.index ["faltante_inventario_valorizado_id", "movimiento_compra_valorizado_id", "tipo"], name: "idx_asig_faltante_compra_unica", unique: true
    t.index ["faltante_inventario_valorizado_id"], name: "idx_on_faltante_inventario_valorizado_id_9ea5c668ba"
    t.index ["fuente_asiento_inventario_compra_id"], name: "idx_on_fuente_asiento_inventario_compra_id_1313ea6aa8"
    t.index ["movimiento_compra_valorizado_id"], name: "idx_on_movimiento_compra_valorizado_id_2cc396d3f6"
    t.index ["movimiento_fisico_id"], name: "idx_asig_regularizacion_mov_fisico_unico", unique: true, where: "(movimiento_fisico_id IS NOT NULL)"
    t.index ["movimiento_fisico_id"], name: "idx_on_movimiento_fisico_id_802146f7bb"
    t.index ["movimiento_wac_id"], name: "idx_asig_regularizacion_mov_wac_unico", unique: true, where: "(movimiento_wac_id IS NOT NULL)"
    t.index ["movimiento_wac_id"], name: "idx_on_movimiento_wac_id_889638d84d"
    t.index ["request_key"], name: "idx_asig_regularizacion_faltante_request", unique: true
    t.index ["reversa_de_id"], name: "idx_asig_regularizacion_reversa_unica", unique: true, where: "(reversa_de_id IS NOT NULL)"
    t.index ["reversa_de_id"], name: "index_asignaciones_regularizacion_faltantes_on_reversa_de_id"
    t.index ["user_id"], name: "index_asignaciones_regularizacion_faltantes_on_user_id"
    t.check_constraint "cantidad_base > 0::numeric AND costo_unitario_funcional_snapshot > 0::numeric AND valor_wac_snapshot > 0::numeric AND valor_funcional_contable_snapshot >= 0::numeric", name: "asig_regularizacion_faltante_valores_positivos"
    t.check_constraint "contabilidad_habilitada_snapshot = true AND valor_funcional_contable_snapshot = round(valor_wac_snapshot, 6)", name: "asig_faltante_gl_valor_coincide_wac_redondeado"
    t.check_constraint "contabilidad_habilitada_snapshot = true AND valor_funcional_contable_snapshot > 0::numeric AND cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL AND contabilizacion_automatica_id IS NOT NULL AND cabeza_asiento_contable_id IS NOT NULL OR contabilidad_habilitada_snapshot = false AND valor_funcional_contable_snapshot = 0::numeric AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL AND contabilizacion_automatica_id IS NULL AND cabeza_asiento_contable_id IS NULL", name: "asig_regularizacion_faltante_snapshot_contable_consistente"
    t.check_constraint "tipo::text = 'regularizacion'::text AND reversa_de_id IS NULL OR tipo::text = 'reversa'::text AND reversa_de_id IS NOT NULL", name: "asig_regularizacion_faltante_tipo_reversa_valido"
  end

  create_table "atestaciones_monetarias_depositos", force: :cascade do |t|
    t.bigint "deposito_id", null: false
    t.bigint "user_id", null: false
    t.boolean "es_moneda_funcional_snapshot", null: false
    t.bigint "moneda_funcional_id", null: false
    t.integer "version", default: 1, null: false
    t.bigint "divisa_id", null: false
    t.string "divisa_codigo_snapshot", limit: 80, null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.string "fuente_tasa", null: false
    t.string "referencia_evidencia", limit: 500, null: false
    t.string "motivo", limit: 500, null: false
    t.datetime "atestada_at", null: false
    t.string "request_key", limit: 200, null: false
    t.string "request_fingerprint", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deposito_id", "version"], name: "idx_atestaciones_monetarias_deposito_version", unique: true
    t.index ["deposito_id"], name: "index_atestaciones_monetarias_depositos_on_deposito_id"
    t.index ["divisa_id"], name: "index_atestaciones_monetarias_depositos_on_divisa_id"
    t.index ["moneda_funcional_id"], name: "index_atestaciones_monetarias_depositos_on_moneda_funcional_id"
    t.index ["request_key"], name: "idx_atestaciones_monetarias_deposito_request_key", unique: true
    t.index ["user_id"], name: "index_atestaciones_monetarias_depositos_on_user_id"
    t.check_constraint "es_moneda_funcional_snapshot AND divisa_id = moneda_funcional_id AND tasa_aplicada = 1::numeric OR NOT es_moneda_funcional_snapshot AND divisa_id <> moneda_funcional_id", name: "chk_atestacion_deposito_identidad_monetaria"
    t.check_constraint "fuente_tasa::text = ANY (ARRAY['documento_original'::character varying, 'soporte_bancario'::character varying, 'declaracion_verificada'::character varying]::text[])", name: "chk_atestacion_monetaria_deposito_fuente"
    t.check_constraint "importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric", name: "chk_atestacion_monetaria_deposito_importes"
  end

  create_table "bancos", force: :cascade do |t|
    t.string "nombre", null: false
    t.string "rnc"
    t.string "comentario"
    t.string "telefono"
    t.string "direccion"
    t.string "ejecutivo_cuenta"
    t.string "telefono_ejecutivo_cuenta"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "cabecera_conduces", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "cliente_id"
    t.integer "numero_conduce"
    t.datetime "fecha_equivalente", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "estado"
    t.index ["cliente_id"], name: "index_cabecera_conduces_on_cliente_id"
    t.index ["user_id"], name: "index_cabecera_conduces_on_user_id"
  end

  create_table "cabecera_facturas", force: :cascade do |t|
    t.bigint "tipo_factura_id"
    t.bigint "suplidor_id"
    t.bigint "cliente_id"
    t.bigint "user_id"
    t.datetime "fecha_viaje", precision: nil
    t.datetime "fecha_equivalente", precision: nil
    t.datetime "fecha_vencimiento", precision: nil
    t.datetime "fecha_valida", precision: nil
    t.datetime "fecha_completada", precision: nil
    t.string "numero_comprobante"
    t.integer "numero_factura"
    t.string "condicion"
    t.string "forma_pago"
    t.float "total_factura"
    t.float "itbis"
    t.float "descuento"
    t.float "Bruto"
    t.boolean "estado"
    t.string "tipo"
    t.string "NoCliente_nombre"
    t.string "NoCliente_direccion"
    t.string "costoYgasto"
    t.boolean "pagada"
    t.integer "vendedor_id"
    t.float "balance"
    t.float "devuelta"
    t.boolean "is_adelantada"
    t.boolean "is_nota"
    t.boolean "is_viaje"
    t.boolean "tiene_nota"
    t.string "aplicada_a"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "identificador"
    t.integer "pre_factura"
    t.integer "cotizacion"
    t.boolean "can_pagar"
    t.string "serie"
    t.string "fecha_hora_firma"
    t.string "trackId"
    t.string "security_code"
    t.string "xml_file_name"
    t.string "qr_url_dgii"
    t.string "is_aceptada"
    t.string "dgii_message"
    t.boolean "is_ncf_modificado", default: false
    t.string "NoCliente_rnc"
    t.boolean "is_external", default: false
    t.bigint "divisa_id"
    t.bigint "tasa_cambio_id"
    t.decimal "tasa_aplicada", precision: 20, scale: 10
    t.date "tasa_fecha_aplicada"
    t.string "divisa_codigo_snapshot"
    t.string "evento_salida_factura_adelantada"
    t.string "dgii_send_status"
    t.string "dgii_fiscal_status"
    t.string "dgii_sequence_status"
    t.boolean "dgii_contingency", default: false, null: false
    t.bigint "configuracion_moneda_extranjera_id"
    t.bigint "divisa_funcional_id"
    t.integer "configuracion_moneda_extranjera_version"
    t.string "fuente_tasa_fx", limit: 40
    t.string "divisa_funcional_codigo_snapshot", limit: 30
    t.decimal "total_divisa_decimal", precision: 20, scale: 6
    t.decimal "itbis_divisa_decimal", precision: 20, scale: 6
    t.decimal "descuento_divisa_decimal", precision: 20, scale: 6
    t.decimal "total_funcional_decimal", precision: 20, scale: 6
    t.decimal "itbis_funcional_decimal", precision: 20, scale: 6
    t.decimal "descuento_funcional_decimal", precision: 20, scale: 6
    t.decimal "total_funcional_redondeo_decimal", precision: 20, scale: 6
    t.decimal "itbis_funcional_redondeo_decimal", precision: 20, scale: 6
    t.decimal "descuento_funcional_redondeo_decimal", precision: 20, scale: 6
    t.boolean "es_apertura_auxiliar", default: false, null: false
    t.string "cargos_indirectos_politica_snapshot"
    t.string "base_prorrateo_snapshot"
    t.string "itbis_recuperable_compra_snapshot"
    t.decimal "cargo_indirecto_total_divisa", precision: 20, scale: 6
    t.index ["cliente_id"], name: "index_cabecera_facturas_on_cliente_id"
    t.index ["configuracion_moneda_extranjera_id"], name: "index_cabecera_facturas_on_configuracion_moneda_extranjera_id"
    t.index ["divisa_funcional_id"], name: "index_cabecera_facturas_on_divisa_funcional_id"
    t.index ["divisa_id"], name: "index_cabecera_facturas_on_divisa_id"
    t.index ["suplidor_id"], name: "index_cabecera_facturas_on_suplidor_id"
    t.index ["tasa_cambio_id"], name: "index_cabecera_facturas_on_tasa_cambio_id"
    t.index ["tipo_factura_id"], name: "index_cabecera_facturas_on_tipo_factura_id"
    t.index ["user_id"], name: "index_cabecera_facturas_on_user_id"
    t.check_constraint "(configuracion_moneda_extranjera_id IS NULL) = (configuracion_moneda_extranjera_version IS NULL) AND (divisa_funcional_id IS NULL) = (divisa_funcional_codigo_snapshot IS NULL) AND (total_divisa_decimal IS NULL OR total_divisa_decimal >= 0::numeric) AND (total_funcional_decimal IS NULL OR total_funcional_decimal >= 0::numeric)", name: "cabecera_factura_snapshot_fx_consistente"
    t.check_constraint "cargo_indirecto_total_divisa IS NULL OR cargo_indirecto_total_divisa >= 0::numeric", name: "cabecera_cargo_indirecto_no_negativo"
  end

  create_table "cabezas_asientos_contables", force: :cascade do |t|
    t.bigint "usuario_creador_id", null: false
    t.bigint "usuario_anulador_id"
    t.bigint "periodo_fiscal_id", null: false
    t.string "comentario"
    t.string "tipo"
    t.date "fecha_equivalente"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "is_validated"
    t.string "codigo"
    t.datetime "fecha_anulacion"
    t.bigint "cierre_anual_id"
    t.string "operacion_cierre_anual"
    t.index ["cierre_anual_id", "operacion_cierre_anual"], name: "idx_asientos_cierre_anual_operacion"
    t.index ["cierre_anual_id"], name: "index_cabezas_asientos_contables_on_cierre_anual_id"
    t.index ["periodo_fiscal_id"], name: "index_cabezas_asientos_contables_on_periodo_fiscal_id"
    t.index ["usuario_anulador_id"], name: "index_cabezas_asientos_contables_on_usuario_anulador_id"
    t.index ["usuario_creador_id"], name: "index_cabezas_asientos_contables_on_usuario_creador_id"
  end

  create_table "caja_operativa_eventos", force: :cascade do |t|
    t.bigint "caja_operativa_id", null: false
    t.bigint "user_id", null: false
    t.string "accion", null: false
    t.text "motivo"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["caja_operativa_id"], name: "index_caja_operativa_eventos_on_caja_operativa_id"
    t.index ["user_id"], name: "index_caja_operativa_eventos_on_user_id"
  end

  create_table "caja_operativas", force: :cascade do |t|
    t.date "fecha_operativa", null: false
    t.string "estado", null: false
    t.datetime "cerrada_at"
    t.date "siguiente_fecha_laboral"
    t.bigint "cerrada_por_id"
    t.bigint "cuadre_caja_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cerrada_por_id"], name: "index_caja_operativas_on_cerrada_por_id"
    t.index ["cuadre_caja_id"], name: "index_caja_operativas_on_cuadre_caja_id"
    t.index ["fecha_operativa"], name: "index_caja_operativas_on_fecha_operativa", unique: true
  end

  create_table "calendar_event_links", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "calendar_event_id", null: false
    t.string "linkable_type", null: false
    t.bigint "linkable_id", null: false
    t.string "label"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["calendar_event_id", "linkable_type", "linkable_id"], name: "idx_calendar_event_links_unique_link", unique: true
    t.index ["calendar_event_id"], name: "index_calendar_event_links_on_calendar_event_id"
    t.index ["linkable_type", "linkable_id"], name: "index_calendar_event_links_on_linkable_type_and_linkable_id"
  end

  create_table "calendar_event_types", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "color", null: false
    t.boolean "is_system", default: false, null: false
    t.boolean "active", default: true, null: false
    t.integer "sort_order", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_calendar_event_types_on_active"
    t.index ["slug"], name: "index_calendar_event_types_on_slug", unique: true
    t.index ["sort_order"], name: "index_calendar_event_types_on_sort_order"
  end

  create_table "calendar_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.bigint "calendar_event_type_id", null: false
    t.string "title", null: false
    t.text "description"
    t.string "location"
    t.string "color"
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.date "start_date", null: false
    t.date "end_date", null: false
    t.boolean "all_day", default: false, null: false
    t.string "timezone", default: "America/Santo_Domingo", null: false
    t.string "recurrence_type", default: "none", null: false
    t.text "recurrence_rule"
    t.integer "recurrence_interval", default: 1, null: false
    t.string "recurrence_days", default: [], array: true
    t.date "recurrence_until"
    t.integer "recurrence_count"
    t.string "google_uid"
    t.string "ical_uid"
    t.string "source", default: "manual", null: false
    t.boolean "is_global", default: false, null: false
    t.boolean "is_holiday", default: false, null: false
    t.string "holiday_key"
    t.bigint "created_by_id"
    t.bigint "updated_by_id"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "is_working_day", default: true, null: false
    t.index ["calendar_event_type_id"], name: "index_calendar_events_on_calendar_event_type_id"
    t.index ["created_by_id"], name: "index_calendar_events_on_created_by_id"
    t.index ["deleted_at"], name: "index_calendar_events_on_deleted_at"
    t.index ["end_date"], name: "index_calendar_events_on_end_date"
    t.index ["ends_at"], name: "index_calendar_events_on_ends_at"
    t.index ["google_uid"], name: "index_calendar_events_on_google_uid", where: "(google_uid IS NOT NULL)"
    t.index ["holiday_key"], name: "idx_calendar_events_unique_global_holiday", unique: true, where: "((is_global = true) AND (is_holiday = true) AND (deleted_at IS NULL))"
    t.index ["holiday_key"], name: "index_calendar_events_on_holiday_key"
    t.index ["ical_uid"], name: "index_calendar_events_on_ical_uid", unique: true, where: "(ical_uid IS NOT NULL)"
    t.index ["is_global", "start_date", "end_date"], name: "index_calendar_events_on_is_global_and_start_date_and_end_date"
    t.index ["is_holiday"], name: "index_calendar_events_on_is_holiday"
    t.index ["is_working_day"], name: "index_calendar_events_on_is_working_day"
    t.index ["source"], name: "index_calendar_events_on_source"
    t.index ["start_date", "end_date"], name: "index_calendar_events_on_start_date_and_end_date"
    t.index ["start_date"], name: "index_calendar_events_on_start_date"
    t.index ["starts_at"], name: "index_calendar_events_on_starts_at"
    t.index ["updated_by_id"], name: "index_calendar_events_on_updated_by_id"
  end

  create_table "camiones_viajes", force: :cascade do |t|
    t.bigint "vehiculo_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "origen_type"
    t.bigint "origen_id"
    t.index ["origen_type", "origen_id"], name: "index_camiones_viajes_on_origen"
    t.index ["vehiculo_id"], name: "index_camiones_viajes_on_vehiculo_id"
  end

  create_table "categorias_entidades_contables", force: :cascade do |t|
    t.bigint "cuenta_contable_control_id", null: false
    t.bigint "cuenta_contable_auxiliar_id"
    t.bigint "configuracion_entidad_cuenta_id", null: false
    t.string "descripcion"
    t.string "key"
    t.string "entidad"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_entidad_cuenta_id"], name: "idx_cat_ent_cont_cuenta_cont_config_ent"
    t.index ["cuenta_contable_auxiliar_id"], name: "idx_cat_ent_cont_cuenta_cont_aux"
    t.index ["cuenta_contable_control_id"], name: "idx_cat_ent_cont_cuenta_cont_cont"
  end

  create_table "cheques", force: :cascade do |t|
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "divisa_id", null: false
    t.float "tasa"
    t.float "monto"
    t.float "monto_local"
    t.float "balance"
    t.string "comentario"
    t.datetime "fecha_equivalente"
    t.bigint "user_creador_id", null: false
    t.bigint "last_user_update_id"
    t.date "fecha_update"
    t.bigint "user_anulador_id"
    t.date "fecha_anulacion"
    t.integer "secuencia"
    t.string "estado", default: "active"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "pago_factura_id"
    t.string "estado_liquidacion"
    t.index ["cuenta_bancaria_id"], name: "index_cheques_on_cuenta_bancaria_id"
    t.index ["divisa_id"], name: "index_cheques_on_divisa_id"
    t.index ["last_user_update_id"], name: "index_cheques_on_last_user_update_id"
    t.index ["pago_factura_id"], name: "index_cheques_on_pago_factura_id", unique: true
    t.index ["user_anulador_id"], name: "index_cheques_on_user_anulador_id"
    t.index ["user_creador_id"], name: "index_cheques_on_user_creador_id"
  end

  create_table "cheques_recibidos", force: :cascade do |t|
    t.bigint "configuracion_cheques_recibidos_id", null: false
    t.bigint "recibos_ingreso_id", null: false
    t.bigint "metodo_de_pago_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "cuenta_transitoria_id", null: false
    t.bigint "user_id", null: false
    t.bigint "divisa_id", null: false
    t.string "divisa_codigo_snapshot", null: false
    t.string "numero", limit: 100, null: false
    t.string "banco", limit: 200, null: false
    t.date "fecha_cheque", null: false
    t.decimal "monto", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((banco)::text), lower((numero)::text), fecha_cheque", name: "idx_cheque_recibido_identidad", unique: true
    t.index ["configuracion_cheques_recibidos_id"], name: "idx_cheque_recibido_config"
    t.index ["cuenta_transitoria_id"], name: "index_cheques_recibidos_on_cuenta_transitoria_id"
    t.index ["detalle_asiento_contable_id"], name: "idx_cheque_recibido_gl_unico", unique: true
    t.index ["detalle_asiento_contable_id"], name: "index_cheques_recibidos_on_detalle_asiento_contable_id"
    t.index ["metodo_de_pago_id"], name: "index_cheques_recibidos_on_metodo_de_pago_id", unique: true
    t.index ["recibos_ingreso_id"], name: "index_cheques_recibidos_on_recibos_ingreso_id", unique: true
    t.index ["divisa_id"], name: "index_cheques_recibidos_on_divisa_id"
    t.index ["user_id"], name: "index_cheques_recibidos_on_user_id"
  end

  create_table "choferes_viajes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "recibos_ingreso_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recibos_ingreso_id"], name: "index_choferes_viajes_on_recibos_ingreso_id"
    t.index ["user_id"], name: "index_choferes_viajes_on_user_id"
  end

  create_table "cierre_cuentas", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.float "enero", default: 0.0
    t.float "enero_debito", default: 0.0
    t.float "enero_credito", default: 0.0
    t.float "febrero", default: 0.0
    t.float "febrero_debito", default: 0.0
    t.float "febrero_credito", default: 0.0
    t.float "marzo", default: 0.0
    t.float "marzo_debito", default: 0.0
    t.float "marzo_credito", default: 0.0
    t.float "abril", default: 0.0
    t.float "abril_debito", default: 0.0
    t.float "abril_credito", default: 0.0
    t.float "mayo", default: 0.0
    t.float "mayo_debito", default: 0.0
    t.float "mayo_credito", default: 0.0
    t.float "junio", default: 0.0
    t.float "junio_debito", default: 0.0
    t.float "junio_credito", default: 0.0
    t.float "julio", default: 0.0
    t.float "julio_debito", default: 0.0
    t.float "julio_credito", default: 0.0
    t.float "agosto", default: 0.0
    t.float "agosto_debito", default: 0.0
    t.float "agosto_credito", default: 0.0
    t.float "septiembre", default: 0.0
    t.float "septiembre_debito", default: 0.0
    t.float "septiembre_credito", default: 0.0
    t.float "octubre", default: 0.0
    t.float "octubre_debito", default: 0.0
    t.float "octubre_credito", default: 0.0
    t.float "noviembre", default: 0.0
    t.float "noviembre_debito", default: 0.0
    t.float "noviembre_credito", default: 0.0
    t.float "diciembre", default: 0.0
    t.float "diciembre_debito", default: 0.0
    t.float "diciembre_credito", default: 0.0
    t.float "total_anual", default: 0.0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contable_id"], name: "index_cierre_cuentas_on_cuenta_contable_id"
    t.index ["periodo_fiscal_id"], name: "index_cierre_cuentas_on_periodo_fiscal_id"
  end

  create_table "cierres_anuales", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "reversa_de_id"
    t.integer "generacion", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.string "accion", null: false
    t.string "estado", null: false
    t.text "motivo", null: false
    t.jsonb "configuracion_snapshot", default: {}, null: false
    t.date "fecha_aplicacion", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_cierres_anuales_on_actor_id"
    t.index ["periodo_fiscal_id", "generacion"], name: "idx_cierres_anuales_periodo_generacion", unique: true
    t.index ["periodo_fiscal_id", "request_key"], name: "idx_cierres_anuales_periodo_request_key", unique: true
    t.index ["periodo_fiscal_id"], name: "index_cierres_anuales_on_periodo_fiscal_id"
    t.index ["request_fingerprint"], name: "index_cierres_anuales_on_request_fingerprint"
    t.index ["reversa_de_id"], name: "index_cierres_anuales_on_reversa_de_id"
  end

  create_table "clasificaciones_financieras_cuentas", force: :cascade do |t|
    t.bigint "cuenta_contable_id", null: false
    t.date "vigente_desde", null: false
    t.string "estado_resultados_categoria"
    t.string "balance_categoria"
    t.bigint "actor_id"
    t.string "motivo", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "reinterpretacion_historica", default: false, null: false
    t.index ["actor_id"], name: "index_clasificaciones_financieras_cuentas_on_actor_id"
    t.index ["cuenta_contable_id", "vigente_desde"], name: "idx_clasificaciones_financieras_cuenta_vigencia", unique: true
    t.index ["cuenta_contable_id"], name: "idx_on_cuenta_contable_id_469afba647"
    t.check_constraint "(estado_resultados_categoria IS NULL OR (estado_resultados_categoria::text = ANY (ARRAY['heredar'::character varying, 'ingreso'::character varying, 'contraingreso'::character varying, 'costo'::character varying, 'contracosto'::character varying, 'gasto'::character varying, 'gasto_financiero'::character varying, 'otros_ingresos'::character varying, 'otros_gastos'::character varying]::text[]))) AND (balance_categoria IS NULL OR (balance_categoria::text = ANY (ARRAY['heredar'::character varying, 'activo'::character varying, 'contraactivo'::character varying, 'pasivo'::character varying, 'patrimonio'::character varying]::text[]))) AND (estado_resultados_categoria IS NOT NULL OR balance_categoria IS NOT NULL)", name: "clasif_fin_cuenta_categoria_valida"
    t.check_constraint "length(TRIM(BOTH FROM motivo)) > 0 AND (actor_id IS NOT NULL OR vigente_desde = '0001-01-01'::date AND motivo::text = 'Clasificación declarativa del catálogo estándar.'::text)", name: "clasif_fin_cuenta_actor_motivo_validos"
  end

  create_table "clasificaciones_patrimonio", force: :cascade do |t|
    t.bigint "cuenta_contable_id", null: false
    t.bigint "user_id", null: false
    t.date "vigente_desde", null: false
    t.string "categoria", null: false
    t.text "motivo", null: false
    t.boolean "reinterpretacion_historica", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contable_id", "vigente_desde"], name: "idx_clas_patrimonio_vigencia", unique: true
    t.index ["cuenta_contable_id"], name: "index_clasificaciones_patrimonio_on_cuenta_contable_id"
    t.index ["user_id"], name: "index_clasificaciones_patrimonio_on_user_id"
  end

  create_table "clientes", force: :cascade do |t|
    t.bigint "imagen_id"
    t.string "nombre"
    t.string "apellido"
    t.string "telefono"
    t.string "direccion"
    t.integer "limite_credito"
    t.string "sexo", limit: 1
    t.boolean "estado"
    t.float "maximo_credito"
    t.integer "vendedor_id"
    t.float "balance"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "municipio_id"
    t.index "immutable_unaccent((apellido)::text) gin_trgm_ops", name: "index_clientes_on_unaccent_apellido_trgm", using: :gin
    t.index "immutable_unaccent((nombre)::text) gin_trgm_ops", name: "index_clientes_on_unaccent_nombre_trgm", using: :gin
    t.index ["imagen_id"], name: "index_clientes_on_imagen_id"
    t.index ["municipio_id"], name: "index_clientes_on_municipio_id"
    t.index ["nombre", "apellido"], name: "index_clientes_on_nombre_apellido"
  end

  create_table "commertial_approval_receptions", force: :cascade do |t|
    t.bigint "cabecera_factura_id"
    t.string "eNCF"
    t.string "rnc_emisor"
    t.string "rnc_comprador"
    t.float "monto_total"
    t.integer "estado"
    t.string "fecha_emision"
    t.string "detalleMotivoRechazo"
    t.string "xml_file_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "suplidor_id"
    t.index ["cabecera_factura_id"], name: "index_commertial_approval_receptions_on_cabecera_factura_id"
    t.index ["suplidor_id"], name: "index_commertial_approval_receptions_on_suplidor_id"
  end

  create_table "conciliaciones_bancarias", force: :cascade do |t|
    t.jsonb "cobertura_transitos_snapshot"
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "usuario_creador_id", null: false
    t.bigint "usuario_cerrador_id"
    t.bigint "usuario_cancelador_id"
    t.date "fecha_desde", null: false
    t.date "fecha_hasta", null: false
    t.decimal "saldo_inicial_extracto", precision: 20, scale: 6, null: false
    t.decimal "saldo_final_extracto", precision: 20, scale: 6, null: false
    t.decimal "saldo_libro_apertura_snapshot", precision: 20, scale: 6, null: false
    t.decimal "saldo_libro_inicial", precision: 20, scale: 6
    t.decimal "saldo_libro_final", precision: 20, scale: 6
    t.decimal "movimientos_gl_transito", precision: 20, scale: 6
    t.decimal "saldo_banco_ajustado", precision: 20, scale: 6
    t.decimal "diferencia_cierre", precision: 20, scale: 6
    t.string "estado", default: "abierta", null: false
    t.string "cuenta_bancaria_descripcion_snapshot", null: false
    t.string "numero_cuenta_snapshot", null: false
    t.string "divisa_codigo_snapshot", null: false
    t.string "cuenta_contable_codigo_snapshot", null: false
    t.string "cuenta_contable_descripcion_snapshot", null: false
    t.date "periodo_fecha_inicio_snapshot", null: false
    t.date "periodo_fecha_cierre_snapshot", null: false
    t.datetime "cerrada_at"
    t.datetime "cancelada_at"
    t.string "motivo_cancelacion", limit: 500
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "configuracion_moneda_extranjera_id"
    t.decimal "tasa_apertura_snapshot", precision: 20, scale: 10
    t.decimal "tasa_cierre_snapshot", precision: 20, scale: 10
    t.bigint "tasa_cambio_apertura_id"
    t.bigint "tasa_cambio_cierre_id"
    t.date "fecha_tasa_apertura"
    t.date "fecha_tasa_cierre"
    t.string "fuente_tasa_snapshot", limit: 40
    t.decimal "saldo_inicial_funcional_snapshot", precision: 20, scale: 6
    t.decimal "saldo_final_funcional_snapshot", precision: 20, scale: 6
    t.bigint "asiento_revaluacion_apertura_id"
    t.bigint "asiento_revaluacion_cierre_id"
    t.bigint "asiento_reversa_revaluacion_id"
    t.index ["asiento_revaluacion_apertura_id"], name: "idx_on_asiento_revaluacion_apertura_id_cf59ca9e71"
    t.index ["asiento_revaluacion_cierre_id"], name: "idx_on_asiento_revaluacion_cierre_id_c18a583264"
    t.index ["asiento_reversa_revaluacion_id"], name: "idx_on_asiento_reversa_revaluacion_id_1cc9a4dba2"
    t.index ["configuracion_moneda_extranjera_id"], name: "idx_on_configuracion_moneda_extranjera_id_c7874c0d16"
    t.index ["cuenta_bancaria_id", "fecha_desde", "fecha_hasta"], name: "idx_conciliaciones_bancarias_rango"
    t.index ["cuenta_bancaria_id"], name: "idx_conciliaciones_bancarias_una_abierta", unique: true, where: "((estado)::text = 'abierta'::text)"
    t.index ["cuenta_contable_id"], name: "index_conciliaciones_bancarias_on_cuenta_contable_id"
    t.index ["divisa_id"], name: "index_conciliaciones_bancarias_on_divisa_id"
    t.index ["periodo_fiscal_id"], name: "index_conciliaciones_bancarias_on_periodo_fiscal_id"
    t.index ["tasa_cambio_apertura_id"], name: "index_conciliaciones_bancarias_on_tasa_cambio_apertura_id"
    t.index ["tasa_cambio_cierre_id"], name: "index_conciliaciones_bancarias_on_tasa_cambio_cierre_id"
    t.index ["usuario_cancelador_id"], name: "index_conciliaciones_bancarias_on_usuario_cancelador_id"
    t.index ["usuario_cerrador_id"], name: "index_conciliaciones_bancarias_on_usuario_cerrador_id"
    t.index ["usuario_creador_id"], name: "index_conciliaciones_bancarias_on_usuario_creador_id"
    t.check_constraint "configuracion_moneda_extranjera_id IS NULL OR estado::text <> 'cerrada'::text OR tasa_cierre_snapshot > 0::numeric AND fecha_tasa_cierre IS NOT NULL AND saldo_final_funcional_snapshot IS NOT NULL AND (tasa_cambio_cierre_id IS NOT NULL OR fuente_tasa_snapshot::text = 'captura_manual'::text)", name: "chk_conciliacion_fx_cierre_snapshot"
    t.check_constraint "divisa_id IS NOT NULL AND configuracion_moneda_extranjera_id IS NULL AND fuente_tasa_snapshot IS NULL AND tasa_apertura_snapshot IS NULL AND tasa_cierre_snapshot IS NULL AND tasa_cambio_apertura_id IS NULL AND tasa_cambio_cierre_id IS NULL AND fecha_tasa_apertura IS NULL AND fecha_tasa_cierre IS NULL AND saldo_inicial_funcional_snapshot IS NULL AND saldo_final_funcional_snapshot IS NULL AND asiento_revaluacion_apertura_id IS NULL AND asiento_revaluacion_cierre_id IS NULL AND asiento_reversa_revaluacion_id IS NULL OR configuracion_moneda_extranjera_id IS NOT NULL AND (fuente_tasa_snapshot::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying, 'captura_manual'::character varying]::text[])) AND tasa_apertura_snapshot > 0::numeric AND fecha_tasa_apertura IS NOT NULL AND saldo_inicial_funcional_snapshot IS NOT NULL AND (tasa_cambio_apertura_id IS NOT NULL OR fuente_tasa_snapshot::text = 'captura_manual'::text)", name: "chk_conciliacion_fx_apertura_snapshot"
    t.check_constraint "estado::text = 'abierta'::text AND saldo_libro_inicial IS NULL AND saldo_libro_final IS NULL AND movimientos_gl_transito IS NULL AND saldo_banco_ajustado IS NULL AND diferencia_cierre IS NULL OR estado::text = 'cerrada'::text AND saldo_libro_inicial IS NOT NULL AND saldo_libro_final IS NOT NULL AND movimientos_gl_transito IS NOT NULL AND saldo_banco_ajustado IS NOT NULL AND diferencia_cierre IS NOT NULL OR estado::text = 'cancelada'::text AND saldo_libro_inicial IS NULL AND saldo_libro_final IS NULL AND movimientos_gl_transito IS NULL AND saldo_banco_ajustado IS NULL AND diferencia_cierre IS NULL", name: "chk_conciliaciones_bancarias_snapshots_cierre"
    t.check_constraint "estado::text = 'abierta'::text AND usuario_cerrador_id IS NULL AND cerrada_at IS NULL AND usuario_cancelador_id IS NULL AND cancelada_at IS NULL AND motivo_cancelacion IS NULL OR estado::text = 'cerrada'::text AND usuario_cerrador_id IS NOT NULL AND cerrada_at IS NOT NULL AND usuario_cancelador_id IS NULL AND cancelada_at IS NULL AND motivo_cancelacion IS NULL OR estado::text = 'cancelada'::text AND usuario_cerrador_id IS NULL AND cerrada_at IS NULL AND usuario_cancelador_id IS NOT NULL AND cancelada_at IS NOT NULL AND motivo_cancelacion IS NOT NULL AND length(btrim(motivo_cancelacion::text)) > 0", name: "chk_conciliaciones_bancarias_cierre"
    t.check_constraint "estado::text = ANY (ARRAY['abierta'::character varying, 'cerrada'::character varying, 'cancelada'::character varying]::text[])", name: "chk_conciliaciones_bancarias_estado"
    t.check_constraint "fecha_desde <= fecha_hasta", name: "chk_conciliaciones_bancarias_fechas"
  end

  create_table "conciliaciones_bancarias_matches", force: :cascade do |t|
    t.bigint "partida_extracto_bancario_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "usuario_id", null: false
    t.bigint "usuario_desvinculador_id"
    t.decimal "monto_snapshot", precision: 20, scale: 6, null: false
    t.date "fecha_extracto_snapshot", null: false
    t.date "fecha_libro_snapshot", null: false
    t.string "referencia_snapshot", limit: 120, null: false
    t.string "codigo_asiento_snapshot", limit: 120, null: false
    t.datetime "desvinculado_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "divisa_id_snapshot"
    t.string "divisa_codigo_snapshot", limit: 20
    t.decimal "monto_divisa_snapshot", precision: 20, scale: 6
    t.decimal "tasa_snapshot", precision: 20, scale: 10
    t.index ["detalle_asiento_contable_id"], name: "idx_conciliacion_match_detalle_activo", unique: true, where: "(desvinculado_at IS NULL)"
    t.index ["partida_extracto_bancario_id"], name: "idx_conciliacion_match_historial_partida"
    t.index ["partida_extracto_bancario_id"], name: "idx_conciliacion_match_partida_activa", where: "(desvinculado_at IS NULL)"
    t.index ["usuario_desvinculador_id"], name: "idx_on_usuario_desvinculador_id_d6d1f4b901"
    t.index ["usuario_id"], name: "index_conciliaciones_bancarias_matches_on_usuario_id"
    t.check_constraint "desvinculado_at IS NULL AND usuario_desvinculador_id IS NULL OR desvinculado_at IS NOT NULL AND usuario_desvinculador_id IS NOT NULL", name: "chk_conciliacion_match_desvinculacion"
  end

  create_table "config_articulos", force: :cascade do |t|
    t.float "porciento_ganancia"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "configuracion_cuadres", force: :cascade do |t|
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "configuraciones_cheques_recibidos", force: :cascade do |t|
    t.integer "version", null: false
    t.string "tratamiento_rechazo"
    t.date "vigente_desde", null: false
    t.string "motivo", limit: 500, null: false
    t.bigint "cuenta_transitoria_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_transitoria_id"], name: "idx_on_cuenta_transitoria_id_971f613498"
    t.index ["user_id"], name: "index_configuraciones_cheques_recibidos_on_user_id"
    t.index ["version"], name: "index_configuraciones_cheques_recibidos_on_version", unique: true
    t.index ["vigente_desde"], name: "index_configuraciones_cheques_recibidos_on_vigente_desde", unique: true
    t.check_constraint "tratamiento_rechazo IS NULL OR tratamiento_rechazo::text = 'revertir_cobro'::text", name: "chk_cheque_tratamiento_rechazo"
  end

  create_table "configuraciones_cierres_anuales", force: :cascade do |t|
    t.string "singleton_key", default: "principal", null: false
    t.bigint "cuenta_puente_id", null: false
    t.bigint "cuenta_acumulacion_id", null: false
    t.string "alcance_cuentas_nominales", null: false
    t.bigint "user_actualizacion_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "fecha_reverso"
    t.string "tratamiento_dimensiones"
    t.string "nominal_inactiva"
    t.index ["cuenta_acumulacion_id"], name: "index_configuraciones_cierres_anuales_on_cuenta_acumulacion_id"
    t.index ["cuenta_puente_id"], name: "index_configuraciones_cierres_anuales_on_cuenta_puente_id"
    t.index ["singleton_key"], name: "idx_config_cierre_anual_singleton", unique: true
    t.index ["user_actualizacion_id"], name: "index_configuraciones_cierres_anuales_on_user_actualizacion_id"
  end

  create_table "configuraciones_conversiones_informativas", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "tratamiento", null: false
    t.string "motivo", limit: 1000, null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_configuraciones_conversiones_informativas_on_actor_id"
    t.index ["version"], name: "idx_cfg_conversion_info_version", unique: true
    t.index ["vigente_desde"], name: "idx_cfg_conversion_info_vigencia", unique: true
  end

  create_table "configuraciones_entidades_cuentas", force: :cascade do |t|
    t.string "descripcion"
    t.string "entidad"
    t.bigint "cuenta_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "key"
    t.boolean "is_nacional"
    t.boolean "has_comun"
    t.boolean "has_individual"
    t.boolean "has_categoria"
    t.boolean "has_sub_categoria"
    t.string "agrupacion_default"
    t.index ["cuenta_contable_id"], name: "index_configuraciones_entidades_cuentas_on_cuenta_contable_id"
  end

  create_table "configuraciones_fiscales", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "rnc", null: false
    t.string "regimen", null: false
    t.string "modo_emisor", null: false
    t.boolean "usa_itbis", null: false
    t.boolean "presenta_606", null: false
    t.boolean "presenta_607", null: false
    t.jsonb "cuentas", default: {}, null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_configuraciones_fiscales_on_actor_id"
    t.index ["version"], name: "index_configuraciones_fiscales_on_version", unique: true
    t.index ["vigente_desde"], name: "index_configuraciones_fiscales_on_vigente_desde", unique: true
  end

  create_table "configuraciones_flujos_efectivos", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "motivo", null: false
    t.bigint "user_creacion_id", null: false
    t.datetime "publicada_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "metodo"
    t.index ["user_creacion_id"], name: "index_configuraciones_flujos_efectivos_on_user_creacion_id"
    t.index ["version"], name: "idx_config_flujo_efectivo_version", unique: true
    t.index ["vigente_desde"], name: "idx_config_flujo_efectivo_vigencia", unique: true
    t.check_constraint "metodo IS NULL OR (metodo::text = ANY (ARRAY['directo'::character varying, 'indirecto'::character varying]::text[]))", name: "config_flujo_efectivo_metodo_valido"
    t.check_constraint "version > 0 AND length(TRIM(BOTH FROM motivo)) > 0", name: "config_flujo_efectivo_version_motivo_validos"
  end

  create_table "configuraciones_inventario_costeo", force: :cascade do |t|
    t.string "singleton_key", default: "principal", null: false
    t.string "itbis_recuperable"
    t.string "cargos_indirectos"
    t.string "base_prorrateo"
    t.string "devoluciones_compra"
    t.string "compras_retroactivas"
    t.string "inventario_negativo"
    t.bigint "user_actualizacion_id"
    t.integer "revision", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "evento_salida_factura_adelantada"
    t.string "devoluciones_venta"
    t.string "existencia_inicial_articulo"
    t.string "cogs_conduce_independiente"
    t.string "orden_regularizacion_faltantes"
    t.string "tratamiento_faltantes_cierre"
    t.index ["singleton_key"], name: "idx_config_inventario_costeo_singleton", unique: true
    t.index ["user_actualizacion_id"], name: "idx_on_user_actualizacion_id_d01cd33dee"
    t.check_constraint "orden_regularizacion_faltantes IS NULL OR (orden_regularizacion_faltantes::text = ANY (ARRAY['mas_antiguo_primero'::character varying, 'mas_reciente_primero'::character varying]::text[]))", name: "config_inventario_orden_faltantes_valido"
    t.check_constraint "tratamiento_faltantes_cierre IS NULL OR (tratamiento_faltantes_cierre::text = ANY (ARRAY['bloquear_cierre_con_faltantes'::character varying, 'arrastrar_faltantes_abiertos'::character varying]::text[]))", name: "config_inventario_cierre_faltantes_valido"
  end

  create_table "configuraciones_liquidaciones_depositos", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "motivo", limit: 500, null: false
    t.string "politica_fecha_reversa", null: false
    t.bigint "user_creacion_id", null: false
    t.datetime "publicada_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_creacion_id"], name: "idx_on_user_creacion_id_4fb5e8e483"
    t.index ["version"], name: "idx_config_liq_depositos_version", unique: true
    t.index ["vigente_desde"], name: "idx_config_liq_depositos_vigencia", unique: true
    t.check_constraint "politica_fecha_reversa::text = ANY (ARRAY['periodo_original'::character varying, 'siguiente_periodo_abierto'::character varying]::text[])", name: "chk_config_liq_depositos_reversa"
  end

  create_table "configuraciones_liquidaciones_transferencias", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "motivo", null: false
    t.bigint "cuenta_contable_transito_id", null: false
    t.string "politica_fecha_reversa", null: false
    t.bigint "user_creacion_id", null: false
    t.datetime "publicada_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contable_transito_id"], name: "idx_on_cuenta_contable_transito_id_64e8d74854"
    t.index ["user_creacion_id"], name: "idx_on_user_creacion_id_7de60d0166"
    t.index ["version"], name: "idx_config_liquidaciones_transferencia_version", unique: true
    t.index ["vigente_desde"], name: "idx_config_liquidaciones_transferencia_vigencia", unique: true
    t.check_constraint "version > 0 AND length(TRIM(BOTH FROM motivo)) > 0 AND (politica_fecha_reversa::text = ANY (ARRAY['periodo_original'::character varying, 'siguiente_periodo_abierto'::character varying]::text[]))", name: "config_liquidacion_transferencia_valida"
  end

  create_table "configuraciones_monedas_extranjeras", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "motivo", limit: 500, null: false
    t.bigint "user_creacion_id", null: false
    t.datetime "publicada_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_creacion_id"], name: "index_configuraciones_monedas_extranjeras_on_user_creacion_id"
    t.index ["version"], name: "idx_config_moneda_extranjera_version_unica", unique: true
    t.index ["vigente_desde"], name: "idx_config_moneda_extranjera_vigencia_unica", unique: true
  end

  create_table "configuraciones_reconocimiento_electronico", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "reconocimiento", null: false
    t.string "fecha_contable", null: false
    t.string "inventario", null: false
    t.string "motivo", limit: 1000, null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "alcance", default: "credito", null: false
    t.string "pago"
    t.index ["actor_id"], name: "index_configuraciones_reconocimiento_electronico_on_actor_id"
    t.index ["alcance", "vigente_desde"], name: "idx_recon_electronico_alcance_vigencia", unique: true
    t.index ["version"], name: "idx_recon_electronico_version", unique: true
  end

  create_table "configuraciones_reconocimiento_notas_credito", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "reconocimiento", null: false
    t.string "fecha_contable", null: false
    t.string "inventario", null: false
    t.string "motivo", limit: 1000, null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "alcance", default: "credito", null: false
    t.index ["actor_id"], name: "index_configuraciones_reconocimiento_notas_credito_on_actor_id"
    t.index ["version"], name: "idx_cfg_nota_elec_version", unique: true
    t.index ["alcance", "vigente_desde"], name: "idx_cfg_nota_elec_alcance_vigencia", unique: true
    t.string "tasa"
    t.string "representacion_fiscal"
    t.string "evidencia_autorizacion_fiscal"
  end

  create_table "configuraciones_reemplazos_fiscales", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "tratamiento", null: false
    t.string "motivo", limit: 1000, null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_configuraciones_reemplazos_fiscales_on_actor_id"
    t.index ["version"], name: "idx_cfg_reemplazo_version", unique: true
    t.index ["vigente_desde"], name: "idx_cfg_reemplazo_vigencia", unique: true
  end

  create_table "configuraciones_revaluacion_auxiliares_fx", force: :cascade do |t|
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "fuente_tasa", null: false
    t.string "politica_reversa", null: false
    t.bigint "cuenta_ganancia_id", null: false
    t.bigint "cuenta_perdida_id", null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_configuraciones_revaluacion_auxiliares_fx_on_actor_id"
    t.index ["cuenta_ganancia_id"], name: "idx_on_cuenta_ganancia_id_74b60d50c5"
    t.index ["cuenta_perdida_id"], name: "idx_on_cuenta_perdida_id_0859dc8618"
    t.index ["version"], name: "index_configuraciones_revaluacion_auxiliares_fx_on_version", unique: true
    t.index ["vigente_desde"], name: "idx_on_vigente_desde_3c1702ea5a", unique: true
  end

  create_table "configuraciones_sistema", force: :cascade do |t|
    t.string "singleton_key", default: "principal", null: false
    t.string "firebase_empresa_id", null: false
    t.boolean "has_contabilidad"
    t.string "firebase_revision"
    t.datetime "firebase_synchronized_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["singleton_key"], name: "idx_configuracion_sistema_singleton", unique: true
  end

  create_table "contabilizaciones_automaticas", force: :cascade do |t|
    t.string "idempotency_key", null: false
    t.string "evento_key", null: false
    t.string "origen_type", null: false
    t.bigint "origen_id", null: false
    t.integer "revision", null: false
    t.string "fingerprint", null: false
    t.string "plantilla_key", null: false
    t.integer "plantilla_version", null: false
    t.date "fecha", null: false
    t.string "estado", default: "pendiente", null: false
    t.integer "intentos", default: 0, null: false
    t.text "ultimo_error"
    t.datetime "ultimo_intento_at"
    t.datetime "procesado_at"
    t.bigint "cabeza_asiento_contable_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_contabilizaciones_automaticas_asiento", unique: true
    t.index ["estado"], name: "idx_contabilizaciones_automaticas_estado"
    t.index ["evento_key", "origen_type", "origen_id", "revision"], name: "idx_contabilizaciones_automaticas_evento_origen_revision", unique: true
    t.index ["idempotency_key"], name: "idx_contabilizaciones_automaticas_idempotencia", unique: true
  end

  create_table "contenido_articulos", force: :cascade do |t|
    t.bigint "articulo_id"
    t.integer "referencia"
    t.float "costo"
    t.float "precio"
    t.integer "cantidad"
    t.string "medida"
    t.string "condicion"
    t.boolean "calcular_itbis"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["articulo_id"], name: "index_contenido_articulos_on_articulo_id"
  end

  create_table "conversiones_informativas", force: :cascade do |t|
    t.bigint "origen_id", null: false
    t.bigint "destino_id", null: false
    t.bigint "configuracion_conversion_informativa_id", null: false
    t.bigint "actor_id", null: false
    t.jsonb "snapshot", null: false
    t.string "huella", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_conversiones_informativas_on_actor_id"
    t.index ["configuracion_conversion_informativa_id"], name: "idx_conversion_info_config"
    t.index ["destino_id"], name: "index_conversiones_informativas_on_destino_id", unique: true
    t.index ["origen_id"], name: "index_conversiones_informativas_on_origen_id", unique: true
  end

  create_table "costo_fletes", force: :cascade do |t|
    t.bigint "municipio_id", null: false
    t.float "costo", default: 0.0
    t.boolean "estado", default: true
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["municipio_id"], name: "index_costo_fletes_on_municipio_id"
  end

  create_table "costos_fletes_historiales", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "costo_flete_id"
    t.integer "municipio_id"
    t.float "costo"
    t.boolean "estado"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["costo_flete_id"], name: "index_costos_fletes_historiales_on_costo_flete_id"
    t.index ["user_id"], name: "index_costos_fletes_historiales_on_user_id"
  end

  create_table "cuadre_caja_denominaciones", force: :cascade do |t|
    t.bigint "cuadre_caja_id", null: false
    t.string "denomination_type", null: false
    t.string "currency_code", default: "DOP", null: false
    t.decimal "denomination_value", precision: 18, scale: 2, null: false
    t.decimal "quantity", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "exchange_rate", precision: 18, scale: 6, default: "1.0", null: false
    t.decimal "foreign_amount", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "local_currency_total", precision: 18, scale: 2, default: "0.0", null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "divisa_id"
    t.bigint "tasa_cambio_id"
    t.index ["cuadre_caja_id", "denomination_type", "currency_code", "denomination_value"], name: "idx_cuadre_denominaciones_unique", unique: true
    t.index ["cuadre_caja_id"], name: "index_cuadre_caja_denominaciones_on_cuadre_caja_id"
    t.index ["divisa_id"], name: "index_cuadre_caja_denominaciones_on_divisa_id"
    t.index ["tasa_cambio_id"], name: "index_cuadre_caja_denominaciones_on_tasa_cambio_id"
  end

  create_table "cuadre_caja_eventos", force: :cascade do |t|
    t.bigint "cuadre_caja_id", null: false
    t.bigint "user_id"
    t.string "event_type", null: false
    t.string "from_status"
    t.string "to_status"
    t.text "reason"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuadre_caja_id", "created_at"], name: "idx_cuadre_eventos_fecha"
    t.index ["cuadre_caja_id"], name: "index_cuadre_caja_eventos_on_cuadre_caja_id"
    t.index ["user_id"], name: "index_cuadre_caja_eventos_on_user_id"
  end

  create_table "cuadre_caja_movimientos", force: :cascade do |t|
    t.bigint "cuadre_caja_id", null: false
    t.string "movement_group", null: false
    t.string "payment_method", null: false
    t.string "description", null: false
    t.string "reference"
    t.string "counterparty_name"
    t.string "bank_name"
    t.decimal "amount", precision: 18, scale: 2, default: "0.0", null: false
    t.integer "position", default: 0, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_key"
    t.index ["cuadre_caja_id", "movement_group"], name: "idx_cuadre_movimientos_group"
    t.index ["cuadre_caja_id", "source_key"], name: "idx_cuadre_movimientos_source_key", unique: true, where: "(source_key IS NOT NULL)"
    t.index ["cuadre_caja_id"], name: "index_cuadre_caja_movimientos_on_cuadre_caja_id"
  end

  create_table "cuadre_cajas", force: :cascade do |t|
    t.bigint "user_id"
    t.float "total_general"
    t.float "total_venta_credito"
    t.float "total_venta_contado"
    t.float "total_recibo_ingreso"
    t.float "total_anterior"
    t.integer "numero_reporte"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.datetime "fecha_equivalente", precision: nil
    t.date "closing_date", null: false
    t.string "status", default: "submitted", null: false
    t.string "closing_version", default: "legacy", null: false
    t.string "source_type", default: "system", null: false
    t.string "currency_code", default: "DOP", null: false
    t.bigint "prepared_by_id"
    t.bigint "approved_by_id"
    t.bigint "submitted_by_id"
    t.bigint "rejected_by_id"
    t.bigint "reopened_by_id"
    t.datetime "submitted_at"
    t.datetime "approved_at"
    t.datetime "rejected_at"
    t.datetime "reopened_at"
    t.decimal "local_bills_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "local_coins_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "foreign_currency_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "physical_cash_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "other_payment_methods_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "additional_transfers_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "operational_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "final_consumer_invoices_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "income_receipts_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "system_income_total", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "difference_amount", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "reconciliation_tolerance", precision: 18, scale: 2, default: "0.0", null: false
    t.boolean "considered_balanced", default: false, null: false
    t.jsonb "system_income_details", default: {}, null: false
    t.text "notes"
    t.text "rejection_reason"
    t.text "reopen_reason"
    t.decimal "opening_cash_fund", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "next_day_cash_fund", precision: 18, scale: 2, default: "0.0", null: false
    t.decimal "expected_total", precision: 18, scale: 2, default: "0.0", null: false
    t.index ["approved_by_id"], name: "index_cuadre_cajas_on_approved_by_id"
    t.index ["closing_date"], name: "idx_cuadre_cajas_unique_active_closing_date", unique: true, where: "((status)::text <> 'cancelled'::text)"
    t.index ["prepared_by_id"], name: "index_cuadre_cajas_on_prepared_by_id"
    t.index ["rejected_by_id"], name: "index_cuadre_cajas_on_rejected_by_id"
    t.index ["reopened_by_id"], name: "index_cuadre_cajas_on_reopened_by_id"
    t.index ["submitted_by_id"], name: "index_cuadre_cajas_on_submitted_by_id"
    t.index ["user_id"], name: "index_cuadre_cajas_on_user_id"
  end

  create_table "cuentas_bancarias", force: :cascade do |t|
    t.bigint "banco_id", null: false
    t.bigint "tipo_cuenta_bancaria_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.bigint "cuenta_contable_prima_id"
    t.date "fecha_apertura"
    t.string "numero_cuenta"
    t.string "comentario"
    t.string "descripcion"
    t.boolean "is_nacional"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.float "balance_inicial_banco", default: 0.0
    t.float "balance_inicial_libro", default: 0.0
    t.date "fecha_primera_conciliacion"
    t.boolean "has_chequera", default: false
    t.index ["banco_id"], name: "index_cuentas_bancarias_on_banco_id"
    t.index ["cuenta_contable_id"], name: "index_cuentas_bancarias_on_cuenta_contable_id"
    t.index ["cuenta_contable_prima_id"], name: "index_cuentas_bancarias_on_cuenta_contable_prima_id"
    t.index ["divisa_id"], name: "index_cuentas_bancarias_on_divisa_id"
    t.index ["tipo_cuenta_bancaria_id"], name: "index_cuentas_bancarias_on_tipo_cuenta_bancaria_id"
  end

  create_table "cuentas_contables", force: :cascade do |t|
    t.bigint "grupo_cuenta_id", null: false
    t.string "descripcion"
    t.string "codigo"
    t.integer "nivel"
    t.string "origen"
    t.string "tipo"
    t.boolean "is_control"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "cuenta_control_id"
    t.boolean "is_auto_created", default: false
    t.index ["grupo_cuenta_id"], name: "index_cuentas_contables_on_grupo_cuenta_id"
  end

  create_table "cuentas_efectivo_configuradas", force: :cascade do |t|
    t.bigint "configuracion_flujo_efectivo_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.string "clasificacion", null: false
    t.boolean "restringida", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_flujo_efectivo_id", "cuenta_contable_id"], name: "idx_cuentas_efectivo_config_unicas", unique: true
    t.index ["configuracion_flujo_efectivo_id"], name: "idx_on_configuracion_flujo_efectivo_id_5b7dc8eb47"
    t.index ["cuenta_contable_id"], name: "index_cuentas_efectivo_configuradas_on_cuenta_contable_id"
    t.check_constraint "clasificacion::text = ANY (ARRAY['efectivo'::character varying, 'equivalente'::character varying]::text[])", name: "cuenta_efectivo_clasificacion_valida"
  end

  create_table "cuentas_nominales_cierre_anual", force: :cascade do |t|
    t.bigint "configuracion_cierre_anual_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_cierre_anual_id", "cuenta_contable_id"], name: "idx_cuentas_nominales_cierre_anual_unique", unique: true
    t.index ["configuracion_cierre_anual_id"], name: "idx_on_configuracion_cierre_anual_id_12d65c3cc3"
    t.index ["cuenta_contable_id"], name: "index_cuentas_nominales_cierre_anual_on_cuenta_contable_id"
  end

  create_table "declaraciones_fiscales", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "configuracion_fiscal_id", null: false
    t.integer "mes", null: false
    t.integer "version", null: false
    t.jsonb "snapshot", null: false
    t.string "huella", null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_declaraciones_fiscales_on_actor_id"
    t.index ["configuracion_fiscal_id"], name: "index_declaraciones_fiscales_on_configuracion_fiscal_id"
    t.index ["periodo_fiscal_id", "mes", "version"], name: "idx_declaracion_fiscal_version", unique: true
    t.index ["periodo_fiscal_id"], name: "index_declaraciones_fiscales_on_periodo_fiscal_id"
    t.check_constraint "mes >= 1 AND mes <= 12", name: "declaracion_fiscal_mes_valido"
  end

  create_table "depositos", force: :cascade do |t|
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "user_creador_id", null: false
    t.bigint "user_anulador_id"
    t.bigint "last_user_update_id"
    t.float "tasa"
    t.float "monto"
    t.float "monto_local"
    t.string "comentario"
    t.string "numero_referencia"
    t.date "fecha_equivalente"
    t.date "fecha_anulacion"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "tipo_origen"
    t.bigint "cuenta_contable_contrapartida_id"
    t.boolean "es_moneda_funcional_snapshot"
    t.string "divisa_codigo_snapshot"
    t.index ["cuenta_bancaria_id"], name: "index_depositos_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_contrapartida_id"], name: "index_depositos_on_cuenta_contable_contrapartida_id"
    t.index ["divisa_id"], name: "index_depositos_on_divisa_id"
    t.index ["last_user_update_id"], name: "index_depositos_on_last_user_update_id"
    t.index ["tipo_origen"], name: "index_depositos_on_tipo_origen"
    t.index ["user_anulador_id"], name: "index_depositos_on_user_anulador_id"
    t.index ["user_creador_id"], name: "index_depositos_on_user_creador_id"
    t.check_constraint "tipo_origen IS NULL OR (tipo_origen::text = ANY (ARRAY['traslado_caja'::character varying, 'cobro_vinculado'::character varying, 'otro'::character varying]::text[]))", name: "chk_depositos_tipo_origen"
    t.check_constraint "tipo_origen::text = 'otro'::text AND cuenta_contable_contrapartida_id IS NOT NULL OR tipo_origen::text IS DISTINCT FROM 'otro'::text AND cuenta_contable_contrapartida_id IS NULL", name: "chk_depositos_contrapartida_por_origen"
  end

  create_table "detalle_cheques", force: :cascade do |t|
    t.bigint "cheque_id", null: false
    t.string "comentario"
    t.float "tasa"
    t.float "monto"
    t.float "monto_local"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cheque_id"], name: "index_detalle_cheques_on_cheque_id"
  end

  create_table "detalle_conduces", force: :cascade do |t|
    t.bigint "cabecera_conduce_id"
    t.bigint "detalle_factura_id"
    t.bigint "articulo_id"
    t.float "cantidad"
    t.decimal "cantidad_en_unidades", precision: 30, scale: 12
    t.string "unidad"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "evento_salida_factura_adelantada"
    t.string "cogs_conduce_independiente_snapshot"
    t.boolean "contabilidad_habilitada_snapshot"
    t.index ["articulo_id"], name: "index_detalle_conduces_on_articulo_id"
    t.index ["cabecera_conduce_id"], name: "index_detalle_conduces_on_cabecera_conduce_id"
    t.index ["detalle_factura_id"], name: "index_detalle_conduces_on_detalle_factura_id"
  end

  create_table "detalle_facturas", force: :cascade do |t|
    t.string "itbis_tratamiento_snapshot"
    t.bigint "cabecera_factura_id"
    t.bigint "articulo_id"
    t.string "unidad"
    t.float "total"
    t.float "cantidad"
    t.decimal "cantidad_en_unidades", precision: 30, scale: 12
    t.float "itbis"
    t.float "precio"
    t.float "costo"
    t.decimal "retirado", precision: 30, scale: 12
    t.float "retirado_en_venta"
    t.float "descuento_valor"
    t.float "descuento_porciento"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "calcular_saco"
    t.integer "detalle_factura_nota"
    t.boolean "is_devuelto"
    t.boolean "is_defectuoso"
    t.string "codigo"
    t.boolean "calcular_itbis_snapshot"
    t.decimal "total_divisa_decimal", precision: 20, scale: 6
    t.decimal "itbis_divisa_decimal", precision: 20, scale: 6
    t.decimal "descuento_divisa_decimal", precision: 20, scale: 6
    t.decimal "total_funcional_decimal", precision: 20, scale: 6
    t.decimal "itbis_funcional_decimal", precision: 20, scale: 6
    t.decimal "descuento_funcional_decimal", precision: 20, scale: 6
    t.boolean "es_cargo_indirecto", default: false, null: false
    t.decimal "cargo_indirecto_asignado_divisa", precision: 20, scale: 6
    t.index ["articulo_id"], name: "index_detalle_facturas_on_articulo_id"
    t.index ["cabecera_factura_id"], name: "index_detalle_facturas_on_cabecera_factura_id"
    t.check_constraint "(total_divisa_decimal IS NULL OR total_divisa_decimal >= 0::numeric) AND (total_funcional_decimal IS NULL OR total_funcional_decimal >= 0::numeric)", name: "detalle_factura_snapshot_fx_consistente"
    t.check_constraint "cargo_indirecto_asignado_divisa IS NULL OR cargo_indirecto_asignado_divisa >= 0::numeric", name: "detalle_cargo_indirecto_no_negativo"
    t.check_constraint "itbis_tratamiento_snapshot IS NULL OR (itbis_tratamiento_snapshot::text = ANY (ARRAY['separar_credito_fiscal'::character varying::text, 'incluir_en_costo'::character varying::text]))", name: "detalle_factura_itbis_tratamiento_valido"
  end

  create_table "detalle_recibos", force: :cascade do |t|
    t.bigint "recibos_ingreso_id"
    t.bigint "cabecera_factura_id"
    t.float "balance_factura"
    t.float "balance_anterior_factura"
    t.boolean "pago_total"
    t.float "deposito"
    t.string "descripcion"
    t.boolean "pago_a_tiempo"
    t.boolean "is_ultimo"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.float "mora"
    t.bigint "apertura_auxiliar_documento_id"
    t.index ["apertura_auxiliar_documento_id"], name: "idx_recibo_ap_aux"
    t.index ["cabecera_factura_id"], name: "index_detalle_recibos_on_cabecera_factura_id"
    t.index ["recibos_ingreso_id"], name: "index_detalle_recibos_on_recibos_ingreso_id"
  end

  create_table "detalles_asientos_contables", force: :cascade do |t|
    t.bigint "cabeza_asiento_contable_id", null: false
    t.bigint "cuenta_contable_auxiliar_id", null: false
    t.bigint "cuenta_contable_control_id", null: false
    t.float "valor_debito"
    t.float "valor_credito"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "valor_debito_decimal", precision: 20, scale: 6
    t.decimal "valor_credito_decimal", precision: 20, scale: 6
    t.string "tercero_type"
    t.bigint "tercero_id"
    t.string "origen_type"
    t.bigint "origen_id"
    t.string "origen_detalle_type"
    t.bigint "origen_detalle_id"
    t.string "entidad_type"
    t.bigint "entidad_id"
    t.boolean "cuenta_comun", default: false, null: false
    t.string "forma_pago"
    t.string "rol_contable"
    t.index ["cabeza_asiento_contable_id"], name: "idx_det_as_cont_cabeza_asi_cont"
    t.index ["cuenta_contable_auxiliar_id"], name: "idx_det_as_cont_cuenta_cont_aux"
    t.index ["cuenta_contable_control_id"], name: "idx_det_as_cont_cuenta_cont_cont"
    t.index ["entidad_type", "entidad_id"], name: "idx_detalles_asientos_entidad"
    t.index ["origen_detalle_type", "origen_detalle_id"], name: "idx_detalles_asientos_origen_detalle"
    t.index ["origen_type", "origen_id"], name: "idx_detalles_asientos_origen"
    t.index ["tercero_type", "tercero_id"], name: "idx_detalles_asientos_tercero"
  end

  create_table "detalles_facturas_notas", force: :cascade do |t|
    t.bigint "factura_aplicada_id", null: false
    t.bigint "articulo_id", null: false
    t.bigint "detalle_factura_id", null: false
    t.string "unidad"
    t.float "cantidad"
    t.decimal "cantidad_en_unidades", precision: 30, scale: 12
    t.float "itbis"
    t.float "costo"
    t.float "precio"
    t.float "total"
    t.float "descuento"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.float "precio_real"
    t.float "itbis_real"
    t.float "descuento_real"
    t.bigint "tipo_factura_id"
    t.float "cantidad_origin"
    t.string "codigo"
    t.index ["articulo_id"], name: "index_detalles_facturas_notas_on_articulo_id"
    t.index ["detalle_factura_id"], name: "index_detalles_facturas_notas_on_detalle_factura_id"
    t.index ["factura_aplicada_id"], name: "index_detalles_facturas_notas_on_factura_aplicada_id"
    t.index ["tipo_factura_id"], name: "index_detalles_facturas_notas_on_tipo_factura_id"
  end

  create_table "detalles_notas_credito_compras", force: :cascade do |t|
    t.bigint "nota_credito_compra_id", null: false
    t.bigint "detalle_factura_id", null: false
    t.bigint "movimiento_inventario_valorizado_id"
    t.string "naturaleza", limit: 24, null: false
    t.string "codigo_origen_snapshot", limit: 100
    t.string "descripcion_origen_snapshot", limit: 500, null: false
    t.string "unidad_origen_snapshot", limit: 100, null: false
    t.decimal "cantidad_documento", precision: 30, scale: 12
    t.decimal "cantidad_base", precision: 30, scale: 12
    t.decimal "cantidad_origen_snapshot", precision: 30, scale: 12, null: false
    t.decimal "cantidad_base_origen_snapshot", precision: 30, scale: 12, null: false
    t.decimal "importe_base_origen_snapshot", precision: 20, scale: 6, null: false
    t.decimal "importe_descuento_origen_snapshot", precision: 20, scale: 6, null: false
    t.decimal "importe_itbis_origen_snapshot", precision: 20, scale: 6, null: false
    t.decimal "importe_total_origen_snapshot", precision: 20, scale: 6, null: false
    t.decimal "importe_total_funcional_origen_snapshot", precision: 20, scale: 6, null: false
    t.decimal "importe_itbis_funcional_origen_snapshot", precision: 20, scale: 6, null: false
    t.decimal "importe_descuento_funcional_origen_snapshot", precision: 20, scale: 6, null: false
    t.boolean "calcular_itbis_snapshot"
    t.decimal "importe_base", precision: 20, scale: 6, null: false
    t.decimal "importe_descuento", precision: 20, scale: 6, null: false
    t.decimal "importe_itbis", precision: 20, scale: 6, null: false
    t.decimal "importe_otros", precision: 20, scale: 6, null: false
    t.decimal "importe_total", precision: 20, scale: 6, null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.decimal "tasa_factura_snapshot", precision: 20, scale: 10, null: false
    t.decimal "cantidad_wac_origen_snapshot", precision: 30, scale: 12
    t.decimal "costo_unitario_wac_funcional_snapshot", precision: 20, scale: 10
    t.decimal "valor_wac_funcional_snapshot", precision: 20, scale: 6
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "movimiento_wac_devolucion_id"
    t.decimal "cargo_indirecto_origen_divisa_snapshot", precision: 20, scale: 6
    t.check_constraint "cargo_indirecto_origen_divisa_snapshot IS NULL OR cargo_indirecto_origen_divisa_snapshot >= 0::numeric", name: "chk_nota_compra_cargo_origen_no_negativo"
    t.index ["detalle_factura_id"], name: "idx_det_ncc_factura_linea"
    t.index ["movimiento_inventario_valorizado_id"], name: "idx_det_ncc_wac_fuente"
    t.index ["movimiento_wac_devolucion_id"], name: "idx_det_ncc_wac_devolucion_unico", unique: true
    t.index ["nota_credito_compra_id", "detalle_factura_id"], name: "idx_det_ncc_nota_linea_unica", unique: true
    t.index ["nota_credito_compra_id"], name: "idx_det_ncc_nota"
    t.check_constraint "(naturaleza::text = ANY (ARRAY['devolucion_fisica'::character varying, 'ajuste_no_fisico'::character varying]::text[])) AND importe_base > 0::numeric AND importe_descuento >= 0::numeric AND importe_itbis >= 0::numeric AND importe_otros >= 0::numeric AND importe_total > 0::numeric AND importe_descuento <= importe_base AND importe_total = (importe_base - importe_descuento + importe_itbis + importe_otros) AND (naturaleza::text = 'devolucion_fisica'::text AND cantidad_documento > 0::numeric AND cantidad_base > 0::numeric OR naturaleza::text = 'ajuste_no_fisico'::text AND cantidad_documento IS NULL AND cantidad_base IS NULL) AND cantidad_origen_snapshot > 0::numeric AND cantidad_base_origen_snapshot > 0::numeric AND importe_base_origen_snapshot > 0::numeric AND importe_descuento_origen_snapshot >= 0::numeric AND importe_itbis_origen_snapshot >= 0::numeric AND importe_total_origen_snapshot > 0::numeric AND importe_total_funcional_origen_snapshot > 0::numeric AND importe_itbis_funcional_origen_snapshot >= 0::numeric AND importe_descuento_funcional_origen_snapshot >= 0::numeric AND tasa_factura_snapshot > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0", name: "detalle_ncc_snapshot_valido"
  end

  create_table "detalles_periodos_fiscales", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.boolean "enero"
    t.boolean "febrero"
    t.boolean "marzo"
    t.boolean "abril"
    t.boolean "mayo"
    t.boolean "junio"
    t.boolean "julio"
    t.boolean "agosto"
    t.boolean "septiembre"
    t.boolean "octubre"
    t.boolean "noviembre"
    t.boolean "diciembre"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["periodo_fiscal_id"], name: "index_detalles_periodos_fiscales_on_periodo_fiscal_id", unique: true
  end

  create_table "detalles_produccion", force: :cascade do |t|
    t.bigint "produccion_id"
    t.bigint "articulo_id"
    t.float "cantidad"
    t.float "cantidad_en_unidades"
    t.string "medida"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.decimal "costo_conversion_funcional", precision: 24, scale: 8
    t.string "tratamiento_desperdicio", limit: 20
    t.index ["articulo_id"], name: "index_detalles_produccion_on_articulo_id"
    t.index ["produccion_id"], name: "index_detalles_produccion_on_produccion_id"
  end

  create_table "detalles_produccion_ingredientes", force: :cascade do |t|
    t.bigint "detalle_produccion_id", null: false
    t.bigint "articulo_id", null: false
    t.decimal "cantidad_en_unidades", precision: 20, scale: 6, null: false
    t.string "medida", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "cantidad_desperdicio", precision: 20, scale: 6
    t.decimal "valor_desperdicio_funcional", precision: 24, scale: 8
    t.index ["articulo_id"], name: "index_detalles_produccion_ingredientes_on_articulo_id"
    t.index ["detalle_produccion_id"], name: "idx_det_prod_ing_detalle"
  end

  create_table "devoluciones_anticipos_contables", force: :cascade do |t|
    t.bigint "anticipo_contable_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "monto", precision: 18, scale: 2, null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["anticipo_contable_id"], name: "index_devoluciones_anticipos_contables_on_anticipo_contable_id"
    t.index ["request_key"], name: "idx_devolucion_anticipo_request", unique: true
    t.index ["usuario_id"], name: "index_devoluciones_anticipos_contables_on_usuario_id"
    t.check_constraint "monto > 0::numeric", name: "chk_devolucion_anticipo_monto"
  end

  create_table "dgii_send_job_attempts", force: :cascade do |t|
    t.bigint "dgii_send_job_id", null: false
    t.integer "attempt_number", null: false
    t.string "stage", null: false
    t.string "status", default: "in_progress", null: false
    t.string "fiscal_status"
    t.string "track_id"
    t.string "request_id"
    t.string "error_code"
    t.text "error_message"
    t.datetime "started_at", null: false
    t.datetime "transmission_started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dgii_send_job_id", "attempt_number"], name: "index_dgii_send_job_attempts_unique_number", unique: true
    t.index ["dgii_send_job_id"], name: "index_dgii_send_job_attempts_on_dgii_send_job_id"
    t.index ["track_id"], name: "index_dgii_send_job_attempts_on_track_id"
  end

  create_table "dgii_send_jobs", force: :cascade do |t|
    t.string "document_type", null: false
    t.bigint "document_id", null: false
    t.string "encf"
    t.jsonb "payload", default: {}, null: false
    t.jsonb "prepared_payload", default: {}, null: false
    t.string "status", default: "queued", null: false
    t.string "stage", default: "preparing", null: false
    t.string "fiscal_status"
    t.string "sequence_status", default: "reserved", null: false
    t.string "customer_delivery_status", default: "pending", null: false
    t.datetime "customer_delivery_started_at"
    t.datetime "customer_delivery_completed_at"
    t.text "signed_xml_ciphertext"
    t.text "signed_extended_xml_ciphertext"
    t.string "signed_xml_sha256"
    t.string "track_id"
    t.jsonb "track_ids", default: [], null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "next_attempt_at"
    t.datetime "lease_expires_at"
    t.string "lease_token"
    t.string "last_error_code"
    t.text "last_error_message"
    t.datetime "last_attempt_at"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "reconciliation_attempts", default: 0, null: false
    t.string "drive_archive_status", default: "not_required", null: false
    t.integer "drive_archive_attempts", default: 0, null: false
    t.datetime "drive_archive_next_attempt_at"
    t.datetime "drive_archive_started_at"
    t.datetime "drive_archive_completed_at"
    t.text "drive_archive_last_error"
    t.index ["document_type", "document_id"], name: "index_dgii_send_jobs_on_document_type_and_document_id", unique: true
    t.index ["drive_archive_status", "drive_archive_next_attempt_at", "id"], name: "index_dgii_send_jobs_for_drive_archive"
    t.index ["encf"], name: "index_dgii_send_jobs_unique_encf", unique: true, where: "(encf IS NOT NULL)"
    t.index ["lease_expires_at"], name: "index_dgii_send_jobs_on_lease_expires_at"
    t.index ["status", "next_attempt_at", "created_at"], name: "index_dgii_send_jobs_for_worker"
    t.index ["track_id"], name: "index_dgii_send_jobs_on_track_id"
    t.check_constraint "sequence_status::text = ANY (ARRAY['reserved'::character varying, 'unused'::character varying, 'used'::character varying, 'unknown'::character varying]::text[])", name: "dgii_send_jobs_sequence_status_check"
    t.check_constraint "status::text = ANY (ARRAY['queued'::character varying, 'sending'::character varying, 'sent_pending_validation'::character varying, 'accepted'::character varying, 'accepted_conditional'::character varying, 'rejected'::character varying, 'unknown'::character varying, 'needs_review'::character varying]::text[])", name: "dgii_send_jobs_status_check"
  end

  create_table "dgii_worker_controls", force: :cascade do |t|
    t.boolean "paused", default: false, null: false
    t.string "pause_reason"
    t.datetime "heartbeat_at"
    t.integer "circuit_failures", default: 0, null: false
    t.datetime "circuit_failure_since"
    t.datetime "circuit_open_until"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "dgii_service_status_snapshot"
    t.boolean "dgii_contingency_mode", default: false, null: false
    t.datetime "dgii_queue_drained_at"
  end

  create_table "diferencias_cuadre_caja", force: :cascade do |t|
    t.bigint "cuadre_caja_id", null: false
    t.bigint "usuario_id", null: false
    t.bigint "cuenta_contable_caja_id", null: false
    t.bigint "diferencia_original_id"
    t.integer "revision", null: false
    t.string "clase", null: false
    t.decimal "diferencia", precision: 18, scale: 2, null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo"
    t.jsonb "evidencia", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuadre_caja_id", "revision", "clase"], name: "idx_dif_caja_revision", unique: true
    t.index ["cuadre_caja_id"], name: "index_diferencias_cuadre_caja_on_cuadre_caja_id"
    t.index ["cuenta_contable_caja_id"], name: "idx_dif_caja_cuenta"
    t.index ["diferencia_original_id"], name: "idx_dif_caja_reversa", unique: true
    t.index ["usuario_id"], name: "index_diferencias_cuadre_caja_on_usuario_id"
    t.check_constraint "revision > 0 AND diferencia <> 0::numeric AND (clase::text = 'aprobacion'::text AND diferencia_original_id IS NULL OR clase::text = 'reversa'::text AND diferencia_original_id IS NOT NULL AND motivo IS NOT NULL AND length(TRIM(BOTH FROM motivo)) > 0)", name: "chk_dif_caja_clase"
  end

  create_table "disposiciones_notas_credito_compras", force: :cascade do |t|
    t.bigint "nota_credito_compra_id", null: false
    t.bigint "user_id", null: false
    t.string "request_key", limit: 128, null: false
    t.string "request_fingerprint", limit: 64, null: false
    t.date "fecha_disposicion", null: false
    t.text "motivo", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["nota_credito_compra_id"], name: "idx_disposiciones_ncc_nota_unica", unique: true
    t.index ["nota_credito_compra_id"], name: "idx_on_nota_credito_compra_id_4e54e3712b"
    t.index ["request_key"], name: "idx_disposiciones_ncc_request_key", unique: true
    t.index ["user_id"], name: "index_disposiciones_notas_credito_compras_on_user_id"
    t.check_constraint "length(TRIM(BOTH FROM motivo)) > 0 AND length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) = 64", name: "disposicion_ncc_auditoria_valida"
  end

  create_table "distribuciones_tenders_aplicaciones_divisas", force: :cascade do |t|
    t.bigint "recibos_ingreso_id", null: false
    t.bigint "tender_recibo_divisa_id", null: false
    t.bigint "aplicacion_recibo_divisa_id", null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.decimal "importe_tender_divisa", precision: 20, scale: 6, null: false
    t.decimal "importe_aplicado_divisa", precision: 20, scale: 6, null: false
    t.decimal "importe_funcional_recibido", precision: 20, scale: 6, null: false
    t.decimal "importe_funcional_liberado", precision: 20, scale: 6, null: false
    t.string "idempotency_key", limit: 220, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["aplicacion_recibo_divisa_id"], name: "idx_on_aplicacion_recibo_divisa_id_b370aa6865"
    t.index ["idempotency_key"], name: "idx_distribucion_tender_aplicacion_idempotencia", unique: true
    t.index ["recibos_ingreso_id"], name: "idx_distribucion_tender_aplicacion_recibo"
    t.index ["recibos_ingreso_id"], name: "idx_on_recibos_ingreso_id_b5986d0584"
    t.index ["tender_recibo_divisa_id", "aplicacion_recibo_divisa_id"], name: "idx_distribucion_tender_aplicacion_unica", unique: true
    t.index ["tender_recibo_divisa_id"], name: "idx_on_tender_recibo_divisa_id_d788eb212d"
    t.check_constraint "importe_tender_divisa > 0::numeric AND importe_aplicado_divisa > 0::numeric AND importe_funcional_recibido > 0::numeric AND importe_funcional_liberado > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND importe_tender_divisa = importe_aplicado_divisa", name: "distribucion_tender_aplicacion_divisa_valida"
  end

  create_table "divisas", force: :cascade do |t|
    t.string "nombre"
    t.string "simbolo"
    t.boolean "is_principal"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.float "current_tasa", default: 1.0
    t.boolean "predeterminado", default: false
    t.string "code"
    t.index ["code"], name: "index_divisas_on_code"
  end

  create_table "document_references", force: :cascade do |t|
    t.string "document_origin_type", null: false
    t.bigint "document_origin_id", null: false
    t.string "document_referenced_type", null: false
    t.bigint "document_referenced_id", null: false
    t.datetime "referenced_at"
    t.bigint "referenced_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["document_origin_type", "document_origin_id"], name: "index_document_references_on_document_origin"
    t.index ["document_referenced_type", "document_referenced_id"], name: "index_document_references_on_document_referenced"
    t.index ["referenced_by_id"], name: "index_document_references_on_referenced_by_id"
  end

  create_table "documentos_de_identidad", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "cliente_id"
    t.bigint "suplidor_id"
    t.string "descripcion"
    t.string "documento"
    t.boolean "principal"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "origen_type"
    t.bigint "origen_id"
    t.index "immutable_unaccent((documento)::text) gin_trgm_ops", name: "index_documentos_identidad_on_unaccent_documento_trgm", using: :gin
    t.index ["cliente_id"], name: "index_documentos_de_identidad_on_cliente_id"
    t.index ["origen_type", "origen_id"], name: "index_documentos_de_identidad_on_origen_type_and_origen_id"
    t.index ["suplidor_id"], name: "index_documentos_de_identidad_on_suplidor_id"
    t.index ["user_id"], name: "index_documentos_de_identidad_on_user_id"
  end

  create_table "ecf_receptions", force: :cascade do |t|
    t.bigint "suplidor_id"
    t.string "eNCF"
    t.string "rnc_emisor"
    t.string "rnc_comprador"
    t.float "monto_total"
    t.boolean "approved"
    t.string "fecha_emision"
    t.string "xml_file_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["suplidor_id"], name: "index_ecf_receptions_on_suplidor_id"
  end

  create_table "entidad_cuentas_contables", force: :cascade do |t|
    t.string "origen_entidad_type", null: false
    t.bigint "origen_entidad_id", null: false
    t.string "key"
    t.string "tipo_agrupacion_contable"
    t.bigint "cuenta_contable_id"
    t.string "origen_categoria_type"
    t.bigint "origen_categoria_id"
    t.bigint "configuracion_entidad_cuenta_id", null: false
    t.boolean "is_comun", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_entidad_cuenta_id"], name: "idx_ent_cuenta_cont_config_ent"
    t.index ["cuenta_contable_id"], name: "index_entidad_cuentas_contables_on_cuenta_contable_id"
    t.index ["origen_categoria_type", "origen_categoria_id"], name: "index_entidad_cuentas_contables_on_origen_categoria"
    t.index ["origen_entidad_type", "origen_entidad_id"], name: "index_entidad_cuentas_contables_on_origen_entidad"
  end

  create_table "eventos_clasificacion_manual_flujo_efectivo", force: :cascade do |t|
    t.bigint "detalle_asiento_contable_id"
    t.bigint "detalle_id_snapshot", null: false
    t.bigint "cabeza_asiento_id_snapshot", null: false
    t.bigint "regla_flujo_efectivo_id"
    t.bigint "usuario_id", null: false
    t.string "accion", limit: 30, null: false
    t.date "fecha_equivalente_snapshot", null: false
    t.bigint "cuenta_contable_id_snapshot", null: false
    t.decimal "valor_debito_snapshot", precision: 20, scale: 6
    t.decimal "valor_credito_snapshot", precision: 20, scale: 6
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["detalle_asiento_contable_id"], name: "idx_eventos_clasificacion_manual_efe_detalle_fk"
    t.index ["detalle_asiento_contable_id"], name: "idx_on_detalle_asiento_contable_id_29a888eee0"
    t.index ["detalle_id_snapshot", "id"], name: "idx_eventos_clasificacion_manual_efe_detalle"
    t.index ["regla_flujo_efectivo_id"], name: "idx_on_regla_flujo_efectivo_id_9c6ef09274"
    t.index ["usuario_id"], name: "idx_on_usuario_id_fe9374e497"
    t.check_constraint "(accion::text = ANY (ARRAY['asignada'::character varying, 'reclasificada'::character varying, 'retirada'::character varying, 'eliminada'::character varying]::text[])) AND ((accion::text <> ALL (ARRAY['asignada'::character varying, 'reclasificada'::character varying]::text[])) OR regla_flujo_efectivo_id IS NOT NULL)", name: "evento_clasificacion_manual_efe_valido"
  end

  create_table "evidencias_fiscales", force: :cascade do |t|
    t.string "documento_type", null: false
    t.bigint "documento_id", null: false
    t.integer "version", null: false
    t.string "formato", null: false
    t.jsonb "datos", null: false
    t.jsonb "detalle_itbis_ids", default: [], null: false
    t.string "motivo_exclusion"
    t.jsonb "documento_snapshot", null: false
    t.string "huella_documento", null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_evidencias_fiscales_on_actor_id"
    t.index ["documento_type", "documento_id", "version"], name: "idx_evidencia_fiscal_documento_version", unique: true
  end

  create_table "evidencias_moneda_detalles_asientos", force: :cascade do |t|
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "linea_plantilla_asiento_automatico_id"
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.string "divisa_codigo_snapshot", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.date "fecha_tasa", null: false
    t.boolean "es_moneda_funcional_snapshot", null: false
    t.string "fuente_tasa", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "ajuste_redondeo_funcional", precision: 20, scale: 6, default: "0.0", null: false
    t.index ["detalle_asiento_contable_id"], name: "idx_evidencia_moneda_detalle_unica", unique: true
    t.index ["detalle_asiento_contable_id"], name: "idx_on_detalle_asiento_contable_id_06062480df"
    t.index ["divisa_id"], name: "index_evidencias_moneda_detalles_asientos_on_divisa_id"
    t.index ["linea_plantilla_asiento_automatico_id"], name: "idx_on_linea_plantilla_asiento_automatico_id_247d738dd9"
    t.index ["tasa_cambio_id"], name: "index_evidencias_moneda_detalles_asientos_on_tasa_cambio_id"
    t.check_constraint "fuente_tasa::text = 'tasa_documento'::text OR ajuste_redondeo_funcional = 0::numeric", name: "evidencia_moneda_ajuste_documental"
    t.check_constraint "importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND (es_moneda_funcional_snapshot = ANY (ARRAY[true, false])) AND (fuente_tasa::text = ANY (ARRAY['snapshot_operativo'::character varying, 'tasa_documento'::character varying, 'manual'::character varying, 'reversa'::character varying, 'apertura'::character varying, 'recibo_fx'::character varying, 'valor_en_libros'::character varying, 'pago_suplidor_fx'::character varying, 'deposito_fx'::character varying]::text[])) AND (fuente_tasa::text = 'manual'::text AND linea_plantilla_asiento_automatico_id IS NULL OR fuente_tasa::text <> 'manual'::text AND linea_plantilla_asiento_automatico_id IS NOT NULL)", name: "evidencia_moneda_snapshot_valida"
  end

  create_table "evidencias_ultimo_costo", force: :cascade do |t|
    t.bigint "politica_ultimo_costo_id", null: false
    t.bigint "faltante_inventario_valorizado_id", null: false
    t.bigint "movimiento_fuente_id", null: false
    t.bigint "asignacion_regularizacion_faltante_id"
    t.bigint "asignacion_faltante_nota_credito_id"
    t.bigint "reversa_de_id"
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "actor_id", null: false
    t.string "tipo", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_snapshot", precision: 40, scale: 27, null: false
    t.decimal "provisional_snapshot", precision: 24, scale: 6, null: false
    t.decimal "real_snapshot", precision: 24, scale: 6, null: false
    t.jsonb "fuente_snapshot", null: false
    t.string "request_key", null: false
    t.string "fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_evidencias_ultimo_costo_on_actor_id"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_evidencia_ultimo_costo_nota"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_ultimo_costo_nota_unica", unique: true, where: "((tipo)::text = 'nota_pendiente'::text)"
    t.index ["asignacion_regularizacion_faltante_id"], name: "idx_evidencia_ultimo_costo_regularizacion"
    t.index ["asignacion_regularizacion_faltante_id"], name: "idx_ultimo_costo_regularizacion_unica", unique: true, where: "((tipo)::text = 'regularizacion'::text)"
    t.index ["contabilizacion_automatica_id"], name: "index_evidencias_ultimo_costo_on_contabilizacion_automatica_id", unique: true
    t.index ["faltante_inventario_valorizado_id"], name: "idx_evidencia_ultimo_costo_faltante"
    t.index ["faltante_inventario_valorizado_id"], name: "idx_ultimo_costo_provisional_unico", unique: true, where: "((tipo)::text = 'provisional'::text)"
    t.index ["movimiento_fuente_id"], name: "idx_evidencia_ultimo_costo_fuente"
    t.index ["politica_ultimo_costo_id"], name: "index_evidencias_ultimo_costo_on_politica_ultimo_costo_id"
    t.index ["request_key"], name: "index_evidencias_ultimo_costo_on_request_key", unique: true
    t.index ["reversa_de_id"], name: "index_evidencias_ultimo_costo_on_reversa_de_id", unique: true
    t.check_constraint "cantidad_base > 0::numeric AND costo_unitario_snapshot > 0::numeric AND provisional_snapshot > 0::numeric AND real_snapshot >= 0::numeric", name: "ultimo_costo_importes_validos"
    t.check_constraint "tipo::text = 'provisional'::text AND asignacion_regularizacion_faltante_id IS NULL AND asignacion_faltante_nota_credito_id IS NULL AND reversa_de_id IS NULL AND real_snapshot = 0::numeric OR tipo::text = 'regularizacion'::text AND asignacion_regularizacion_faltante_id IS NOT NULL AND asignacion_faltante_nota_credito_id IS NULL AND reversa_de_id IS NULL AND real_snapshot > 0::numeric OR tipo::text = 'nota_pendiente'::text AND asignacion_regularizacion_faltante_id IS NULL AND asignacion_faltante_nota_credito_id IS NOT NULL AND reversa_de_id IS NULL AND real_snapshot = 0::numeric OR tipo::text = 'reversa'::text AND asignacion_regularizacion_faltante_id IS NULL AND asignacion_faltante_nota_credito_id IS NULL AND reversa_de_id IS NOT NULL", name: "ultimo_costo_vinculos_validos"
  end

  create_table "facturas_aplicadas", force: :cascade do |t|
    t.bigint "nota_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.float "total"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "tipo_factura_id"
    t.index ["cabecera_factura_id"], name: "index_facturas_aplicadas_on_cabecera_factura_id"
    t.index ["nota_id"], name: "index_facturas_aplicadas_on_nota_id"
    t.index ["tipo_factura_id"], name: "index_facturas_aplicadas_on_tipo_factura_id"
  end

  create_table "faltantes_inventario_valorizados", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.bigint "movimiento_fisico_id", null: false
    t.bigint "reversa_de_id"
    t.bigint "user_id", null: false
    t.string "origen_type", null: false
    t.bigint "origen_id", null: false
    t.string "origen_detalle_type", null: false
    t.bigint "origen_detalle_id", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "cantidad_solicitada_base", precision: 30, scale: 12, null: false
    t.decimal "cantidad_cubierta_fisica_base", precision: 30, scale: 12, null: false
    t.decimal "cantidad_faltante_base", precision: 30, scale: 12, null: false
    t.string "politica_snapshot", null: false
    t.string "orden_regularizacion_snapshot", null: false
    t.string "tratamiento_cierre_snapshot", null: false
    t.string "tipo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "movimiento_wac_id"
    t.decimal "cantidad_wac_cubierta_base", precision: 30, scale: 12
    t.boolean "contabilidad_habilitada_snapshot"
    t.bigint "cuenta_contable_costo_ventas_id"
    t.bigint "cuenta_contable_costo_ventas_control_id"
    t.bigint "entidad_cuenta_contable_costo_ventas_id"
    t.bigint "configuracion_entidad_cuenta_costo_ventas_id"
    t.bigint "plantilla_costo_ventas_id"
    t.bigint "linea_plantilla_costo_ventas_id"
    t.string "agrupacion_costo_ventas_snapshot"
    t.boolean "cuenta_comun_costo_ventas_snapshot"
    t.string "cuenta_costo_ventas_origen_type_snapshot"
    t.bigint "cuenta_costo_ventas_origen_id_snapshot"
    t.string "cuenta_costo_ventas_categoria_type_snapshot"
    t.bigint "cuenta_costo_ventas_categoria_id_snapshot"
    t.string "configuracion_entidad_cuenta_key_snapshot"
    t.string "plantilla_costo_ventas_key_snapshot"
    t.integer "plantilla_costo_ventas_version_snapshot"
    t.index ["articulo_id", "fecha_efectiva", "id"], name: "idx_faltantes_inv_val_art_fecha"
    t.index ["articulo_id"], name: "index_faltantes_inventario_valorizados_on_articulo_id"
    t.index ["configuracion_entidad_cuenta_costo_ventas_id"], name: "idx_on_configuracion_entidad_cuenta_costo_ventas_id_549ddb0ba4"
    t.index ["cuenta_contable_costo_ventas_control_id"], name: "idx_on_cuenta_contable_costo_ventas_control_id_d25dae8e55"
    t.index ["cuenta_contable_costo_ventas_id"], name: "idx_on_cuenta_contable_costo_ventas_id_08e161ab1d"
    t.index ["entidad_cuenta_contable_costo_ventas_id"], name: "idx_on_entidad_cuenta_contable_costo_ventas_id_ff73e9bef9"
    t.index ["linea_plantilla_costo_ventas_id"], name: "idx_on_linea_plantilla_costo_ventas_id_c54e96bba9"
    t.index ["movimiento_fisico_id"], name: "idx_faltante_inv_movimiento_unico", unique: true, where: "((tipo)::text = 'faltante'::text)"
    t.index ["movimiento_fisico_id"], name: "index_faltantes_inventario_valorizados_on_movimiento_fisico_id"
    t.index ["movimiento_wac_id"], name: "idx_faltante_inv_wac_unico", unique: true, where: "(movimiento_wac_id IS NOT NULL)"
    t.index ["movimiento_wac_id"], name: "index_faltantes_inventario_valorizados_on_movimiento_wac_id"
    t.index ["origen_detalle_type", "origen_detalle_id"], name: "index_faltantes_inventario_valorizados_on_origen_detalle"
    t.index ["origen_type", "origen_id"], name: "index_faltantes_inventario_valorizados_on_origen"
    t.index ["plantilla_costo_ventas_id"], name: "idx_on_plantilla_costo_ventas_id_66ffb3a65e"
    t.index ["request_key"], name: "idx_faltantes_inv_val_request_key", unique: true
    t.index ["reversa_de_id"], name: "index_faltantes_inventario_valorizados_on_reversa_de_id"
    t.index ["user_id"], name: "index_faltantes_inventario_valorizados_on_user_id"
    t.check_constraint "contabilidad_habilitada_snapshot = false AND cuenta_contable_costo_ventas_id IS NULL AND cuenta_contable_costo_ventas_control_id IS NULL AND entidad_cuenta_contable_costo_ventas_id IS NULL AND configuracion_entidad_cuenta_costo_ventas_id IS NULL AND plantilla_costo_ventas_id IS NULL AND linea_plantilla_costo_ventas_id IS NULL AND agrupacion_costo_ventas_snapshot IS NULL AND cuenta_comun_costo_ventas_snapshot IS NULL AND cuenta_costo_ventas_origen_type_snapshot IS NULL AND cuenta_costo_ventas_origen_id_snapshot IS NULL AND cuenta_costo_ventas_categoria_type_snapshot IS NULL AND cuenta_costo_ventas_categoria_id_snapshot IS NULL AND configuracion_entidad_cuenta_key_snapshot IS NULL AND plantilla_costo_ventas_key_snapshot IS NULL AND plantilla_costo_ventas_version_snapshot IS NULL OR contabilidad_habilitada_snapshot = true AND cuenta_contable_costo_ventas_id IS NOT NULL AND cuenta_contable_costo_ventas_control_id IS NOT NULL AND entidad_cuenta_contable_costo_ventas_id IS NOT NULL AND configuracion_entidad_cuenta_costo_ventas_id IS NOT NULL AND plantilla_costo_ventas_id IS NOT NULL AND linea_plantilla_costo_ventas_id IS NOT NULL AND (agrupacion_costo_ventas_snapshot::text = ANY (ARRAY['individual'::character varying, 'categoria'::character varying, 'sub_categoria'::character varying]::text[])) AND cuenta_comun_costo_ventas_snapshot IS NOT NULL AND cuenta_costo_ventas_origen_type_snapshot::text = 'Articulo'::text AND cuenta_costo_ventas_origen_id_snapshot = articulo_id AND configuracion_entidad_cuenta_key_snapshot::text = 'costo_ventas'::text AND plantilla_costo_ventas_key_snapshot::text = 'factura_venta_costo_ventas'::text AND plantilla_costo_ventas_version_snapshot > 0 AND (agrupacion_costo_ventas_snapshot::text = 'individual'::text AND cuenta_costo_ventas_categoria_type_snapshot IS NULL AND cuenta_costo_ventas_categoria_id_snapshot IS NULL OR (agrupacion_costo_ventas_snapshot::text = ANY (ARRAY['categoria'::character varying, 'sub_categoria'::character varying]::text[])) AND cuenta_costo_ventas_categoria_type_snapshot IS NOT NULL AND cuenta_costo_ventas_categoria_id_snapshot IS NOT NULL AND (agrupacion_costo_ventas_snapshot::text = 'categoria'::text AND cuenta_costo_ventas_categoria_type_snapshot::text = 'TipoArticulo'::text OR agrupacion_costo_ventas_snapshot::text = 'sub_categoria'::text AND cuenta_costo_ventas_categoria_type_snapshot::text = 'SubTipoArticulo'::text))", name: "faltante_cogs_account_snapshot_consistente"
    t.check_constraint "orden_regularizacion_snapshot::text = ANY (ARRAY['mas_antiguo_primero'::character varying, 'mas_reciente_primero'::character varying]::text[])", name: "faltante_inventario_orden_snapshot_valido"
    t.check_constraint "politica_snapshot::text = ANY (ARRAY['permitir_costo_provisional_cero'::character varying, 'permitir_con_ultimo_costo'::character varying]::text[])", name: "faltante_inventario_politica_snapshot_valida"
    t.check_constraint "tipo::text = 'faltante'::text AND reversa_de_id IS NULL AND cantidad_solicitada_base > 0::numeric AND cantidad_cubierta_fisica_base >= 0::numeric AND cantidad_faltante_base > 0::numeric AND cantidad_cubierta_fisica_base < cantidad_solicitada_base AND (cantidad_wac_cubierta_base IS NULL AND movimiento_wac_id IS NULL AND cantidad_faltante_base = (cantidad_solicitada_base - cantidad_cubierta_fisica_base) OR cantidad_wac_cubierta_base >= 0::numeric AND cantidad_wac_cubierta_base = cantidad_cubierta_fisica_base AND cantidad_wac_cubierta_base < cantidad_solicitada_base AND cantidad_faltante_base = (cantidad_solicitada_base - cantidad_wac_cubierta_base) AND (cantidad_wac_cubierta_base = 0::numeric AND movimiento_wac_id IS NULL OR cantidad_wac_cubierta_base > 0::numeric AND movimiento_wac_id IS NOT NULL)) OR tipo::text = 'reversa'::text AND reversa_de_id IS NOT NULL AND cantidad_solicitada_base = 0::numeric AND cantidad_cubierta_fisica_base = 0::numeric AND cantidad_faltante_base > 0::numeric AND cantidad_wac_cubierta_base IS NULL", name: "faltante_inventario_cantidades_validas"
    t.check_constraint "tipo::text = ANY (ARRAY['faltante'::character varying, 'reversa'::character varying]::text[])", name: "faltante_inventario_tipo_valido"
    t.check_constraint "tratamiento_cierre_snapshot::text = ANY (ARRAY['bloquear_cierre_con_faltantes'::character varying, 'arrastrar_faltantes_abiertos'::character varying]::text[])", name: "faltante_inventario_cierre_snapshot_valido"
  end

  create_table "formulas_productos_terminados", force: :cascade do |t|
    t.bigint "articulo_id"
    t.float "cantidad"
    t.float "costo"
    t.float "precio"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "medida"
    t.bigint "articulo_combo_id"
    t.index ["articulo_id"], name: "index_formulas_productos_terminados_on_articulo_id"
  end

  create_table "fuentes_asiento_inventario_compras", force: :cascade do |t|
    t.bigint "movimiento_inventario_valorizado_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "detalle_factura_id", null: false
    t.bigint "articulo_id", null: false
    t.bigint "cuenta_contable_auxiliar_id", null: false
    t.bigint "cuenta_contable_control_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.string "divisa_codigo_snapshot", null: false
    t.decimal "tasa_aplicada_snapshot", precision: 20, scale: 10, null: false
    t.date "tasa_fecha_aplicada_snapshot", null: false
    t.string "itbis_recuperable_snapshot"
    t.decimal "itbis_moneda_factura_snapshot", precision: 20, scale: 6, null: false
    t.boolean "itbis_incluido_en_costo_snapshot", null: false
    t.integer "configuracion_costeo_revision_snapshot", null: false
    t.decimal "valor_wac_snapshot", precision: 24, scale: 8, null: false
    t.decimal "valor_funcional_contable_snapshot", precision: 20, scale: 6, null: false
    t.date "fecha_efectiva", null: false
    t.string "plantilla_key", null: false
    t.integer "plantilla_version", null: false
    t.integer "revision", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["articulo_id"], name: "index_fuentes_asiento_inventario_compras_on_articulo_id"
    t.index ["cabecera_factura_id", "detalle_factura_id"], name: "idx_fuentes_asiento_inv_compra_detalle_unico", unique: true
    t.index ["cabecera_factura_id"], name: "idx_on_cabecera_factura_id_e64ba7a79e"
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_3e3a5bccf4"
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_e6e77be76b"
    t.index ["cuenta_contable_auxiliar_id"], name: "idx_on_cuenta_contable_auxiliar_id_7488726e57"
    t.index ["cuenta_contable_control_id"], name: "idx_on_cuenta_contable_control_id_6eb210399e"
    t.index ["detalle_asiento_contable_id"], name: "idx_on_detalle_asiento_contable_id_762353de30", unique: true
    t.index ["detalle_factura_id"], name: "index_fuentes_asiento_inventario_compras_on_detalle_factura_id"
    t.index ["divisa_id"], name: "index_fuentes_asiento_inventario_compras_on_divisa_id"
    t.index ["movimiento_inventario_valorizado_id"], name: "idx_on_movimiento_inventario_valorizado_id_4c7025ab58", unique: true
    t.index ["request_key"], name: "idx_fuentes_asiento_inv_compra_request", unique: true
    t.index ["tasa_cambio_id"], name: "index_fuentes_asiento_inventario_compras_on_tasa_cambio_id"
    t.check_constraint "(plantilla_key::text = ANY (ARRAY['factura_compra'::character varying, 'factura_compra_contado'::character varying, 'factura_compra_contado_efectivo'::character varying, 'factura_compra_credito_extranjera'::character varying]::text[])) AND plantilla_version > 0 AND revision = 1", name: "fuente_asiento_inv_compra_template_valida"
    t.check_constraint "configuracion_costeo_revision_snapshot > 0", name: "fuente_asiento_inv_compra_revision_config_valida"
    t.check_constraint "itbis_recuperable_snapshot IS NULL AND itbis_moneda_factura_snapshot = 0::numeric AND itbis_incluido_en_costo_snapshot = false OR (itbis_recuperable_snapshot::text = ANY (ARRAY['separar_credito_fiscal'::character varying, 'incluir_en_costo'::character varying]::text[])) AND itbis_moneda_factura_snapshot > 0::numeric", name: "fuente_asiento_inv_compra_itbis_valido"
    t.check_constraint "valor_wac_snapshot > 0::numeric AND valor_funcional_contable_snapshot > 0::numeric AND valor_funcional_contable_snapshot = round(valor_wac_snapshot, 6)", name: "fuente_asiento_inv_compra_importes_validos"
  end

  create_table "global_holidays", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "country_code", default: "DO", null: false
    t.string "holiday_key", null: false
    t.string "name", null: false
    t.date "date", null: false
    t.date "observed_date"
    t.integer "year", null: false
    t.string "source", null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "is_working_day", default: false, null: false
    t.index ["country_code", "date", "name"], name: "index_global_holidays_on_country_code_and_date_and_name", unique: true
    t.index ["country_code", "holiday_key"], name: "index_global_holidays_on_country_code_and_holiday_key", unique: true
    t.index ["country_code"], name: "index_global_holidays_on_country_code"
    t.index ["date"], name: "index_global_holidays_on_date"
    t.index ["is_working_day"], name: "index_global_holidays_on_is_working_day"
    t.index ["observed_date"], name: "index_global_holidays_on_observed_date"
    t.index ["year"], name: "index_global_holidays_on_year"
  end

  create_table "grupos_de_cuentas", force: :cascade do |t|
    t.string "descripcion"
    t.integer "grupo"
    t.string "origen"
    t.string "tipo"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "historico_produccion_ingredientes", force: :cascade do |t|
    t.bigint "historico_produccion_id", null: false
    t.bigint "articulo_id", null: false
    t.decimal "cantidad_en_unidades", precision: 20, scale: 6, null: false
    t.string "medida", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["articulo_id"], name: "index_historico_produccion_ingredientes_on_articulo_id"
    t.index ["historico_produccion_id"], name: "idx_hist_prod_ing_historico"
  end

  create_table "historico_producciones", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "articulo_id"
    t.float "cantidad"
    t.string "medida"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "idempotency_key", limit: 128
    t.string "request_fingerprint", limit: 64
    t.index ["articulo_id"], name: "index_historico_producciones_on_articulo_id"
    t.index ["idempotency_key"], name: "idx_historico_producciones_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["user_id"], name: "index_historico_producciones_on_user_id"
  end

  create_table "imagenes", force: :cascade do |t|
    t.string "file_name"
    t.string "base_64"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "origen_img_type"
    t.bigint "origen_img_id"
    t.string "file_hash"
    t.index ["origen_img_type", "origen_img_id"], name: "index_imagenes_on_origen"
  end

  create_table "incidencias", force: :cascade do |t|
    t.integer "referencia"
    t.string "descripcion"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "origen_type"
    t.bigint "origen_id"
    t.index ["origen_type", "origen_id"], name: "index_incidencias_on_origen"
  end

  create_table "intentos_reproceso_contable", force: :cascade do |t|
    t.bigint "contabilizacion_automatica_id"
    t.bigint "usuario_id", null: false
    t.bigint "cabeza_asiento_contable_id"
    t.string "resultado", null: false
    t.text "detalle"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "solicitud_contable_pendiente_id"
    t.index ["cabeza_asiento_contable_id"], name: "idx_reproceso_asiento"
    t.index ["contabilizacion_automatica_id"], name: "idx_reproceso_evento"
    t.index ["solicitud_contable_pendiente_id"], name: "idx_intento_solicitud"
    t.index ["usuario_id"], name: "index_intentos_reproceso_contable_on_usuario_id"
    t.check_constraint "(contabilizacion_automatica_id IS NULL) <> (solicitud_contable_pendiente_id IS NULL)", name: "chk_intento_origen"
    t.check_constraint "resultado::text = ANY (ARRAY['procesado'::character varying, 'fallido'::character varying]::text[])", name: "chk_reproceso_resultado"
  end

  create_table "inventario_idempotency_requests", force: :cascade do |t|
    t.string "entity_type", limit: 40, null: false
    t.string "action", limit: 20, null: false
    t.string "idempotency_key", limit: 128, null: false
    t.string "request_fingerprint", limit: 64, null: false
    t.bigint "record_id", null: false
    t.bigint "actor_id", null: false
    t.jsonb "response_payload", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_inventario_idempotency_requests_on_actor_id"
    t.index ["entity_type", "action", "idempotency_key"], name: "idx_inventario_idempotency_scope_key", unique: true
    t.index ["entity_type", "record_id"], name: "idx_inventario_idempotency_entity_record"
  end

  create_table "lineas_plantillas_asientos_automaticos", force: :cascade do |t|
    t.bigint "plantilla_asiento_automatico_id", null: false
    t.integer "orden", null: false
    t.string "concepto", null: false
    t.string "lado", null: false
    t.string "importe_key", null: false
    t.string "selector_tipo", null: false
    t.string "selector_entidad"
    t.string "selector_key"
    t.bigint "cuenta_contable_id"
    t.bigint "configuracion_entidad_cuenta_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "ambito", default: "documento", null: false
    t.boolean "omitir_si_cero", default: false, null: false
    t.index ["configuracion_entidad_cuenta_id"], name: "idx_on_configuracion_entidad_cuenta_id_906051a7d5"
    t.index ["cuenta_contable_id"], name: "idx_on_cuenta_contable_id_ca73f501aa"
    t.index ["plantilla_asiento_automatico_id", "orden"], name: "idx_lineas_plantillas_asientos_auto_orden", unique: true
    t.index ["plantilla_asiento_automatico_id"], name: "idx_on_plantilla_asiento_automatico_id_dea2e7a4ee"
  end

  create_table "lineas_revaluacion_auxiliares_fx", force: :cascade do |t|
    t.bigint "revaluacion_auxiliar_fx_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.bigint "cuenta_contable_id", null: false
    t.string "tipo", null: false
    t.string "entidad_type", null: false
    t.bigint "entidad_id", null: false
    t.decimal "saldo_divisa", precision: 20, scale: 6, null: false
    t.decimal "saldo_funcional_antes", precision: 20, scale: 6, null: false
    t.decimal "saldo_funcional_despues", precision: 20, scale: 6, null: false
    t.decimal "diferencia", precision: 20, scale: 6, null: false
    t.decimal "tasa", precision: 20, scale: 10, null: false
    t.date "fecha_tasa", null: false
    t.text "motivo_tasa"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "idx_reval_fx_linea_doc"
    t.index ["cuenta_contable_id"], name: "index_lineas_revaluacion_auxiliares_fx_on_cuenta_contable_id"
    t.index ["divisa_id"], name: "index_lineas_revaluacion_auxiliares_fx_on_divisa_id"
    t.index ["revaluacion_auxiliar_fx_id", "tipo", "cabecera_factura_id"], name: "idx_reval_fx_linea_doc_unica", unique: true
    t.index ["revaluacion_auxiliar_fx_id"], name: "idx_reval_fx_linea_cab"
    t.index ["tasa_cambio_id"], name: "index_lineas_revaluacion_auxiliares_fx_on_tasa_cambio_id"
    t.check_constraint "(tipo::text = ANY (ARRAY['cxc'::character varying, 'cxp'::character varying]::text[])) AND saldo_divisa > 0::numeric AND tasa > 0::numeric AND saldo_funcional_antes > 0::numeric AND saldo_funcional_despues > 0::numeric AND saldo_funcional_despues = (saldo_funcional_antes + diferencia)", name: "reval_fx_linea_importes"
  end

  create_table "liquidaciones_contables_cheques", force: :cascade do |t|
    t.bigint "cheque_id", null: false
    t.bigint "pago_factura_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_liquidacion", null: false
    t.decimal "monto_funcional", precision: 20, scale: 6, null: false
    t.string "evidencia_bancaria", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "cuenta_contable_banco_id", null: false
    t.bigint "cuenta_control_banco_id", null: false
    t.bigint "cuenta_contable_transito_id", null: false
    t.bigint "cuenta_control_transito_id", null: false
    t.boolean "cuenta_comun_transito", default: false, null: false
    t.string "tercero_transito_type"
    t.bigint "tercero_transito_id"
    t.string "entidad_transito_type"
    t.bigint "entidad_transito_id"
    t.string "rol_transito"
    t.bigint "contabilizacion_original_id", null: false
    t.bigint "asiento_original_id", null: false
    t.string "plantilla_pago_key", null: false
    t.integer "plantilla_pago_version", null: false
    t.string "plantilla_liquidacion_key", null: false
    t.integer "plantilla_liquidacion_version", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["asiento_original_id"], name: "index_liquidaciones_contables_cheques_on_asiento_original_id"
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_7ae766f1cc"
    t.index ["cheque_id"], name: "idx_liquidacion_contable_cheque_unica", unique: true
    t.index ["cheque_id"], name: "index_liquidaciones_contables_cheques_on_cheque_id"
    t.index ["contabilizacion_automatica_id"], name: "idx_liquidacion_contable_cheque_posting", unique: true
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_1146cb9e56"
    t.index ["contabilizacion_original_id"], name: "idx_on_contabilizacion_original_id_86f3286d12"
    t.index ["cuenta_bancaria_id"], name: "index_liquidaciones_contables_cheques_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_banco_id"], name: "idx_on_cuenta_contable_banco_id_b017c90a2d"
    t.index ["cuenta_contable_transito_id"], name: "idx_on_cuenta_contable_transito_id_26797ec36f"
    t.index ["cuenta_control_banco_id"], name: "idx_on_cuenta_control_banco_id_18b08b162b"
    t.index ["cuenta_control_transito_id"], name: "idx_on_cuenta_control_transito_id_a264e327a8"
    t.index ["pago_factura_id"], name: "index_liquidaciones_contables_cheques_on_pago_factura_id"
    t.index ["request_key"], name: "idx_liquidacion_contable_cheque_request_key", unique: true
    t.index ["user_id"], name: "index_liquidaciones_contables_cheques_on_user_id"
    t.check_constraint "monto_funcional > 0::numeric AND length(TRIM(BOTH FROM evidencia_bancaria)) > 0 AND length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0 AND plantilla_pago_version > 0 AND length(TRIM(BOTH FROM plantilla_liquidacion_key)) > 0 AND plantilla_liquidacion_version > 0 AND (tercero_transito_type IS NULL) = (tercero_transito_id IS NULL) AND (entidad_transito_type IS NULL) = (entidad_transito_id IS NULL)", name: "liquidacion_contable_cheque_snapshot_valido"
  end

  create_table "liquidaciones_depositos", force: :cascade do |t|
    t.bigint "deposito_id", null: false
    t.bigint "configuracion_liquidacion_deposito_id", null: false
    t.bigint "origen_configuracion_liquidacion_deposito_id", null: false
    t.bigint "user_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "cuenta_contable_banco_id", null: false
    t.bigint "cuenta_control_banco_id", null: false
    t.bigint "cuenta_contable_contrapartida_id", null: false
    t.bigint "cuenta_control_contrapartida_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.string "tipo_origen_snapshot", null: false
    t.string "modo_contrapartida_snapshot", null: false
    t.date "fecha_liquidacion", null: false
    t.decimal "monto_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "monto_funcional", precision: 20, scale: 6, null: false
    t.string "divisa_codigo_snapshot", null: false
    t.string "evidencia_bancaria", limit: 500, null: false
    t.string "politica_fecha_reversa_snapshot", null: false
    t.string "plantilla_key", null: false
    t.integer "plantilla_version", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "snapshot_monetario", default: {}, null: false
    t.bigint "recibo_ingreso_id"
    t.bigint "tender_recibo_divisa_id"
    t.bigint "cheque_recibido_id"
    t.index ["cheque_recibido_id"], name: "index_liquidaciones_depositos_on_cheque_recibido_id", unique: true
    t.index ["cabeza_asiento_contable_id"], name: "index_liquidaciones_depositos_on_cabeza_asiento_contable_id"
    t.index ["configuracion_liquidacion_deposito_id"], name: "idx_on_configuracion_liquidacion_deposito_id_3d6f657c32"
    t.index ["contabilizacion_automatica_id"], name: "index_liquidaciones_depositos_on_contabilizacion_automatica_id"
    t.index ["cuenta_bancaria_id"], name: "index_liquidaciones_depositos_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_banco_id"], name: "index_liquidaciones_depositos_on_cuenta_contable_banco_id"
    t.index ["cuenta_contable_contrapartida_id"], name: "idx_on_cuenta_contable_contrapartida_id_1bf1fc5f6b"
    t.index ["cuenta_control_banco_id"], name: "index_liquidaciones_depositos_on_cuenta_control_banco_id"
    t.index ["cuenta_control_contrapartida_id"], name: "idx_on_cuenta_control_contrapartida_id_6fb809d6a2"
    t.index ["deposito_id"], name: "idx_liquidaciones_depositos_deposito", unique: true
    t.index ["deposito_id"], name: "index_liquidaciones_depositos_on_deposito_id"
    t.index ["divisa_id"], name: "index_liquidaciones_depositos_on_divisa_id"
    t.index ["origen_configuracion_liquidacion_deposito_id"], name: "idx_on_origen_configuracion_liquidacion_deposito_id_8c9269ec60"
    t.index ["recibo_ingreso_id"], name: "index_liquidaciones_depositos_on_recibo_ingreso_id"
    t.index ["request_key"], name: "idx_liquidaciones_depositos_request_key", unique: true
    t.index ["tender_recibo_divisa_id"], name: "index_liquidaciones_depositos_on_tender_recibo_divisa_id", unique: true
    t.index ["user_id"], name: "index_liquidaciones_depositos_on_user_id"
    t.check_constraint "modo_contrapartida_snapshot::text = ANY (ARRAY['cuenta_fija'::character varying, 'cuenta_origen_vinculada'::character varying, 'seleccion_documento'::character varying]::text[])", name: "chk_liquidaciones_depositos_modo"
    t.check_constraint "monto_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND monto_funcional > 0::numeric", name: "chk_liquidaciones_depositos_importes"
    t.check_constraint "politica_fecha_reversa_snapshot::text = ANY (ARRAY['periodo_original'::character varying, 'siguiente_periodo_abierto'::character varying]::text[])", name: "chk_liquidaciones_depositos_reversa"
    t.check_constraint "tipo_origen_snapshot::text = 'cobro_vinculado'::text AND recibo_ingreso_id IS NOT NULL AND (tender_recibo_divisa_id IS NOT NULL AND cheque_recibido_id IS NULL OR tender_recibo_divisa_id IS NULL AND cheque_recibido_id IS NOT NULL) OR tipo_origen_snapshot::text <> 'cobro_vinculado'::text AND recibo_ingreso_id IS NULL AND tender_recibo_divisa_id IS NULL AND cheque_recibido_id IS NULL", name: "liquidacion_deposito_fuente_recibo_coherente"
    t.check_constraint "tipo_origen_snapshot::text = ANY (ARRAY['traslado_caja'::character varying, 'cobro_vinculado'::character varying, 'otro'::character varying]::text[])", name: "chk_liquidaciones_depositos_tipo"
  end

  create_table "liquidaciones_tarjetas", force: :cascade do |t|
    t.string "origen_type", null: false
    t.bigint "origen_id", null: false
    t.bigint "detalle_asiento_origen_id", null: false
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "cuenta_contable_puente_id", null: false
    t.bigint "cuenta_contable_banco_id", null: false
    t.bigint "cuenta_contable_comision_id"
    t.bigint "divisa_id", null: false
    t.bigint "usuario_id", null: false
    t.integer "revision", null: false
    t.date "fecha_efectiva", null: false
    t.decimal "bruto", precision: 18, scale: 2, null: false
    t.decimal "comision", precision: 18, scale: 2, null: false
    t.decimal "neto", precision: 18, scale: 2, null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_bancaria_id"], name: "index_liquidaciones_tarjetas_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_banco_id"], name: "idx_tarjeta_cuenta_banco"
    t.index ["cuenta_contable_comision_id"], name: "idx_tarjeta_cuenta_comision"
    t.index ["cuenta_contable_puente_id"], name: "idx_tarjeta_cuenta_puente"
    t.index ["detalle_asiento_origen_id", "revision"], name: "idx_tarjeta_origen_revision", unique: true
    t.index ["detalle_asiento_origen_id"], name: "idx_tarjeta_detalle_origen"
    t.index ["divisa_id"], name: "index_liquidaciones_tarjetas_on_divisa_id"
    t.index ["request_key"], name: "index_liquidaciones_tarjetas_on_request_key", unique: true
    t.index ["usuario_id"], name: "index_liquidaciones_tarjetas_on_usuario_id"
    t.check_constraint "revision > 0 AND bruto > 0::numeric AND comision >= 0::numeric AND neto > 0::numeric AND bruto = (comision + neto) AND (origen_type::text = ANY (ARRAY['CabeceraFactura'::character varying, 'RecibosIngreso'::character varying]::text[]))", name: "chk_tarjeta_importes"
  end

  create_table "liquidaciones_transferencias", force: :cascade do |t|
    t.bigint "transferencia_id", null: false
    t.string "pierna", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "user_id", null: false
    t.date "fecha_liquidacion", null: false
    t.decimal "monto_divisa", precision: 20, scale: 6, null: false
    t.bigint "divisa_id", null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "monto_funcional", precision: 20, scale: 6, null: false
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "cuenta_contable_banco_id", null: false
    t.bigint "cuenta_control_banco_id", null: false
    t.bigint "cuenta_contable_transito_id", null: false
    t.bigint "cuenta_control_transito_id", null: false
    t.bigint "configuracion_liquidacion_transferencia_id", null: false
    t.string "politica_fecha_reversa_snapshot", null: false
    t.string "plantilla_key", null: false
    t.integer "plantilla_version", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_8d3cde31cb"
    t.index ["configuracion_liquidacion_transferencia_id"], name: "idx_on_configuracion_liquidacion_transferencia_id_2ab9a247c1"
    t.index ["contabilizacion_automatica_id"], name: "idx_liquidacion_transferencia_posting", unique: true
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_90d57efa50"
    t.index ["cuenta_bancaria_id"], name: "index_liquidaciones_transferencias_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_banco_id"], name: "index_liquidaciones_transferencias_on_cuenta_contable_banco_id"
    t.index ["cuenta_contable_transito_id"], name: "idx_on_cuenta_contable_transito_id_96d3eab672"
    t.index ["cuenta_control_banco_id"], name: "index_liquidaciones_transferencias_on_cuenta_control_banco_id"
    t.index ["cuenta_control_transito_id"], name: "idx_on_cuenta_control_transito_id_ad6f10d1db"
    t.index ["divisa_id"], name: "index_liquidaciones_transferencias_on_divisa_id"
    t.index ["request_key"], name: "idx_liquidacion_transferencia_request_key", unique: true
    t.index ["transferencia_id", "pierna"], name: "idx_liquidacion_transferencia_pierna", unique: true
    t.index ["transferencia_id"], name: "index_liquidaciones_transferencias_on_transferencia_id"
    t.index ["user_id"], name: "index_liquidaciones_transferencias_on_user_id"
    t.check_constraint "(pierna::text = ANY (ARRAY['salida'::character varying, 'entrada'::character varying]::text[])) AND length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0 AND monto_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND monto_funcional > 0::numeric AND plantilla_version > 0 AND (politica_fecha_reversa_snapshot::text = ANY (ARRAY['periodo_original'::character varying, 'siguiente_periodo_abierto'::character varying]::text[]))", name: "liquidacion_transferencia_snapshot_valido"
  end

  create_table "mantenimiento_articulos", force: :cascade do |t|
    t.bigint "articulo_id"
    t.bigint "user_id"
    t.string "ant_nombre"
    t.string "ant_medida"
    t.float "ant_costoP"
    t.float "ant_precioP"
    t.integer "ant_alertaExistencia"
    t.boolean "ant_isDetallable"
    t.string "ant_medidaPadre"
    t.float "ant_costoPadre"
    t.float "ant_precioPadre"
    t.integer "ant_cantidadPadre"
    t.string "ant_medidaHijo"
    t.float "ant_costoHijo"
    t.float "ant_precioHijo"
    t.integer "ant_cantidadHijo"
    t.string "ant_medidaAlerta"
    t.string "vendido_en"
    t.integer "ant_idPadre"
    t.integer "ant_idHijo"
    t.integer "ant_referenciaPadre"
    t.integer "ant_referenciaHijo"
    t.integer "ant_tipoArticuloId"
    t.boolean "ant_isCombo"
    t.boolean "ant_calcularItbis"
    t.float "ant_otrosCostos"
    t.string "secuencia"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "is_materia_prima"
    t.boolean "calcular_saco"
    t.index ["articulo_id"], name: "index_mantenimiento_articulos_on_articulo_id"
    t.index ["user_id"], name: "index_mantenimiento_articulos_on_user_id"
  end

  create_table "mantenimiento_formulas", force: :cascade do |t|
    t.integer "articulo_id"
    t.float "cantidad"
    t.float "costo"
    t.string "secuencia"
    t.integer "articulo_combo"
    t.float "precio"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.integer "formula_id"
    t.string "medida"
  end

  create_table "marcas", force: :cascade do |t|
    t.string "descripcion"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
  end

  create_table "metodo_de_pago", force: :cascade do |t|
    t.string "metodo_de_pago_able_type", null: false
    t.bigint "metodo_de_pago_able_id", null: false
    t.string "forma_pago", null: false
    t.decimal "monto", precision: 15, scale: 2, default: "0.0", null: false
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["metodo_de_pago_able_type", "metodo_de_pago_able_id"], name: "index_metodo_de_pago_on_able"
    t.check_constraint "monto >= 0::numeric", name: "metodo_de_pago_monto_no_negativo"
  end

  create_table "modelos", force: :cascade do |t|
    t.bigint "marca_id"
    t.string "descripcion"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["marca_id"], name: "index_modelos_on_marca_id"
  end

  create_table "movimientos_inventario_valorizados", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.bigint "apertura_inventario_detalle_id"
    t.date "fecha_efectiva", null: false
    t.string "tipo", default: "apertura", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional", precision: 41, scale: 27, null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, null: false
    t.bigint "user_id", null: false
    t.string "request_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "origen_type", null: false
    t.bigint "origen_id", null: false
    t.string "origen_detalle_type", null: false
    t.bigint "origen_detalle_id", null: false
    t.string "direccion", null: false
    t.string "request_fingerprint", null: false
    t.bigint "reversa_de_id"
    t.bigint "movimiento_venta_origen_id"
    t.bigint "reversion_asignacion_regularizacion_faltante_id"
    t.bigint "asignacion_faltante_nota_credito_id"
    t.index ["apertura_inventario_detalle_id"], name: "idx_movimientos_inventario_valorizados_detalle", unique: true, where: "(apertura_inventario_detalle_id IS NOT NULL)"
    t.index ["apertura_inventario_detalle_id"], name: "idx_on_apertura_inventario_detalle_id_b126666e73"
    t.index ["articulo_id", "fecha_efectiva"], name: "idx_movimientos_inventario_valorizados_articulo_fecha"
    t.index ["articulo_id"], name: "index_movimientos_inventario_valorizados_on_articulo_id"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_mov_wac_asig_faltante_nc_unico", unique: true, where: "(asignacion_faltante_nota_credito_id IS NOT NULL)"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_on_asignacion_faltante_nota_credito_id_ef00b49cc0"
    t.index ["movimiento_venta_origen_id"], name: "idx_mov_inv_valorizados_mov_venta_origen"
    t.index ["origen_detalle_type", "origen_detalle_id"], name: "idx_mov_inv_valorizados_origen_detalle"
    t.index ["origen_type", "origen_id"], name: "idx_mov_inv_valorizados_origen"
    t.index ["request_key"], name: "idx_movimientos_inventario_valorizados_request_key", unique: true
    t.index ["reversa_de_id"], name: "idx_mov_inv_valorizados_una_reversa", unique: true, where: "(reversa_de_id IS NOT NULL)"
    t.index ["reversion_asignacion_regularizacion_faltante_id"], name: "idx_mov_wac_rev_asig_regularizacion_unica", unique: true, where: "(reversion_asignacion_regularizacion_faltante_id IS NOT NULL)"
    t.index ["user_id"], name: "index_movimientos_inventario_valorizados_on_user_id"
    t.check_constraint "direccion::text = ANY (ARRAY['entrada'::character varying, 'salida'::character varying]::text[])", name: "chk_mov_inv_valorizados_direccion"
    t.check_constraint "reversion_asignacion_regularizacion_faltante_id IS NULL OR reversa_de_id IS NULL", name: "mov_wac_rev_parcial_no_total"
    t.check_constraint "tipo::text = 'asignacion_faltante_regularizada'::text AND asignacion_faltante_nota_credito_id IS NOT NULL OR tipo::text <> 'asignacion_faltante_regularizada'::text AND asignacion_faltante_nota_credito_id IS NULL", name: "mov_wac_asig_faltante_nc_tipo_coherente"
  end

  create_table "movimientos_inventarios", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "articulo_id"
    t.float "cantidad"
    t.string "accion"
    t.string "motivo"
    t.string "medida"
    t.string "tipo_salida"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.decimal "cantidad_en_unidades", precision: 30, scale: 12
    t.string "origen_type"
    t.bigint "origen_id"
    t.jsonb "origen_snapshot"
    t.string "origen_detalle_type"
    t.bigint "origen_detalle_id"
    t.jsonb "origen_detalle_snapshot"
    t.bigint "reversa_de_id"
    t.datetime "fecha_efectiva"
    t.string "evento"
    t.string "request_key"
    t.string "request_fingerprint"
    t.bigint "reversion_asignacion_regularizacion_faltante_id"
    t.bigint "asignacion_faltante_nota_credito_id"
    t.index ["articulo_id"], name: "index_movimientos_inventarios_on_articulo_id"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_mov_fisico_asig_faltante_nc_unico", unique: true, where: "(asignacion_faltante_nota_credito_id IS NOT NULL)"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_on_asignacion_faltante_nota_credito_id_55577fde32"
    t.index ["origen_type", "origen_id", "origen_detalle_type", "origen_detalle_id"], name: "index_movimientos_inventarios_on_origen_y_detalle"
    t.index ["request_key"], name: "index_movimientos_inventarios_on_request_key", unique: true, where: "(request_key IS NOT NULL)"
    t.index ["reversa_de_id"], name: "index_movimientos_inventarios_on_reversa_de_id", unique: true, where: "(reversa_de_id IS NOT NULL)"
    t.index ["reversion_asignacion_regularizacion_faltante_id"], name: "idx_mov_fisico_rev_asig_regularizacion_unica", unique: true, where: "(reversion_asignacion_regularizacion_faltante_id IS NOT NULL)"
    t.index ["user_id"], name: "index_movimientos_inventarios_on_user_id"
    t.check_constraint "COALESCE(evento, ''::character varying)::text = 'asignacion_faltante_regularizada'::text AND asignacion_faltante_nota_credito_id IS NOT NULL OR COALESCE(evento, ''::character varying)::text <> 'asignacion_faltante_regularizada'::text AND asignacion_faltante_nota_credito_id IS NULL", name: "mov_fisico_asig_faltante_nc_evento_coherente"
    t.check_constraint "origen_detalle_id IS NULL OR origen_detalle_type IS NOT NULL", name: "movimientos_inventario_detalle_identidad_consistente"
    t.check_constraint "origen_id IS NULL OR origen_type IS NOT NULL", name: "movimientos_inventario_origen_identidad_consistente"
    t.check_constraint "reversion_asignacion_regularizacion_faltante_id IS NULL OR reversa_de_id IS NULL", name: "mov_fisico_rev_parcial_no_total"
  end

  create_table "movimientos_viaje", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "vehiculo_id"
    t.bigint "cabecera_factura_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "index_movimientos_viaje_on_cabecera_factura_id"
    t.index ["user_id"], name: "index_movimientos_viaje_on_user_id"
    t.index ["vehiculo_id"], name: "index_movimientos_viaje_on_vehiculo_id"
  end

  create_table "municipios", force: :cascade do |t|
    t.bigint "provincia_id"
    t.string "nombre"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "codigo"
    t.index ["provincia_id"], name: "index_municipios_on_provincia_id"
  end

  create_table "nombre_bancos", force: :cascade do |t|
    t.string "nombre"
    t.string "identificador"
  end

  create_table "nota_credito_compra_reservas_documentos", force: :cascade do |t|
    t.bigint "nota_credito_compra_id", null: false
    t.bigint "suplidor_id", null: false
    t.string "numero_documento", limit: 100, null: false
    t.string "numero_documento_normalizado", limit: 100, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["nota_credito_compra_id"], name: "idx_ncc_reservas_nota_unica", unique: true
    t.index ["nota_credito_compra_id"], name: "idx_on_nota_credito_compra_id_457d7b4db9"
    t.index ["suplidor_id", "numero_documento_normalizado"], name: "idx_ncc_reservas_documento_activo", unique: true
    t.index ["suplidor_id"], name: "index_nota_credito_compra_reservas_documentos_on_suplidor_id"
  end

  create_table "notas", force: :cascade do |t|
    t.bigint "cliente_id"
    t.bigint "user_id", null: false
    t.bigint "tipo_factura_id", null: false
    t.float "total"
    t.string "identificador"
    t.integer "numero_documento"
    t.string "numero_comprobante"
    t.datetime "fecha_equivalente", precision: nil
    t.string "no_cliente_nombre"
    t.string "no_cliente_direccion"
    t.boolean "estado"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "fecha_valida", precision: nil
    t.string "fecha_hora_firma"
    t.string "trackId"
    t.string "security_code"
    t.string "xml_file_name"
    t.string "qr_url_dgii"
    t.string "serie"
    t.string "razon"
    t.float "bruto"
    t.float "itbis"
    t.string "is_aceptada"
    t.string "dgii_message"
    t.string "no_cliente_rnc"
    t.datetime "anulada_at"
    t.bigint "anulada_por_id"
    t.text "motivo_anulacion"
    t.string "dgii_send_status"
    t.string "dgii_fiscal_status"
    t.string "dgii_sequence_status"
    t.boolean "dgii_contingency", default: false, null: false
    t.index ["anulada_por_id"], name: "index_notas_on_anulada_por_id"
    t.index ["cliente_id"], name: "index_notas_on_cliente_id"
    t.index ["tipo_factura_id"], name: "index_notas_on_tipo_factura_id"
    t.index ["user_id"], name: "index_notas_on_user_id"
  end

  create_table "notas_credito_compras", force: :cascade do |t|
    t.bigint "cabecera_factura_id", null: false
    t.bigint "suplidor_id", null: false
    t.bigint "user_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.string "numero_documento", limit: 100, null: false
    t.string "tipo_documento", limit: 20, null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.string "estado", limit: 40, default: "pendiente_contabilizar", null: false
    t.string "idempotency_key", limit: 128, null: false
    t.string "request_fingerprint", limit: 64, null: false
    t.date "fecha_documento", null: false
    t.date "fecha_equivalente", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_factura_snapshot", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional_estimado", precision: 20, scale: 6, null: false
    t.text "descripcion"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "tasa_documento_suplidor_snapshot", precision: 20, scale: 10
    t.index ["cabecera_factura_id", "fecha_equivalente"], name: "idx_notas_credito_compras_factura_fecha"
    t.index ["cabecera_factura_id"], name: "index_notas_credito_compras_on_cabecera_factura_id"
    t.index ["divisa_id"], name: "index_notas_credito_compras_on_divisa_id"
    t.index ["idempotency_key"], name: "idx_notas_credito_compras_idempotencia", unique: true
    t.index ["suplidor_id"], name: "index_notas_credito_compras_on_suplidor_id"
    t.index ["tasa_cambio_id"], name: "index_notas_credito_compras_on_tasa_cambio_id"
    t.index ["user_id"], name: "index_notas_credito_compras_on_user_id"
    t.check_constraint "(tipo_documento::text = ANY (ARRAY['regular'::character varying, 'electronico'::character varying]::text[])) AND estado::text = 'pendiente_contabilizar'::text AND importe_divisa > 0::numeric AND tasa_factura_snapshot > 0::numeric AND importe_funcional_estimado > 0::numeric AND length(TRIM(BOTH FROM numero_documento)) > 0 AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) = 64", name: "nota_credito_compra_snapshot_pendiente_valido"
  end

  create_table "notas_estados_financieros", force: :cascade do |t|
    t.date "desde", null: false
    t.date "hasta", null: false
    t.date "anterior_desde", null: false
    t.date "anterior_hasta", null: false
    t.string "clave", null: false
    t.integer "version", null: false
    t.string "titulo", null: false
    t.text "contenido", null: false
    t.text "referencia", null: false
    t.bigint "cuenta_contable_id"
    t.bigint "user_id", null: false
    t.string "huella", limit: 64, null: false
    t.jsonb "estados_snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_contable_id"], name: "index_notas_estados_financieros_on_cuenta_contable_id"
    t.index ["desde", "hasta", "anterior_desde", "anterior_hasta", "clave", "version"], name: "idx_notas_estados_version", unique: true
    t.index ["user_id"], name: "index_notas_estados_financieros_on_user_id"
  end

  create_table "origenes_configuracion_liquidaciones_depositos", force: :cascade do |t|
    t.bigint "configuracion_liquidacion_deposito_id", null: false
    t.string "tipo_origen", null: false
    t.boolean "habilitado", null: false
    t.string "modo_contrapartida", null: false
    t.bigint "cuenta_contable_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "fuente_tasa_fx"
    t.string "tratamiento_valor_origen_fx"
    t.bigint "cuenta_ganancia_realizada_fx_id"
    t.bigint "cuenta_perdida_realizada_fx_id"
    t.index ["configuracion_liquidacion_deposito_id", "tipo_origen"], name: "idx_origenes_config_liq_depositos_unique", unique: true
    t.index ["configuracion_liquidacion_deposito_id"], name: "idx_on_configuracion_liquidacion_deposito_id_95590b2c29"
    t.index ["cuenta_contable_id"], name: "idx_on_cuenta_contable_id_02ce3a4fed"
    t.index ["cuenta_ganancia_realizada_fx_id"], name: "idx_on_cuenta_ganancia_realizada_fx_id_442c5b2987"
    t.index ["cuenta_perdida_realizada_fx_id"], name: "idx_on_cuenta_perdida_realizada_fx_id_05c4ab9b9d"
    t.check_constraint "fuente_tasa_fx IS NULL AND tratamiento_valor_origen_fx IS NULL AND cuenta_ganancia_realizada_fx_id IS NULL AND cuenta_perdida_realizada_fx_id IS NULL OR (fuente_tasa_fx::text = ANY (ARRAY['snapshot_deposito'::character varying, 'tasa_cambio_por_fecha'::character varying, 'captura_manual'::character varying]::text[])) AND (tratamiento_valor_origen_fx::text = ANY (ARRAY['conservar_valor_libros'::character varying, 'reexpresar_a_tasa_liquidacion'::character varying]::text[])) AND cuenta_ganancia_realizada_fx_id IS NOT NULL AND cuenta_perdida_realizada_fx_id IS NOT NULL AND cuenta_ganancia_realizada_fx_id <> cuenta_perdida_realizada_fx_id", name: "chk_origen_config_liq_deposito_fx_policy"
    t.check_constraint "modo_contrapartida::text = 'cuenta_fija'::text AND (habilitado = false OR cuenta_contable_id IS NOT NULL) OR modo_contrapartida::text <> 'cuenta_fija'::text AND cuenta_contable_id IS NULL", name: "chk_origen_config_liq_depositos_cuenta"
    t.check_constraint "modo_contrapartida::text = ANY (ARRAY['cuenta_fija'::character varying, 'cuenta_origen_vinculada'::character varying, 'seleccion_documento'::character varying]::text[])", name: "chk_origen_config_liq_depositos_modo"
    t.check_constraint "tipo_origen::text = 'traslado_caja'::text AND modo_contrapartida::text = 'cuenta_fija'::text OR tipo_origen::text = 'cobro_vinculado'::text AND modo_contrapartida::text = 'cuenta_origen_vinculada'::text OR tipo_origen::text = 'otro'::text AND modo_contrapartida::text = 'seleccion_documento'::text", name: "chk_origen_config_liq_depositos_tipo_modo"
    t.check_constraint "tipo_origen::text = ANY (ARRAY['traslado_caja'::character varying, 'cobro_vinculado'::character varying, 'otro'::character varying]::text[])", name: "chk_origen_config_liq_depositos_tipo"
  end

  create_table "pago_factura_detalles", force: :cascade do |t|
    t.bigint "pago_factura_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.float "balance_anterior_factura"
    t.float "balance_factura"
    t.float "deposito"
    t.boolean "is_ultimo"
    t.string "descripcion"
    t.boolean "pago_a_tiempo"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "apertura_auxiliar_documento_id"
    t.index ["apertura_auxiliar_documento_id"], name: "idx_pago_ap_aux"
    t.index ["cabecera_factura_id"], name: "index_pago_factura_detalles_on_cabecera_factura_id"
    t.index ["pago_factura_id"], name: "index_pago_factura_detalles_on_pago_factura_id"
  end

  create_table "pago_facturas", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "suplidor_id", null: false
    t.bigint "tipo_factura_id", null: false
    t.integer "numero"
    t.string "forma_pago"
    t.boolean "estado", default: true
    t.float "total"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "fecha_equivalente"
    t.string "idempotency_key"
    t.string "request_fingerprint"
    t.index ["idempotency_key"], name: "index_pago_facturas_on_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["suplidor_id"], name: "index_pago_facturas_on_suplidor_id"
    t.index ["tipo_factura_id"], name: "index_pago_facturas_on_tipo_factura_id"
    t.index ["user_id"], name: "index_pago_facturas_on_user_id"
  end

  create_table "pagos_suplidor_local_mixto", force: :cascade do |t|
    t.bigint "pago_factura_id", null: false
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "cuenta_contable_banco_id", null: false
    t.bigint "cuenta_contable_efectivo_id", null: false
    t.bigint "divisa_id", null: false
    t.decimal "monto_efectivo", precision: 18, scale: 2, null: false
    t.decimal "monto_transferencia", precision: 18, scale: 2, null: false
    t.date "fecha_efectiva", null: false
    t.string "codigo_divisa", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cuenta_bancaria_id"], name: "index_pagos_suplidor_local_mixto_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_banco_id"], name: "idx_pago_mixto_banco_gl"
    t.index ["cuenta_contable_efectivo_id"], name: "idx_pago_mixto_efectivo_gl"
    t.index ["divisa_id"], name: "index_pagos_suplidor_local_mixto_on_divisa_id"
    t.index ["pago_factura_id"], name: "index_pagos_suplidor_local_mixto_on_pago_factura_id", unique: true
    t.check_constraint "monto_efectivo > 0::numeric AND monto_transferencia > 0::numeric AND cuenta_contable_banco_id <> cuenta_contable_efectivo_id", name: "chk_pago_suplidor_mixto_importes"
  end

  create_table "partidas_cuentas_cobrar_divisas", force: :cascade do |t|
    t.bigint "cabecera_factura_id", null: false
    t.bigint "cliente_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.bigint "configuracion_moneda_extranjera_id", null: false
    t.bigint "detalle_asiento_contable_id"
    t.bigint "partida_origen_id"
    t.string "evento", limit: 30, null: false
    t.string "lado", limit: 10, null: false
    t.string "fuente_tasa", limit: 40, null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.string "idempotency_key", limit: 160, null: false
    t.string "origen_type", limit: 100, null: false
    t.bigint "origen_id", null: false
    t.string "origen_detalle_type", limit: 100
    t.bigint "origen_detalle_id"
    t.integer "configuracion_moneda_extranjera_version", null: false
    t.date "fecha_operacion", null: false
    t.date "fecha_tasa", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "revision", default: 1, null: false
    t.bigint "apertura_auxiliar_documento_id"
    t.bigint "linea_revaluacion_auxiliar_fx_id"
    t.index ["apertura_auxiliar_documento_id"], name: "idx_cxc_ap_aux", unique: true
    t.index ["cabecera_factura_id", "evento", "revision"], name: "idx_partida_cxc_factura_evento_revision", unique: true
    t.index ["cabecera_factura_id", "fecha_operacion", "id"], name: "idx_cxc_divisas_factura_fecha"
    t.index ["cabecera_factura_id"], name: "index_partidas_cuentas_cobrar_divisas_on_cabecera_factura_id"
    t.index ["cliente_id", "divisa_id", "fecha_operacion"], name: "idx_cxc_divisas_cliente_moneda_fecha"
    t.index ["cliente_id"], name: "index_partidas_cuentas_cobrar_divisas_on_cliente_id"
    t.index ["configuracion_moneda_extranjera_id"], name: "idx_on_configuracion_moneda_extranjera_id_30ecfd5d26"
    t.index ["detalle_asiento_contable_id"], name: "idx_cxc_divisas_detalle_gl_unico", unique: true, where: "(detalle_asiento_contable_id IS NOT NULL)"
    t.index ["detalle_asiento_contable_id"], name: "idx_on_detalle_asiento_contable_id_718d2fcd03"
    t.index ["divisa_id"], name: "index_partidas_cuentas_cobrar_divisas_on_divisa_id"
    t.index ["idempotency_key"], name: "idx_cxc_divisas_idempotencia_unica", unique: true
    t.index ["linea_revaluacion_auxiliar_fx_id"], name: "idx_cxc_reval_fx_linea", unique: true
    t.index ["origen_type", "origen_id", "origen_detalle_type", "origen_detalle_id"], name: "idx_cxc_divisas_origen"
    t.index ["partida_origen_id"], name: "index_partidas_cuentas_cobrar_divisas_on_partida_origen_id"
    t.index ["tasa_cambio_id"], name: "index_partidas_cuentas_cobrar_divisas_on_tasa_cambio_id"
    t.check_constraint "(evento::text = ANY (ARRAY['factura'::character varying::text, 'cobro'::character varying::text, 'nota_credito'::character varying::text, 'nota_debito'::character varying::text, 'revaluacion'::character varying::text, 'reversa'::character varying::text])) AND (lado::text = ANY (ARRAY['debito'::character varying::text, 'credito'::character varying::text])) AND (fuente_tasa::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying::text, 'captura_manual'::character varying::text, 'valor_en_libros'::character varying::text, 'reversa'::character varying::text])) AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND configuracion_moneda_extranjera_version > 0 AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND (origen_detalle_type IS NULL) = (origen_detalle_id IS NULL) OR evento::text = 'apertura'::text AND lado::text = 'debito'::text AND fuente_tasa::text = 'apertura'::text AND apertura_auxiliar_documento_id IS NOT NULL AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND revision > 0 OR (evento::text = ANY (ARRAY['revaluacion'::character varying::text, 'reversa_revaluacion'::character varying::text])) AND (fuente_tasa::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying::text, 'captura_manual'::character varying::text, 'reversa'::character varying::text])) AND (lado::text = ANY (ARRAY['debito'::character varying::text, 'credito'::character varying::text])) AND importe_divisa = 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND revision > 0 AND linea_revaluacion_auxiliar_fx_id IS NOT NULL AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0", name: "partida_cxc_divisa_snapshot_valido"
    t.check_constraint "revision > 0", name: "partida_cxc_divisa_revision_positiva"
  end

  create_table "partidas_cuentas_pagar_divisas", force: :cascade do |t|
    t.bigint "cabecera_factura_id", null: false
    t.bigint "suplidor_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.bigint "detalle_asiento_contable_id"
    t.string "evento", limit: 30, null: false
    t.string "lado", limit: 10, null: false
    t.string "fuente_tasa", limit: 40, null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.string "idempotency_key", limit: 160, null: false
    t.integer "revision", default: 1, null: false
    t.date "fecha_operacion", null: false
    t.date "fecha_tasa", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "pago_factura_id"
    t.bigint "pago_factura_detalle_id"
    t.bigint "aplicacion_pago_factura_divisa_id"
    t.bigint "tender_pago_factura_divisa_id"
    t.bigint "partida_origen_id"
    t.bigint "reversion_pago_factura_divisa_id"
    t.bigint "nota_credito_compra_id"
    t.bigint "reversion_nota_credito_compra_id"
    t.bigint "apertura_auxiliar_documento_id"
    t.bigint "linea_revaluacion_auxiliar_fx_id"
    t.index ["apertura_auxiliar_documento_id"], name: "idx_cxp_ap_aux", unique: true
    t.index ["aplicacion_pago_factura_divisa_id", "evento", "revision"], name: "idx_cxp_fx_aplicacion_evento_revision", unique: true, where: "((evento)::text = 'pago'::text)"
    t.index ["aplicacion_pago_factura_divisa_id"], name: "idx_partida_cxp_fx_aplicacion"
    t.index ["cabecera_factura_id", "evento", "revision"], name: "idx_cxp_fx_factura_evento_revision", unique: true, where: "((evento)::text = 'factura'::text)"
    t.index ["cabecera_factura_id"], name: "index_partidas_cuentas_pagar_divisas_on_cabecera_factura_id"
    t.index ["detalle_asiento_contable_id"], name: "idx_cxp_divisas_detalle_gl_unico", unique: true
    t.index ["detalle_asiento_contable_id"], name: "idx_on_detalle_asiento_contable_id_325addebfc"
    t.index ["divisa_id"], name: "index_partidas_cuentas_pagar_divisas_on_divisa_id"
    t.index ["idempotency_key"], name: "idx_cxp_divisas_idempotencia_unica", unique: true
    t.index ["linea_revaluacion_auxiliar_fx_id"], name: "idx_cxp_reval_fx_linea", unique: true
    t.index ["nota_credito_compra_id", "evento", "revision"], name: "idx_cxp_fx_nota_evento_revision", unique: true, where: "((evento)::text = 'nota_credito_compra'::text)"
    t.index ["nota_credito_compra_id"], name: "idx_partida_cxp_fx_nota_compra"
    t.index ["pago_factura_detalle_id"], name: "idx_partida_cxp_fx_pago_detalle"
    t.index ["pago_factura_id"], name: "idx_partida_cxp_fx_pago"
    t.index ["partida_origen_id"], name: "idx_cxp_fx_reversa_factura_unica", unique: true, where: "((evento)::text = 'reversa_factura'::text)"
    t.index ["partida_origen_id"], name: "idx_cxp_fx_reversa_nota_unica", unique: true, where: "((evento)::text = 'reversa_nota_credito_compra'::text)"
    t.index ["partida_origen_id"], name: "idx_cxp_fx_reversa_partida_unica", unique: true, where: "((evento)::text = 'reversa'::text)"
    t.index ["partida_origen_id"], name: "idx_partida_cxp_fx_origen"
    t.index ["reversion_nota_credito_compra_id"], name: "idx_partida_cxp_fx_rev_nota"
    t.index ["reversion_pago_factura_divisa_id"], name: "idx_partida_cxp_fx_reversion"
    t.index ["suplidor_id", "divisa_id", "fecha_operacion"], name: "idx_cxp_divisas_suplidor_moneda_fecha"
    t.index ["suplidor_id"], name: "index_partidas_cuentas_pagar_divisas_on_suplidor_id"
    t.index ["tasa_cambio_id"], name: "index_partidas_cuentas_pagar_divisas_on_tasa_cambio_id"
    t.index ["tender_pago_factura_divisa_id"], name: "idx_partida_cxp_fx_tender"
    t.check_constraint "importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND revision > 0 AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND (evento::text = 'factura'::text AND lado::text = 'credito'::text AND fuente_tasa::text = 'tasa_cambio_por_fecha'::text AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL OR evento::text = 'pago'::text AND lado::text = 'debito'::text AND fuente_tasa::text = 'valor_en_libros'::text AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL OR evento::text = 'reversa'::text AND lado::text = 'credito'::text AND fuente_tasa::text = 'reversa'::text AND pago_factura_id IS NOT NULL AND pago_factura_detalle_id IS NOT NULL AND aplicacion_pago_factura_divisa_id IS NOT NULL AND tender_pago_factura_divisa_id IS NOT NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NOT NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL OR evento::text = 'nota_credito_compra'::text AND lado::text = 'debito'::text AND fuente_tasa::text = 'valor_en_libros'::text AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NOT NULL AND reversion_nota_credito_compra_id IS NULL OR evento::text = 'reversa_nota_credito_compra'::text AND lado::text = 'credito'::text AND fuente_tasa::text = 'reversa'::text AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NOT NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NOT NULL) OR evento::text = 'apertura'::text AND lado::text = 'credito'::text AND fuente_tasa::text = 'apertura'::text AND apertura_auxiliar_documento_id IS NOT NULL AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND revision > 0 AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND partida_origen_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL OR evento::text = 'reversa_factura'::text AND lado::text = 'debito'::text AND fuente_tasa::text = 'reversa'::text AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND revision > 0 AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND partida_origen_id IS NOT NULL AND pago_factura_id IS NULL AND pago_factura_detalle_id IS NULL AND aplicacion_pago_factura_divisa_id IS NULL AND tender_pago_factura_divisa_id IS NULL AND reversion_pago_factura_divisa_id IS NULL AND nota_credito_compra_id IS NULL AND reversion_nota_credito_compra_id IS NULL OR (evento::text = ANY (ARRAY['revaluacion'::character varying, 'reversa_revaluacion'::character varying]::text[])) AND (fuente_tasa::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying, 'captura_manual'::character varying, 'reversa'::character varying]::text[])) AND (lado::text = ANY (ARRAY['debito'::character varying, 'credito'::character varying]::text[])) AND importe_divisa = 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND revision > 0 AND linea_revaluacion_auxiliar_fx_id IS NOT NULL AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0", name: "partida_cxp_divisa_snapshot_valido"
  end

  create_table "partidas_extractos_bancarios", force: :cascade do |t|
    t.bigint "conciliacion_bancaria_id", null: false
    t.bigint "usuario_creador_id", null: false
    t.date "fecha", null: false
    t.string "referencia", limit: 120, null: false
    t.string "descripcion", limit: 500, null: false
    t.decimal "monto", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conciliacion_bancaria_id", "fecha"], name: "idx_partidas_extracto_fecha"
    t.index ["conciliacion_bancaria_id", "referencia"], name: "idx_partidas_extracto_referencia", unique: true
    t.index ["conciliacion_bancaria_id"], name: "index_partidas_extractos_bancarios_on_conciliacion_bancaria_id"
    t.index ["usuario_creador_id"], name: "index_partidas_extractos_bancarios_on_usuario_creador_id"
    t.check_constraint "monto <> 0::numeric", name: "chk_partida_extracto_monto"
  end

  create_table "periodos_fiscales", force: :cascade do |t|
    t.date "fecha_inicio"
    t.date "fecha_cierre"
    t.boolean "estado", default: true
    t.boolean "is_open", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "fecha_cerrado"
    t.bigint "usuario_cerrador_id"
    t.index ["usuario_cerrador_id"], name: "index_periodos_fiscales_on_usuario_cerrador_id"
  end

  create_table "permisos", force: :cascade do |t|
    t.string "nombre"
    t.string "descripcion"
    t.string "controlador"
    t.boolean "mostrar_front"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "permisos_acciones", force: :cascade do |t|
    t.bigint "permiso_id", null: false
    t.bigint "accion_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accion_id"], name: "index_permisos_acciones_on_accion_id"
    t.index ["permiso_id", "accion_id"], name: "index_permisos_acciones_on_permiso_id_and_accion_id"
    t.index ["permiso_id"], name: "index_permisos_acciones_on_permiso_id"
  end

  create_table "plantillas_asientos_automaticos", force: :cascade do |t|
    t.string "key", null: false
    t.string "nombre", null: false
    t.text "descripcion"
    t.integer "version", default: 1, null: false
    t.date "vigente_desde", null: false
    t.date "vigente_hasta"
    t.boolean "estado", default: false, null: false
    t.datetime "publicada_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key", "estado", "vigente_desde"], name: "idx_plantillas_asientos_auto_vigencia"
    t.index ["key", "version"], name: "idx_plantillas_asientos_auto_key_version", unique: true
  end

  create_table "politicas_flujo_efectivo", force: :cascade do |t|
    t.bigint "configuracion_flujo_efectivo_id", null: false
    t.string "politica", limit: 60, null: false
    t.string "opcion", limit: 60, null: false
    t.string "etiqueta", limit: 100
    t.bigint "cuenta_contable_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "tratamiento_base", limit: 40
    t.boolean "sin_cuenta_devengada"
    t.boolean "confirma_sin_impacto_resultado"
    t.index ["configuracion_flujo_efectivo_id", "politica"], name: "idx_politicas_flujo_efectivo_unicas", unique: true
    t.index ["configuracion_flujo_efectivo_id"], name: "idx_on_configuracion_flujo_efectivo_id_6993defe26"
    t.index ["cuenta_contable_id"], name: "index_politicas_flujo_efectivo_on_cuenta_contable_id"
    t.check_constraint "(politica::text = ANY (ARRAY['intereses_recibidos'::character varying, 'intereses_pagados'::character varying, 'dividendos_recibidos'::character varying, 'dividendos_pagados'::character varying]::text[])) AND (tratamiento_base IS NULL AND confirma_sin_impacto_resultado IS NULL OR tratamiento_base IS NOT NULL AND (tratamiento_base::text = 'no_incluido_en_resultado'::text OR confirma_sin_impacto_resultado IS NULL)) OR (politica::text <> ALL (ARRAY['intereses_recibidos'::character varying, 'intereses_pagados'::character varying, 'dividendos_recibidos'::character varying, 'dividendos_pagados'::character varying]::text[])) AND confirma_sin_impacto_resultado IS NULL", name: "politica_flujo_confirma_sin_impacto_consistente"
    t.check_constraint "(politica::text = ANY (ARRAY['intereses_recibidos'::character varying, 'intereses_pagados'::character varying, 'dividendos_recibidos'::character varying, 'dividendos_pagados'::character varying]::text[])) OR tratamiento_base IS NULL AND sin_cuenta_devengada IS NULL", name: "politica_flujo_base_solo_intereses_dividendos"
    t.check_constraint "politica::text = 'base_ajuste_indirecto'::text AND opcion::text = 'otro_resultado'::text AND length(TRIM(BOTH FROM COALESCE(etiqueta, ''::character varying))) > 0 AND cuenta_contable_id IS NOT NULL OR NOT (politica::text = 'base_ajuste_indirecto'::text AND opcion::text = 'otro_resultado'::text)", name: "politica_base_otro_resultado_etiquetada"
    t.check_constraint "politica::text = 'transferencias_propias'::text AND (opcion::text = ANY (ARRAY['excluir_del_flujo'::character varying, 'clasificar_por_regla'::character varying]::text[])) OR politica::text = 'efectivo_restringido'::text AND (opcion::text = ANY (ARRAY['incluir_con_efectivo'::character varying, 'presentar_separado'::character varying, 'excluir_del_efectivo'::character varying]::text[])) OR politica::text = 'moneda_extranjera'::text AND (opcion::text = ANY (ARRAY['presentar_efecto_separado'::character varying, 'clasificar_con_flujo_origen'::character varying, 'bloquear_sin_tipo_cambio'::character varying, 'sin_saldos_en_moneda_extranjera'::character varying]::text[])) OR (politica::text = ANY (ARRAY['intereses_recibidos'::character varying, 'intereses_pagados'::character varying, 'dividendos_recibidos'::character varying, 'dividendos_pagados'::character varying]::text[])) AND (opcion::text = ANY (ARRAY['operacion'::character varying, 'inversion'::character varying, 'financiamiento'::character varying]::text[])) OR politica::text = 'partidas_no_monetarias'::text AND (opcion::text = ANY (ARRAY['ajustar_en_indirecto'::character varying, 'excluir_del_estado'::character varying, 'bloquear_si_falta_ajuste'::character varying]::text[])) OR politica::text = 'base_ajuste_indirecto'::text AND (opcion::text = ANY (ARRAY['resultado_neto'::character varying, 'resultado_antes_impuestos'::character varying, 'resultado_operativo'::character varying, 'otro_resultado'::character varying]::text[]))", name: "politica_flujo_efectivo_opcion_valida"
    t.check_constraint "tratamiento_base IS NULL OR (tratamiento_base::text = ANY (ARRAY['incluido_en_resultado'::character varying, 'no_incluido_en_resultado'::character varying]::text[]))", name: "politica_flujo_tratamiento_base_valido"
  end

  create_table "politicas_ultimo_costo", force: :cascade do |t|
    t.string "tratamiento_transitoria"
    t.integer "version", null: false
    t.date "vigente_desde", null: false
    t.string "motivo", null: false
    t.string "fuente", null: false
    t.string "sin_fuente", null: false
    t.bigint "cuenta_transitoria_id", null: false
    t.bigint "cuenta_costo_ventas_id", null: false
    t.jsonb "cuentas_snapshot", null: false
    t.string "diferencias", null: false
    t.string "reversas", null: false
    t.string "cierre", null: false
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_politicas_ultimo_costo_on_actor_id"
    t.index ["cuenta_costo_ventas_id"], name: "index_politicas_ultimo_costo_on_cuenta_costo_ventas_id"
    t.index ["cuenta_transitoria_id"], name: "index_politicas_ultimo_costo_on_cuenta_transitoria_id"
    t.index ["version"], name: "index_politicas_ultimo_costo_on_version", unique: true
    t.index ["vigente_desde"], name: "index_politicas_ultimo_costo_on_vigente_desde", unique: true
  end

  create_table "politicas_monedas_extranjeras", force: :cascade do |t|
    t.bigint "configuracion_moneda_extranjera_id", null: false
    t.string "evento_key", limit: 60, null: false
    t.string "fuente_tasa", limit: 40, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "cuenta_ganancia_realizada_id"
    t.bigint "cuenta_perdida_realizada_id"
    t.string "tratamiento_apertura", limit: 40
    t.string "tratamiento_cierre", limit: 40
    t.string "politica_reversa", limit: 40
    t.index ["configuracion_moneda_extranjera_id", "evento_key"], name: "idx_politica_moneda_extranjera_evento", unique: true
    t.index ["configuracion_moneda_extranjera_id"], name: "idx_on_configuracion_moneda_extranjera_id_e36b7fde2b"
    t.index ["cuenta_ganancia_realizada_id"], name: "idx_on_cuenta_ganancia_realizada_id_3dea76b975"
    t.index ["cuenta_perdida_realizada_id"], name: "idx_on_cuenta_perdida_realizada_id_9977840620"
    t.check_constraint "(evento_key::text = ANY (ARRAY['factura_venta'::character varying, 'recibo_ingreso'::character varying, 'pago_suplidor_fx'::character varying, 'conciliacion_bancaria_fx'::character varying]::text[])) AND (fuente_tasa::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying, 'captura_manual'::character varying]::text[])) AND (evento_key::text = 'factura_venta'::text AND cuenta_ganancia_realizada_id IS NULL AND cuenta_perdida_realizada_id IS NULL AND tratamiento_apertura IS NULL AND tratamiento_cierre IS NULL AND politica_reversa IS NULL OR (evento_key::text = ANY (ARRAY['recibo_ingreso'::character varying, 'pago_suplidor_fx'::character varying]::text[])) AND cuenta_ganancia_realizada_id IS NOT NULL AND cuenta_perdida_realizada_id IS NOT NULL AND cuenta_ganancia_realizada_id <> cuenta_perdida_realizada_id AND tratamiento_apertura IS NULL AND tratamiento_cierre IS NULL AND politica_reversa IS NULL OR evento_key::text = 'conciliacion_bancaria_fx'::text AND cuenta_ganancia_realizada_id IS NOT NULL AND cuenta_perdida_realizada_id IS NOT NULL AND cuenta_ganancia_realizada_id <> cuenta_perdida_realizada_id AND (tratamiento_apertura::text = ANY (ARRAY['conservar_libro'::character varying, 'revaluar_apertura'::character varying]::text[])) AND (tratamiento_cierre::text = ANY (ARRAY['bloquear_diferencia'::character varying, 'ajustar_diferencia'::character varying]::text[])) AND (politica_reversa::text = ANY (ARRAY['sin_reversa'::character varying, 'primer_dia_siguiente_periodo'::character varying]::text[])))", name: "politica_moneda_extranjera_valida"
  end

  create_table "producciones", force: :cascade do |t|
    t.bigint "user_id"
    t.integer "numero"
    t.datetime "fecha_equivalente", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "idempotency_key", limit: 128
    t.string "request_fingerprint", limit: 64
    t.index ["idempotency_key"], name: "idx_producciones_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["user_id"], name: "index_producciones_on_user_id"
  end

  create_table "provincias", force: :cascade do |t|
    t.string "nombre"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "codigo"
  end

  create_table "recepciones_compras", force: :cascade do |t|
    t.bigint "suplidor_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["request_key"], name: "index_recepciones_compras_on_request_key", unique: true
    t.index ["suplidor_id"], name: "index_recepciones_compras_on_suplidor_id"
    t.index ["user_id"], name: "index_recepciones_compras_on_user_id"
  end

  create_table "recepciones_compras_detalles", force: :cascade do |t|
    t.bigint "recepcion_compra_id", null: false
    t.bigint "articulo_id", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional", precision: 41, scale: 27, null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["articulo_id"], name: "index_recepciones_compras_detalles_on_articulo_id"
    t.index ["recepcion_compra_id", "articulo_id"], name: "idx_recepcion_compra_articulo", unique: true
    t.index ["recepcion_compra_id"], name: "idx_recepcion_compra_detalles_recepcion"
  end

  create_table "rechazos_cheques_recibidos", force: :cascade do |t|
    t.bigint "cheque_recibido_id", null: false
    t.bigint "configuracion_cheques_recibidos_id", null: false
    t.bigint "reversion_recibo_ingreso_id", null: false
    t.bigint "reversion_liquidacion_deposito_id"
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "motivo", limit: 500, null: false
    t.string "evidencia_bancaria", limit: 500, null: false
    t.string "tratamiento_snapshot", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cheque_recibido_id"], name: "index_rechazos_cheques_recibidos_on_cheque_recibido_id", unique: true
    t.index ["configuracion_cheques_recibidos_id"], name: "idx_rechazo_cheque_config"
    t.index ["request_key"], name: "index_rechazos_cheques_recibidos_on_request_key", unique: true
    t.index ["reversion_liquidacion_deposito_id"], name: "idx_rechazo_cheque_reversion_deposito", unique: true
    t.index ["reversion_recibo_ingreso_id"], name: "idx_on_reversion_recibo_ingreso_id_2acbebf147", unique: true
    t.index ["user_id"], name: "index_rechazos_cheques_recibidos_on_user_id"
    t.check_constraint "tratamiento_snapshot::text = 'revertir_cobro'::text", name: "chk_rechazo_cheque_tratamiento"
  end

  create_table "recibos_ingresos", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "tipo_factura_id"
    t.bigint "cliente_id"
    t.bigint "vehiculo_id"
    t.float "total"
    t.integer "chofer"
    t.string "forma_pago"
    t.integer "numero_recibo"
    t.integer "incidencia"
    t.float "devuelta"
    t.datetime "fecha_equivalente", precision: nil
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.boolean "estado"
    t.float "bruto"
    t.float "mora"
    t.float "balance_cliente"
    t.index ["cliente_id"], name: "index_recibos_ingresos_on_cliente_id"
    t.index ["tipo_factura_id"], name: "index_recibos_ingresos_on_tipo_factura_id"
    t.index ["user_id"], name: "index_recibos_ingresos_on_user_id"
    t.index ["vehiculo_id"], name: "index_recibos_ingresos_on_vehiculo_id"
  end

  create_table "reconocimientos_ventas_electronicas", force: :cascade do |t|
    t.bigint "cabecera_factura_id", null: false
    t.bigint "configuracion_reconocimiento_electronico_id", null: false
    t.bigint "actor_id", null: false
    t.date "fecha_contable", null: false
    t.string "estado", null: false
    t.string "huella", null: false
    t.jsonb "snapshot", default: {}, null: false
    t.datetime "resuelto_at"
    t.string "ultimo_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_reconocimientos_ventas_electronicas_on_actor_id"
    t.index ["cabecera_factura_id"], name: "idx_recon_venta_factura", unique: true
    t.index ["configuracion_reconocimiento_electronico_id"], name: "idx_recon_venta_config"
    t.index ["estado", "fecha_contable"], name: "idx_recon_ventas_estado_fecha"
  end

  create_table "reconsultas_notas_credito_locales", force: :cascade do |t|
    t.bigint "reserva_nota_credito_electronica_local_id", null: false
    t.bigint "actor_id", null: false
    t.string "clave", limit: 128, null: false
    t.string "motivo", limit: 1000, null: false
    t.string "estado_fiscal_previo", null: false
    t.string "encf", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_reconsultas_notas_credito_locales_on_actor_id"
    t.index ["clave"], name: "idx_reconsulta_nota_elec_clave", unique: true
    t.index ["reserva_nota_credito_electronica_local_id"], name: "idx_reconsulta_nota_elec_reserva"
  end

  create_table "reconsultas_reconocimiento_electronico", force: :cascade do |t|
    t.bigint "reconocimiento_venta_electronica_id", null: false
    t.bigint "actor_id", null: false
    t.string "clave", limit: 128, null: false
    t.string "motivo", limit: 1000, null: false
    t.string "estado_fiscal_previo", null: false
    t.string "encf", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_reconsultas_reconocimiento_electronico_on_actor_id"
    t.index ["clave"], name: "idx_reconsulta_recon_clave", unique: true
    t.index ["reconocimiento_venta_electronica_id"], name: "idx_reconsulta_recon_venta"
  end

  create_table "reconsultas_reemplazos_fiscales", force: :cascade do |t|
    t.bigint "reemplazo_fiscal_electronico_id", null: false
    t.bigint "actor_id", null: false
    t.string "clave", limit: 128, null: false
    t.string "motivo", limit: 1000, null: false
    t.string "encf", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_reconsultas_reemplazos_fiscales_on_actor_id"
    t.index ["clave"], name: "idx_reconsulta_reemplazo_clave", unique: true
    t.index ["reemplazo_fiscal_electronico_id"], name: "idx_reconsulta_reemplazo"
  end

  create_table "reemplazos_fiscales_electronicos", force: :cascade do |t|
    t.bigint "factura_origen_id", null: false
    t.bigint "factura_fiscal_id", null: false
    t.bigint "configuracion_reemplazo_fiscal_id", null: false
    t.bigint "actor_id", null: false
    t.string "clave", limit: 128, null: false
    t.string "motivo", limit: 1000, null: false
    t.date "fecha_contable", null: false
    t.string "estado", null: false
    t.string "huella", null: false
    t.jsonb "snapshot", null: false
    t.datetime "resuelto_at"
    t.string "ultimo_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_reemplazos_fiscales_electronicos_on_actor_id"
    t.index ["clave"], name: "index_reemplazos_fiscales_electronicos_on_clave", unique: true
    t.index ["configuracion_reemplazo_fiscal_id"], name: "idx_reemplazo_config"
    t.index ["factura_fiscal_id"], name: "index_reemplazos_fiscales_electronicos_on_factura_fiscal_id", unique: true
    t.index ["factura_origen_id"], name: "idx_reemplazo_origen_vigente", unique: true, where: "((estado)::text = ANY ((ARRAY['pendiente'::character varying, 'aplicado'::character varying])::text[]))"
    t.index ["factura_origen_id"], name: "index_reemplazos_fiscales_electronicos_on_factura_origen_id"
  end

  create_table "reglas_flujo_efectivo", force: :cascade do |t|
    t.bigint "configuracion_flujo_efectivo_id", null: false
    t.string "selector_tipo", limit: 30, null: false
    t.string "fuente", limit: 120
    t.string "evento", limit: 100
    t.string "rol", limit: 100
    t.bigint "cuenta_contable_id"
    t.string "actividad", limit: 30, null: false
    t.string "rubro", limit: 100, null: false
    t.integer "orden", null: false
    t.string "ajuste_indirecto", limit: 30
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "plantilla_key"
    t.integer "plantilla_version"
    t.string "politica_key", limit: 60
    t.string "clase_ajuste", limit: 40
    t.boolean "cuenta_dedicada"
    t.string "actividad_destino", limit: 20
    t.index "configuracion_flujo_efectivo_id, lower((actividad)::text), lower((rubro)::text)", name: "idx_regla_flujo_manual_rubro_unico", unique: true, where: "((selector_tipo)::text = 'manual'::text)"
    t.index ["configuracion_flujo_efectivo_id", "cuenta_contable_id"], name: "idx_regla_flujo_cuenta_selector_unico", unique: true, where: "((selector_tipo)::text = 'cuenta_contable'::text)"
    t.index ["configuracion_flujo_efectivo_id", "fuente", "evento", "rol", "plantilla_key", "plantilla_version"], name: "idx_regla_flujo_evento_version_unico", unique: true, where: "(((selector_tipo)::text = 'evento'::text) AND (plantilla_key IS NOT NULL) AND (plantilla_version IS NOT NULL))"
    t.index ["configuracion_flujo_efectivo_id", "fuente", "evento", "rol"], name: "idx_regla_flujo_evento_legacy_unico", unique: true, where: "(((selector_tipo)::text = 'evento'::text) AND (plantilla_key IS NULL) AND (plantilla_version IS NULL))"
    t.index ["configuracion_flujo_efectivo_id", "orden"], name: "idx_regla_flujo_orden_unico", unique: true
    t.index ["configuracion_flujo_efectivo_id", "politica_key"], name: "idx_reglas_flujo_politica_key", where: "(politica_key IS NOT NULL)"
    t.index ["configuracion_flujo_efectivo_id"], name: "index_reglas_flujo_efectivo_on_configuracion_flujo_efectivo_id"
    t.index ["cuenta_contable_id"], name: "index_reglas_flujo_efectivo_on_cuenta_contable_id"
    t.check_constraint "(actividad::text = ANY (ARRAY['operacion'::character varying, 'inversion'::character varying, 'financiamiento'::character varying, 'transferencia_interna'::character varying]::text[])) AND length(TRIM(BOTH FROM rubro)) > 0 AND orden > 0 AND (ajuste_indirecto IS NULL OR (ajuste_indirecto::text = ANY (ARRAY['mantener_signo'::character varying, 'invertir_signo'::character varying, 'sin_ajuste'::character varying]::text[]))) AND (selector_tipo::text = 'evento'::text AND ajuste_indirecto IS NULL OR selector_tipo::text = 'cuenta_contable'::text AND actividad::text = 'operacion'::text AND ajuste_indirecto IS NOT NULL OR selector_tipo::text = 'manual'::text AND (actividad::text = ANY (ARRAY['operacion'::character varying, 'inversion'::character varying, 'financiamiento'::character varying]::text[])) AND ajuste_indirecto IS NULL) AND (actividad::text <> 'transferencia_interna'::text OR selector_tipo::text = 'evento'::text)", name: "regla_flujo_efectivo_campos_validos"
    t.check_constraint "(clase_ajuste::text = ANY (ARRAY['partida_no_monetaria'::character varying, 'reclasificacion_politica'::character varying, 'saldo_devengado_politica'::character varying, 'reclasificacion_no_operativa'::character varying]::text[])) AND cuenta_dedicada IS TRUE OR (clase_ajuste::text <> ALL (ARRAY['partida_no_monetaria'::character varying, 'reclasificacion_politica'::character varying, 'saldo_devengado_politica'::character varying, 'reclasificacion_no_operativa'::character varying]::text[])) AND cuenta_dedicada IS NULL OR clase_ajuste IS NULL AND cuenta_dedicada IS NULL", name: "regla_flujo_cuenta_dedicada_consistente"
    t.check_constraint "(clase_ajuste::text = ANY (ARRAY['reclasificacion_politica'::character varying, 'saldo_devengado_politica'::character varying]::text[])) AND politica_key IS NOT NULL OR (clase_ajuste::text <> ALL (ARRAY['reclasificacion_politica'::character varying, 'saldo_devengado_politica'::character varying]::text[])) AND politica_key IS NULL OR clase_ajuste IS NULL", name: "regla_flujo_clase_politica_consistente"
    t.check_constraint "clase_ajuste IS NULL OR selector_tipo::text = 'cuenta_contable'::text AND (clase_ajuste::text = ANY (ARRAY['capital_trabajo'::character varying, 'partida_no_monetaria'::character varying, 'reclasificacion_politica'::character varying, 'saldo_devengado_politica'::character varying, 'reclasificacion_no_operativa'::character varying, 'sin_ajuste'::character varying]::text[]))", name: "regla_flujo_clase_ajuste_valida"
    t.check_constraint "clase_ajuste::text = 'reclasificacion_no_operativa'::text AND actividad_destino IS NOT NULL AND (actividad_destino::text = ANY (ARRAY['inversion'::character varying, 'financiamiento'::character varying]::text[])) AND cuenta_dedicada IS TRUE AND politica_key IS NULL AND ajuste_indirecto IS NULL OR clase_ajuste::text IS DISTINCT FROM 'reclasificacion_no_operativa'::text AND actividad_destino IS NULL", name: "regla_flujo_actividad_destino_consistente"
    t.check_constraint "politica_key IS NULL OR (politica_key::text = ANY (ARRAY['intereses_recibidos'::character varying, 'intereses_pagados'::character varying, 'dividendos_recibidos'::character varying, 'dividendos_pagados'::character varying]::text[])) AND ((selector_tipo::text = ANY (ARRAY['evento'::character varying, 'manual'::character varying]::text[])) OR selector_tipo::text = 'cuenta_contable'::text AND (clase_ajuste::text = ANY (ARRAY['reclasificacion_politica'::character varying, 'saldo_devengado_politica'::character varying]::text[])))", name: "regla_flujo_politica_key_valida"
    t.check_constraint "selector_tipo::text = 'evento'::text AND cuenta_contable_id IS NULL AND length(TRIM(BOTH FROM COALESCE(fuente, ''::character varying))) > 0 AND length(TRIM(BOTH FROM COALESCE(evento, ''::character varying))) > 0 AND length(TRIM(BOTH FROM COALESCE(rol, ''::character varying))) > 0 AND (plantilla_key IS NULL AND plantilla_version IS NULL OR length(TRIM(BOTH FROM plantilla_key)) > 0 AND plantilla_version IS NOT NULL AND plantilla_version > 0) OR selector_tipo::text = 'cuenta_contable'::text AND cuenta_contable_id IS NOT NULL AND fuente IS NULL AND evento IS NULL AND rol IS NULL AND plantilla_key IS NULL AND plantilla_version IS NULL OR selector_tipo::text = 'manual'::text AND cuenta_contable_id IS NULL AND fuente IS NULL AND evento IS NULL AND rol IS NULL AND plantilla_key IS NULL AND plantilla_version IS NULL", name: "regla_flujo_efectivo_selector_exacto"
  end

  create_table "reservas_conversiones_informativas", force: :cascade do |t|
    t.bigint "origen_id", null: false
    t.bigint "destino_id", null: false
    t.bigint "configuracion_conversion_informativa_id", null: false
    t.bigint "reconocimiento_venta_electronica_id", null: false
    t.jsonb "snapshot", null: false
    t.string "huella", null: false
    t.string "estado", default: "pendiente", null: false
    t.datetime "resuelto_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_conversion_informativa_id"], name: "idx_res_conversion_info_config"
    t.index ["destino_id"], name: "index_reservas_conversiones_informativas_on_destino_id", unique: true
    t.index ["origen_id"], name: "idx_res_conversion_info_origen_pendiente", unique: true, where: "((estado)::text = 'pendiente'::text)"
    t.index ["origen_id"], name: "index_reservas_conversiones_informativas_on_origen_id"
    t.index ["reconocimiento_venta_electronica_id"], name: "idx_res_conversion_info_recon", unique: true
  end

  create_table "reservas_notas_credito_electronicas_locales", force: :cascade do |t|
    t.bigint "nota_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "configuracion_reconocimiento_nota_credito_id", null: false
    t.bigint "actor_id", null: false
    t.date "fecha_contable", null: false
    t.string "estado", null: false
    t.jsonb "snapshot", default: {}, null: false
    t.string "huella", null: false
    t.datetime "resuelto_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_reservas_notas_credito_electronicas_locales_on_actor_id"
    t.index ["cabecera_factura_id"], name: "idx_res_nota_elec_factura"
    t.index ["configuracion_reconocimiento_nota_credito_id"], name: "idx_res_nota_elec_config"
    t.index ["estado", "fecha_contable"], name: "idx_res_nota_elec_estado_fecha"
    t.index ["nota_id"], name: "idx_res_nota_elec_nota", unique: true
  end

  create_table "retenciones_aplicadas_contables", force: :cascade do |t|
    t.bigint "evidencia_fiscal_id", null: false
    t.bigint "cabecera_factura_id", null: false
    t.bigint "detalle_asiento_factura_id", null: false
    t.bigint "cuenta_contable_documento_id", null: false
    t.bigint "cuenta_contable_retencion_id", null: false
    t.bigint "usuario_id", null: false
    t.string "tipo_tercero", null: false
    t.string "tipo", null: false
    t.string "tercero_type", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "tercero_id", null: false
    t.string "codigo_isr"
    t.date "fecha_efectiva", null: false
    t.decimal "monto", precision: 18, scale: 2, null: false
    t.decimal "saldo_documento_anterior", precision: 18, scale: 2, null: false
    t.decimal "saldo_documento_posterior", precision: 18, scale: 2, null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "index_retenciones_aplicadas_contables_on_cabecera_factura_id"
    t.index ["cuenta_contable_documento_id"], name: "idx_retencion_cuenta_documento"
    t.index ["cuenta_contable_retencion_id"], name: "idx_retencion_cuenta_fiscal"
    t.index ["detalle_asiento_factura_id"], name: "idx_retencion_detalle_factura"
    t.index ["evidencia_fiscal_id"], name: "index_retenciones_aplicadas_contables_on_evidencia_fiscal_id"
    t.index ["request_key"], name: "idx_retencion_aplicada_request", unique: true
    t.index ["usuario_id"], name: "index_retenciones_aplicadas_contables_on_usuario_id"
    t.check_constraint "(tipo_tercero::text = ANY (ARRAY['cliente'::character varying, 'suplidor'::character varying]::text[])) AND (tipo::text = ANY (ARRAY['itbis'::character varying, 'isr'::character varying]::text[])) AND monto > 0::numeric AND (saldo_documento_anterior - monto) = saldo_documento_posterior AND saldo_documento_posterior >= 0::numeric", name: "chk_retencion_aplicada_importes"
  end

  create_table "retenciones_fiscales", force: :cascade do |t|
    t.bigint "evidencia_fiscal_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.bigint "reversa_de_id"
    t.string "tipo", null: false
    t.string "codigo_isr"
    t.date "fecha", null: false
    t.decimal "monto", precision: 20, scale: 6, null: false
    t.jsonb "linea_snapshot", null: false
    t.text "motivo"
    t.bigint "actor_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_retenciones_fiscales_on_actor_id"
    t.index ["detalle_asiento_contable_id"], name: "index_retenciones_fiscales_on_detalle_asiento_contable_id", unique: true
    t.index ["evidencia_fiscal_id"], name: "index_retenciones_fiscales_on_evidencia_fiscal_id"
    t.index ["reversa_de_id"], name: "index_retenciones_fiscales_on_reversa_de_id", unique: true
  end

  create_table "revaluaciones_auxiliares_fx", force: :cascade do |t|
    t.bigint "configuracion_revaluacion_auxiliar_fx_id", null: false
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "divisa_funcional_id", null: false
    t.bigint "reversa_de_id"
    t.bigint "actor_id", null: false
    t.date "fecha", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "motivo"
    t.jsonb "snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_revaluaciones_auxiliares_fx_on_actor_id"
    t.index ["configuracion_revaluacion_auxiliar_fx_id"], name: "idx_reval_fx_config"
    t.index ["divisa_funcional_id"], name: "idx_reval_fx_funcional"
    t.index ["fecha"], name: "idx_reval_fx_fecha"
    t.index ["periodo_fiscal_id"], name: "index_revaluaciones_auxiliares_fx_on_periodo_fiscal_id"
    t.index ["request_key"], name: "idx_reval_fx_request", unique: true
    t.index ["reversa_de_id"], name: "idx_reval_fx_reversa_unica", unique: true
  end

  create_table "reversiones_ajustes_cobros_contables", force: :cascade do |t|
    t.bigint "ajuste_cobro_contable_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "motivo", null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ajuste_cobro_contable_id"], name: "idx_reversion_ajuste_cobro", unique: true
    t.index ["request_key"], name: "idx_reversion_ajuste_cobro_request", unique: true
    t.index ["usuario_id"], name: "index_reversiones_ajustes_cobros_contables_on_usuario_id"
  end

  create_table "reversiones_ajustes_existencia_iniciales", force: :cascade do |t|
    t.bigint "ajuste_existencia_inicial_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ajuste_existencia_inicial_id"], name: "idx_on_ajuste_existencia_inicial_id_e5fdf22fcf", unique: true
    t.index ["request_key"], name: "idx_reversiones_ajuste_inicial_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_ajustes_existencia_iniciales_on_user_id"
  end

  create_table "reversiones_ajustes_inventario", force: :cascade do |t|
    t.bigint "ajuste_inventario_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ajuste_inventario_id"], name: "index_reversiones_ajustes_inventario_on_ajuste_inventario_id", unique: true
    t.index ["request_key"], name: "idx_reversion_ajuste_inv_request", unique: true
    t.index ["user_id"], name: "index_reversiones_ajustes_inventario_on_user_id"
  end

  create_table "reversiones_anticipos_contables", force: :cascade do |t|
    t.bigint "anticipo_contable_id", null: false
    t.bigint "aplicacion_anticipo_contable_id"
    t.bigint "devolucion_anticipo_contable_id"
    t.boolean "revierte_origen", default: false, null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "motivo", null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["anticipo_contable_id"], name: "idx_reversion_anticipo_origen", unique: true, where: "revierte_origen"
    t.index ["anticipo_contable_id"], name: "index_reversiones_anticipos_contables_on_anticipo_contable_id"
    t.index ["aplicacion_anticipo_contable_id"], name: "idx_reversion_anticipo_aplicacion", unique: true
    t.index ["devolucion_anticipo_contable_id"], name: "idx_reversion_anticipo_devolucion", unique: true
    t.index ["request_key"], name: "idx_reversion_anticipo_request", unique: true
    t.index ["usuario_id"], name: "index_reversiones_anticipos_contables_on_usuario_id"
    t.check_constraint "(\nCASE\n    WHEN revierte_origen THEN 1\n    ELSE 0\nEND +\nCASE\n    WHEN aplicacion_anticipo_contable_id IS NOT NULL THEN 1\n    ELSE 0\nEND +\nCASE\n    WHEN devolucion_anticipo_contable_id IS NOT NULL THEN 1\n    ELSE 0\nEND) = 1", name: "chk_reversion_anticipo_destino"
  end

  create_table "reversiones_asignaciones_regularizacion_faltantes", force: :cascade do |t|
    t.bigint "asignacion_regularizacion_faltante_id", null: false
    t.bigint "asignacion_faltante_nota_credito_id", null: false
    t.bigint "movimiento_fisico_id"
    t.bigint "movimiento_wac_id"
    t.bigint "contabilizacion_automatica_id"
    t.bigint "cabeza_asiento_contable_id"
    t.bigint "cuenta_contable_inventario_id"
    t.bigint "cuenta_contable_costo_ventas_id"
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.date "fecha_nota_snapshot", null: false
    t.string "estado", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional_snapshot", precision: 41, scale: 27, null: false
    t.decimal "valor_wac_snapshot", precision: 24, scale: 8, null: false
    t.decimal "valor_funcional_cogs_snapshot", precision: 20, scale: 6, null: false
    t.boolean "contabilidad_habilitada_snapshot", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "cuenta_comun_inventario_snapshot"
    t.string "entidad_type_inventario_snapshot"
    t.bigint "entidad_id_inventario_snapshot"
    t.boolean "cuenta_comun_cogs_snapshot"
    t.string "entidad_type_cogs_snapshot"
    t.bigint "entidad_id_cogs_snapshot"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_on_asignacion_faltante_nota_credito_id_a4f47fa185"
    t.index ["asignacion_faltante_nota_credito_id"], name: "idx_rev_asig_regularizacion_nc_unica", unique: true
    t.index ["asignacion_regularizacion_faltante_id"], name: "idx_on_asignacion_regularizacion_faltante_id_830b013074"
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_82efd413ef"
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_c1039c3f26"
    t.index ["cuenta_contable_costo_ventas_id"], name: "idx_on_cuenta_contable_costo_ventas_id_8a52b98bf4"
    t.index ["cuenta_contable_inventario_id"], name: "idx_on_cuenta_contable_inventario_id_c556c083c8"
    t.index ["movimiento_fisico_id"], name: "idx_rev_asig_regularizacion_fisico_unico", unique: true, where: "(movimiento_fisico_id IS NOT NULL)"
    t.index ["movimiento_wac_id"], name: "idx_rev_asig_regularizacion_wac_unico", unique: true, where: "(movimiento_wac_id IS NOT NULL)"
    t.index ["request_key"], name: "idx_rev_asig_regularizacion_request", unique: true
    t.index ["user_id"], name: "idx_on_user_id_6e62c4fa85"
    t.check_constraint "cantidad_base > 0::numeric AND costo_unitario_funcional_snapshot >= 0::numeric AND valor_wac_snapshot >= 0::numeric AND valor_funcional_cogs_snapshot >= 0::numeric", name: "rev_asig_regularizacion_importes_validos"
    t.check_constraint "estado::text = 'pendiente'::text AND movimiento_fisico_id IS NULL AND movimiento_wac_id IS NULL AND contabilizacion_automatica_id IS NULL AND cabeza_asiento_contable_id IS NULL AND (contabilidad_habilitada_snapshot = true AND valor_funcional_cogs_snapshot > 0::numeric AND cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL OR contabilidad_habilitada_snapshot = false AND valor_funcional_cogs_snapshot = 0::numeric AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL) OR estado::text = 'sellada'::text AND movimiento_fisico_id IS NOT NULL AND movimiento_wac_id IS NOT NULL AND (contabilidad_habilitada_snapshot = true AND valor_funcional_cogs_snapshot > 0::numeric AND contabilizacion_automatica_id IS NOT NULL AND cabeza_asiento_contable_id IS NOT NULL AND cuenta_contable_inventario_id IS NOT NULL AND cuenta_contable_costo_ventas_id IS NOT NULL OR contabilidad_habilitada_snapshot = false AND valor_funcional_cogs_snapshot = 0::numeric AND contabilizacion_automatica_id IS NULL AND cabeza_asiento_contable_id IS NULL AND cuenta_contable_inventario_id IS NULL AND cuenta_contable_costo_ventas_id IS NULL)", name: "rev_asig_regularizacion_snapshot_coherente"
    t.check_constraint "estado::text = ANY (ARRAY['pendiente'::character varying, 'sellada'::character varying]::text[])", name: "rev_asig_regularizacion_estado_valido"
    t.check_constraint "valor_funcional_cogs_snapshot = 0::numeric OR valor_funcional_cogs_snapshot = round(valor_funcional_cogs_snapshot, 6)", name: "rev_asig_regularizacion_gl_precision"
  end

  create_table "reversiones_cabeceras_conduces", force: :cascade do |t|
    t.bigint "cabecera_conduce_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_conduce_id"], name: "idx_reversiones_conduces_cabecera", unique: true
    t.index ["request_key"], name: "idx_reversiones_conduces_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_cabeceras_conduces_on_user_id"
  end

  create_table "reversiones_conciliaciones_bancarias", force: :cascade do |t|
    t.bigint "conciliacion_bancaria_id", null: false
    t.bigint "user_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.string "request_key", limit: 128, null: false
    t.string "request_fingerprint", limit: 64, null: false
    t.date "fecha_efectiva", null: false
    t.string "motivo", limit: 500, null: false
    t.string "plantilla_key", limit: 100, null: false
    t.integer "plantilla_version", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_00b445498d"
    t.index ["conciliacion_bancaria_id"], name: "idx_on_conciliacion_bancaria_id_ff660248a0", unique: true
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_6eaafc7b1e"
    t.index ["request_key"], name: "idx_reversion_conciliacion_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_conciliaciones_bancarias_on_user_id"
  end

  create_table "reversiones_facturas_recepciones_compras", force: :cascade do |t|
    t.bigint "cabecera_factura_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabecera_factura_id"], name: "idx_rev_factura_recepcion", unique: true
    t.index ["request_key"], name: "idx_rev_factura_recepcion_request", unique: true
    t.index ["user_id"], name: "index_reversiones_facturas_recepciones_compras_on_user_id"
  end

  create_table "reversiones_liquidaciones_contables_cheques", force: :cascade do |t|
    t.bigint "liquidacion_contable_cheque_id", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.string "motivo", null: false
    t.string "evidencia_reverso_bancario", null: false
    t.date "fecha_efectiva", null: false
    t.bigint "user_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_c8611b6259"
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_3a38dd8ee2"
    t.index ["contabilizacion_automatica_id"], name: "idx_reversion_liquidacion_cheque_posting", unique: true
    t.index ["liquidacion_contable_cheque_id"], name: "idx_on_liquidacion_contable_cheque_id_a08e5c05cc"
    t.index ["liquidacion_contable_cheque_id"], name: "idx_reversion_liquidacion_cheque_unica", unique: true
    t.index ["request_key"], name: "idx_reversion_liquidacion_cheque_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_liquidaciones_contables_cheques_on_user_id"
    t.check_constraint "length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0 AND length(TRIM(BOTH FROM motivo)) > 0 AND length(TRIM(BOTH FROM evidencia_reverso_bancario)) > 0", name: "reversion_liquidacion_cheque_audit_valido"
  end

  create_table "reversiones_liquidaciones_depositos", force: :cascade do |t|
    t.bigint "liquidacion_deposito_id", null: false
    t.bigint "user_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "motivo", limit: 500, null: false
    t.string "evidencia_reverso_bancario", limit: 500, null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "snapshot_monetario", default: {}, null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_87347bf13f"
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_4871b69f6c"
    t.index ["liquidacion_deposito_id"], name: "idx_reversion_liq_deposito_unique", unique: true
    t.index ["request_key"], name: "idx_reversiones_liq_depositos_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_liquidaciones_depositos_on_user_id"
  end

  create_table "reversiones_liquidaciones_tarjetas", force: :cascade do |t|
    t.bigint "liquidacion_tarjeta_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.text "evidencia", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["liquidacion_tarjeta_id"], name: "idx_on_liquidacion_tarjeta_id_1dd7071c42", unique: true
    t.index ["request_key"], name: "idx_reversa_tarjeta_key", unique: true
    t.index ["usuario_id"], name: "index_reversiones_liquidaciones_tarjetas_on_usuario_id"
  end

  create_table "reversiones_liquidaciones_transferencias", force: :cascade do |t|
    t.bigint "liquidacion_transferencia_id", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.string "motivo", null: false
    t.string "evidencia_reverso_bancario", null: false
    t.date "fecha_efectiva", null: false
    t.bigint "user_id", null: false
    t.bigint "contabilizacion_automatica_id", null: false
    t.bigint "cabeza_asiento_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_on_cabeza_asiento_contable_id_d37f640ba5"
    t.index ["contabilizacion_automatica_id"], name: "idx_on_contabilizacion_automatica_id_4d57a93d11"
    t.index ["contabilizacion_automatica_id"], name: "idx_reversion_liquidacion_transferencia_posting", unique: true
    t.index ["liquidacion_transferencia_id"], name: "idx_on_liquidacion_transferencia_id_b8f12dc678"
    t.index ["liquidacion_transferencia_id"], name: "idx_reversion_liquidacion_transferencia_unica", unique: true
    t.index ["request_key"], name: "idx_reversion_liquidacion_transferencia_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_liquidaciones_transferencias_on_user_id"
    t.check_constraint "length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0 AND length(TRIM(BOTH FROM motivo)) > 0 AND length(TRIM(BOTH FROM evidencia_reverso_bancario)) > 0", name: "reversion_liquidacion_transferencia_audit_valido"
  end

  create_table "reversiones_notas_credito_compras", force: :cascade do |t|
    t.bigint "nota_credito_compra_id", null: false
    t.bigint "contabilizacion_automatica_original_id", null: false
    t.bigint "contabilizacion_automatica_reversa_id", null: false
    t.bigint "cabeza_asiento_original_id", null: false
    t.bigint "cabeza_asiento_reverso_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "motivo", limit: 1000, null: false
    t.string "request_key", limit: 180, null: false
    t.string "request_fingerprint", limit: 128, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_original_id"], name: "idx_rev_ncc_fx_asiento_orig"
    t.index ["cabeza_asiento_reverso_id"], name: "idx_rev_ncc_fx_asiento_rev", unique: true
    t.index ["contabilizacion_automatica_original_id"], name: "idx_rev_ncc_fx_contab_orig"
    t.index ["contabilizacion_automatica_reversa_id"], name: "idx_rev_ncc_fx_contab_rev", unique: true
    t.index ["nota_credito_compra_id"], name: "idx_rev_ncc_fx_nota_unica", unique: true
    t.index ["request_key"], name: "idx_rev_ncc_fx_request", unique: true
    t.index ["user_id"], name: "index_reversiones_notas_credito_compras_on_user_id"
    t.check_constraint "length(TRIM(BOTH FROM motivo)) > 0 AND length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0", name: "rev_ncc_fx_snapshot_valido"
  end

  create_table "reversiones_pago_aperturas", force: :cascade do |t|
    t.bigint "pago_factura_id", null: false
    t.bigint "contabilizacion_automatica_original_id", null: false
    t.bigint "cabeza_asiento_reverso_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_reverso_id"], name: "idx_rev_ap_asiento", unique: true
    t.index ["contabilizacion_automatica_original_id"], name: "idx_rev_ap_evento"
    t.index ["pago_factura_id"], name: "idx_rev_ap_pago", unique: true
    t.index ["request_key"], name: "index_reversiones_pago_aperturas_on_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_pago_aperturas_on_user_id"
  end

  create_table "reversiones_pago_factura_divisas", force: :cascade do |t|
    t.bigint "pago_factura_id", null: false
    t.bigint "contabilizacion_automatica_original_id", null: false
    t.bigint "contabilizacion_automatica_reversa_id", null: false
    t.bigint "cabeza_asiento_original_id", null: false
    t.bigint "cabeza_asiento_reverso_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "motivo", limit: 1000, null: false
    t.string "request_key", limit: 180, null: false
    t.string "request_fingerprint", limit: 128, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_original_id"], name: "idx_reversion_cxp_fx_asiento_orig"
    t.index ["cabeza_asiento_reverso_id"], name: "idx_reversion_cxp_fx_asiento_rev", unique: true
    t.index ["contabilizacion_automatica_original_id"], name: "idx_reversion_cxp_fx_contab_orig"
    t.index ["contabilizacion_automatica_reversa_id"], name: "idx_reversion_cxp_fx_contab_rev", unique: true
    t.index ["pago_factura_id"], name: "idx_reversion_cxp_fx_pago_unica", unique: true
    t.index ["request_key"], name: "idx_reversion_cxp_fx_request", unique: true
    t.index ["user_id"], name: "index_reversiones_pago_factura_divisas_on_user_id"
    t.check_constraint "length(TRIM(BOTH FROM motivo)) > 0 AND length(TRIM(BOTH FROM request_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0", name: "reversion_cxp_fx_snapshot_valido"
  end

  create_table "reversiones_pagos_contables", force: :cascade do |t|
    t.bigint "pago_factura_id", null: false
    t.bigint "contabilizacion_original_id", null: false
    t.bigint "cabeza_asiento_reverso_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_reverso_id"], name: "idx_rev_pago_contable_asiento", unique: true
    t.index ["contabilizacion_original_id"], name: "idx_rev_pago_contable_evento"
    t.index ["pago_factura_id"], name: "idx_rev_pago_contable", unique: true
    t.index ["request_key"], name: "index_reversiones_pagos_contables_on_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_pagos_contables_on_user_id"
  end

  create_table "reversiones_producciones", force: :cascade do |t|
    t.bigint "produccion_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "motivo", limit: 1000, null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["produccion_id"], name: "index_reversiones_producciones_on_produccion_id", unique: true
    t.index ["request_key"], name: "index_reversiones_producciones_on_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_producciones_on_user_id"
  end

  create_table "reversiones_recepciones_compras", force: :cascade do |t|
    t.bigint "recepcion_compra_id", null: false
    t.bigint "user_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recepcion_compra_id"], name: "idx_rev_recepcion_compra", unique: true
    t.index ["request_key"], name: "idx_rev_recepcion_request", unique: true
    t.index ["user_id"], name: "index_reversiones_recepciones_compras_on_user_id"
  end

  create_table "reversiones_recibos_ingresos", force: :cascade do |t|
    t.bigint "recibos_ingreso_id", null: false
    t.bigint "contabilizacion_automatica_original_id", null: false
    t.bigint "cabeza_asiento_original_id", null: false
    t.bigint "cabeza_asiento_reverso_id", null: false
    t.date "fecha_efectiva", null: false
    t.text "motivo", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_original_id"], name: "idx_reversiones_recibos_asiento_original"
    t.index ["cabeza_asiento_reverso_id"], name: "idx_reversiones_recibos_asiento_reverso", unique: true
    t.index ["contabilizacion_automatica_original_id"], name: "idx_reversiones_recibos_evento", unique: true
    t.index ["recibos_ingreso_id"], name: "idx_reversiones_recibos_recibo", unique: true
    t.index ["request_key"], name: "idx_reversiones_recibos_request_key", unique: true
    t.index ["user_id"], name: "index_reversiones_recibos_ingresos_on_user_id"
  end

  create_table "reversiones_retenciones_aplicadas_contables", force: :cascade do |t|
    t.bigint "retencion_aplicada_contable_id", null: false
    t.bigint "usuario_id", null: false
    t.date "fecha_efectiva", null: false
    t.string "request_key", null: false
    t.string "request_fingerprint", null: false
    t.text "motivo", null: false
    t.text "evidencia", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["request_key"], name: "idx_reversion_retencion_request", unique: true
    t.index ["retencion_aplicada_contable_id"], name: "idx_reversion_retencion_origen", unique: true
    t.index ["usuario_id"], name: "idx_on_usuario_id_489da404e2"
  end

  create_table "presentaciones_fiscales", force: :cascade do |t|
    t.bigint "declaracion_fiscal_id", null: false
    t.bigint "actor_id", null: false
    t.string "formato", null: false
    t.date "fecha_presentacion", null: false
    t.string "referencia", null: false
    t.string "huella_declaracion", null: false
    t.string "huella_archivo", null: false
    t.binary "archivo", null: false
    t.string "huella_acuse", null: false
    t.binary "acuse_pdf", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_presentaciones_fiscales_on_actor_id"
    t.index ["declaracion_fiscal_id"], name: "index_presentaciones_fiscales_on_declaracion_fiscal_id"
    t.index ["declaracion_fiscal_id", "formato"], name: "idx_presentacion_fiscal_version_formato", unique: true
    t.check_constraint "formato::text = ANY (ARRAY['606'::character varying, '607'::character varying]::text[])", name: "presentacion_fiscal_formato"
  end

  create_table "roles", force: :cascade do |t|
    t.string "nombre"
    t.string "descripcion"
    t.string "ruta_defecto"
    t.boolean "estado"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "key"
    t.index ["nombre", "descripcion", "estado"], name: "index_roles_on_nombre_and_descripcion_and_estado", unique: true, where: "(estado = true)"
  end

  create_table "roles_permisos_acciones", force: :cascade do |t|
    t.bigint "role_id", null: false
    t.bigint "permiso_accion_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["permiso_accion_id"], name: "index_roles_permisos_acciones_on_permiso_accion_id"
    t.index ["role_id", "permiso_accion_id"], name: "index_roles_permisos_acciones_on_role_id_and_permiso_accion_id"
    t.index ["role_id"], name: "index_roles_permisos_acciones_on_role_id"
  end

  create_table "saldos_inventario_valorizados", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, default: "0.0", null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, default: "0.0", null: false
    t.decimal "costo_promedio_funcional", precision: 26, scale: 12, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["articulo_id"], name: "idx_saldos_inventario_valorizados_articulo", unique: true
    t.index ["articulo_id"], name: "index_saldos_inventario_valorizados_on_articulo_id"
  end

  create_table "secuencia_comprobantes", force: :cascade do |t|
    t.bigint "tipo_factura_id"
    t.bigint "secuencia"
    t.bigint "desde"
    t.bigint "hasta"
    t.datetime "fecha_compra", precision: nil
    t.datetime "fecha_valida", precision: nil
    t.boolean "estado"
    t.boolean "usado"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "referencia"
    t.index ["tipo_factura_id"], name: "index_secuencia_comprobantes_on_tipo_factura_id"
  end

  create_table "secuencia_documentos", force: :cascade do |t|
    t.string "origen_secuencia_type", null: false
    t.bigint "origen_secuencia_id", null: false
    t.integer "secuencia", default: 1
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["origen_secuencia_type", "origen_secuencia_id"], name: "index_secuencia_documentos_on_origen_secuencia"
  end

  create_table "secuencia_facturas", force: :cascade do |t|
    t.bigint "tipo_factura_id"
    t.integer "secuencia"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["tipo_factura_id"], name: "index_secuencia_facturas_on_tipo_factura_id", unique: true
  end

  create_table "solicitudes_contables_pendientes", force: :cascade do |t|
    t.bigint "usuario_id", null: false
    t.string "idempotency_key", null: false
    t.string "fingerprint", null: false
    t.string "payload_fingerprint", null: false
    t.string "estado", null: false
    t.jsonb "payload", null: false
    t.date "fecha", null: false
    t.text "ultimo_error"
    t.bigint "cabecera_factura_id"
    t.datetime "resuelta_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "tipo_origen", default: "venta", null: false
    t.bigint "recibos_ingreso_id"
    t.index ["cabecera_factura_id"], name: "index_solicitudes_contables_pendientes_on_cabecera_factura_id"
    t.index ["idempotency_key"], name: "idx_solicitud_contable_key", unique: true
    t.index ["recibos_ingreso_id"], name: "idx_solicitud_recibo"
    t.index ["usuario_id"], name: "index_solicitudes_contables_pendientes_on_usuario_id"
    t.check_constraint "estado::text = ANY (ARRAY['pendiente'::character varying, 'resuelta'::character varying]::text[])", name: "chk_solicitud_contable_estado"
    t.check_constraint "tipo_origen::text = ANY (ARRAY['venta'::character varying, 'recibo'::character varying]::text[])", name: "chk_solicitud_tipo_origen"
  end

  create_table "sub_tipo_articulos", force: :cascade do |t|
    t.bigint "tipo_articulo_id", null: false
    t.string "descripcion"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["tipo_articulo_id"], name: "index_sub_tipo_articulos_on_tipo_articulo_id"
  end

  create_table "suplidores", force: :cascade do |t|
    t.string "nombre"
    t.string "telefono"
    t.string "direccion"
    t.string "email"
    t.boolean "estado"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.bigint "divisa_id"
    t.index "immutable_unaccent((direccion)::text) gin_trgm_ops", name: "index_suplidores_on_unaccent_direccion_trgm", using: :gin
    t.index "immutable_unaccent((email)::text) gin_trgm_ops", name: "index_suplidores_on_unaccent_email_trgm", using: :gin
    t.index "immutable_unaccent((nombre)::text) gin_trgm_ops", name: "index_suplidores_on_unaccent_nombre_trgm", using: :gin
    t.index ["divisa_id"], name: "index_suplidores_on_divisa_id"
    t.index ["nombre"], name: "index_suplidores_on_nombre"
  end

  create_table "tasas_de_cambio", force: :cascade do |t|
    t.bigint "divisa_id", null: false
    t.bigint "user_id"
    t.bigint "last_user_update_id"
    t.date "fecha_equivalente"
    t.float "valor", default: 0.0
    t.integer "secuencia", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["divisa_id"], name: "index_tasas_de_cambio_on_divisa_id"
    t.index ["last_user_update_id"], name: "index_tasas_de_cambio_on_last_user_update_id"
    t.index ["user_id"], name: "index_tasas_de_cambio_on_user_id"
  end

  create_table "tenders_pago_factura_divisas", force: :cascade do |t|
    t.bigint "pago_factura_id", null: false
    t.bigint "metodo_de_pago_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.bigint "configuracion_moneda_extranjera_id", null: false
    t.bigint "divisa_funcional_id", null: false
    t.bigint "cuenta_bancaria_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.bigint "detalle_asiento_contable_id", null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.string "divisa_funcional_codigo_snapshot", limit: 30, null: false
    t.string "cuenta_contable_codigo_snapshot", limit: 100, null: false
    t.bigint "banco_id_snapshot", null: false
    t.string "banco_nombre_snapshot", limit: 255, null: false
    t.string "cuenta_bancaria_numero_snapshot", limit: 120, null: false
    t.string "cuenta_bancaria_descripcion_snapshot", limit: 255, null: false
    t.string "tipo_cuenta_bancaria_descripcion_snapshot", limit: 120, null: false
    t.bigint "cuenta_contable_control_id_snapshot", null: false
    t.string "cuenta_contable_control_codigo_snapshot", limit: 100, null: false
    t.string "rol_contable_snapshot", limit: 100, null: false
    t.string "tercero_type_snapshot"
    t.bigint "tercero_id_snapshot"
    t.string "entidad_type_snapshot"
    t.bigint "entidad_id_snapshot"
    t.boolean "cuenta_comun_snapshot", default: false, null: false
    t.string "fuente_tasa", limit: 40, null: false
    t.string "idempotency_key", limit: 180, null: false
    t.string "request_fingerprint", limit: 128, null: false
    t.integer "configuracion_moneda_extranjera_version", null: false
    t.date "fecha_operacion", null: false
    t.date "fecha_tasa", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_moneda_extranjera_id"], name: "idx_on_configuracion_moneda_extranjera_id_989c54c9e7"
    t.index ["cuenta_bancaria_id"], name: "index_tenders_pago_factura_divisas_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_id"], name: "index_tenders_pago_factura_divisas_on_cuenta_contable_id"
    t.index ["detalle_asiento_contable_id"], name: "idx_tender_cxp_fx_detalle_gl_unico", unique: true
    t.index ["divisa_funcional_id"], name: "index_tenders_pago_factura_divisas_on_divisa_funcional_id"
    t.index ["divisa_id", "fecha_operacion"], name: "idx_tender_cxp_fx_divisa_fecha"
    t.index ["divisa_id"], name: "index_tenders_pago_factura_divisas_on_divisa_id"
    t.index ["idempotency_key"], name: "idx_tender_cxp_fx_idempotencia", unique: true
    t.index ["metodo_de_pago_id"], name: "idx_tender_cxp_fx_metodo_unico", unique: true
    t.index ["pago_factura_id"], name: "idx_tender_cxp_fx_pago_unico", unique: true
    t.index ["tasa_cambio_id"], name: "index_tenders_pago_factura_divisas_on_tasa_cambio_id"
    t.check_constraint "(fuente_tasa::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying, 'captura_manual'::character varying]::text[])) AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM divisa_funcional_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM cuenta_contable_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM banco_nombre_snapshot)) > 0 AND length(TRIM(BOTH FROM cuenta_bancaria_numero_snapshot)) > 0 AND length(TRIM(BOTH FROM cuenta_bancaria_descripcion_snapshot)) > 0 AND length(TRIM(BOTH FROM tipo_cuenta_bancaria_descripcion_snapshot)) > 0 AND length(TRIM(BOTH FROM cuenta_contable_control_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM rol_contable_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND length(TRIM(BOTH FROM request_fingerprint)) > 0 AND configuracion_moneda_extranjera_version > 0 AND (tercero_type_snapshot IS NULL) = (tercero_id_snapshot IS NULL) AND (entidad_type_snapshot IS NULL) = (entidad_id_snapshot IS NULL)", name: "tender_cxp_fx_snapshot_valido"
  end

  create_table "tenders_recibo_divisas", force: :cascade do |t|
    t.bigint "metodo_de_pago_id", null: false
    t.bigint "recibos_ingreso_id", null: false
    t.bigint "divisa_id", null: false
    t.bigint "tasa_cambio_id"
    t.bigint "configuracion_moneda_extranjera_id"
    t.bigint "divisa_funcional_id", null: false
    t.string "divisa_codigo_snapshot", limit: 30, null: false
    t.string "divisa_funcional_codigo_snapshot", limit: 30, null: false
    t.string "fuente_tasa", limit: 40, null: false
    t.string "idempotency_key", limit: 180, null: false
    t.integer "configuracion_moneda_extranjera_version"
    t.date "fecha_operacion", null: false
    t.date "fecha_tasa", null: false
    t.decimal "importe_divisa", precision: 20, scale: 6, null: false
    t.decimal "tasa_aplicada", precision: 20, scale: 10, null: false
    t.decimal "importe_funcional", precision: 20, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "cuenta_bancaria_id"
    t.bigint "cuenta_contable_id"
    t.string "cuenta_contable_codigo_snapshot", limit: 80
    t.index ["configuracion_moneda_extranjera_id"], name: "idx_on_configuracion_moneda_extranjera_id_ac165d73fb"
    t.index ["cuenta_bancaria_id"], name: "idx_tender_recibo_divisa_cuenta_bancaria"
    t.index ["cuenta_bancaria_id"], name: "index_tenders_recibo_divisas_on_cuenta_bancaria_id"
    t.index ["cuenta_contable_id"], name: "index_tenders_recibo_divisas_on_cuenta_contable_id"
    t.index ["divisa_funcional_id"], name: "index_tenders_recibo_divisas_on_divisa_funcional_id"
    t.index ["divisa_id"], name: "index_tenders_recibo_divisas_on_divisa_id"
    t.index ["idempotency_key"], name: "idx_tender_recibo_divisa_idempotencia", unique: true
    t.index ["metodo_de_pago_id"], name: "idx_tender_recibo_divisa_metodo_pago_unico", unique: true
    t.index ["metodo_de_pago_id"], name: "index_tenders_recibo_divisas_on_metodo_de_pago_id"
    t.index ["recibos_ingreso_id", "divisa_id", "fecha_operacion"], name: "idx_tender_recibo_divisa_recibo_moneda_fecha"
    t.index ["recibos_ingreso_id"], name: "index_tenders_recibo_divisas_on_recibos_ingreso_id"
    t.index ["tasa_cambio_id"], name: "index_tenders_recibo_divisas_on_tasa_cambio_id"
    t.check_constraint "(fuente_tasa::text = ANY (ARRAY['tasa_cambio_por_fecha'::character varying, 'captura_manual'::character varying]::text[])) AND importe_divisa > 0::numeric AND tasa_aplicada > 0::numeric AND importe_funcional > 0::numeric AND length(TRIM(BOTH FROM divisa_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM divisa_funcional_codigo_snapshot)) > 0 AND length(TRIM(BOTH FROM idempotency_key)) > 0 AND (configuracion_moneda_extranjera_id IS NULL) = (configuracion_moneda_extranjera_version IS NULL) AND (configuracion_moneda_extranjera_version IS NULL OR configuracion_moneda_extranjera_version > 0)", name: "tender_recibo_divisa_snapshot_valido"
    t.check_constraint "cuenta_bancaria_id IS NULL AND cuenta_contable_id IS NULL AND cuenta_contable_codigo_snapshot IS NULL OR cuenta_bancaria_id IS NOT NULL AND cuenta_contable_id IS NOT NULL AND length(TRIM(BOTH FROM cuenta_contable_codigo_snapshot)) > 0", name: "tender_recibo_divisa_cuenta_snapshot_valido"
  end

  create_table "tipo_articulo_cuentas_contables", force: :cascade do |t|
    t.string "origen_tipo_type", null: false
    t.bigint "origen_tipo_id", null: false
    t.bigint "configuracion_entidad_cuenta_id"
    t.bigint "cuenta_contable_control_id"
    t.bigint "cuenta_contable_auxiliar_id"
    t.string "key"
    t.string "entidad"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_entidad_cuenta_id"], name: "idx_tipo_art_config_ent_cuenta"
    t.index ["cuenta_contable_auxiliar_id"], name: "idx_tipo_art_cuenta_cont_aux"
    t.index ["cuenta_contable_control_id"], name: "idx_tipo_art_cuenta_cont_cont"
    t.index ["origen_tipo_type", "origen_tipo_id"], name: "index_tipo_articulo_cuentas_contables_on_origen_tipo"
  end

  create_table "tipo_articulos", force: :cascade do |t|
    t.text "descripcion"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "tipo"
    t.string "codigo"
  end

  create_table "tipo_cuentas_bancarias", force: :cascade do |t|
    t.string "descripcion"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "tipo_facturas", force: :cascade do |t|
    t.string "referencia"
    t.string "descripcion"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "serie"
    t.string "key"
  end

  create_table "transferencias", force: :cascade do |t|
    t.bigint "cuenta_bancaria_origen_id", null: false
    t.bigint "cuenta_bancaria_destino_id"
    t.bigint "divisa_id", null: false
    t.bigint "user_creador_id", null: false
    t.bigint "last_user_update_id"
    t.bigint "user_anulador_id"
    t.float "tasa"
    t.float "monto"
    t.float "monto_local"
    t.string "comentario"
    t.string "nombre_banco_tercero"
    t.string "cuenta_bancaria_tercero"
    t.string "numero_referencia"
    t.date "fecha_equivalente"
    t.boolean "estado", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "fecha_anulacion"
    t.date "fecha_update"
    t.boolean "es_moneda_funcional_snapshot"
    t.index ["cuenta_bancaria_destino_id"], name: "index_transferencias_on_cuenta_bancaria_destino_id"
    t.index ["cuenta_bancaria_origen_id"], name: "index_transferencias_on_cuenta_bancaria_origen_id"
    t.index ["divisa_id"], name: "index_transferencias_on_divisa_id"
    t.index ["last_user_update_id"], name: "index_transferencias_on_last_user_update_id"
    t.index ["user_anulador_id"], name: "index_transferencias_on_user_anulador_id"
    t.index ["user_creador_id"], name: "index_transferencias_on_user_creador_id"
  end

  create_table "transiciones_mensuales_periodos_fiscales", force: :cascade do |t|
    t.bigint "periodo_fiscal_id", null: false
    t.bigint "detalle_periodo_fiscal_id", null: false
    t.bigint "actor_id", null: false
    t.string "accion", null: false
    t.boolean "estado_anterior"
    t.boolean "estado_nuevo", null: false
    t.text "motivo"
    t.datetime "fecha", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "mes"
    t.index ["actor_id"], name: "index_transiciones_mensuales_periodos_fiscales_on_actor_id"
    t.index ["detalle_periodo_fiscal_id"], name: "idx_on_detalle_periodo_fiscal_id_c7a463656a"
    t.index ["periodo_fiscal_id", "fecha"], name: "idx_transiciones_mensuales_periodo_fecha"
    t.index ["periodo_fiscal_id"], name: "idx_on_periodo_fiscal_id_2d6ee2cc41"
    t.check_constraint "mes IS NULL OR mes >= 1 AND mes <= 12", name: "transicion_fiscal_mes_valido"
  end

  create_table "users", force: :cascade do |t|
    t.string "provider", default: "email", null: false
    t.string "uid", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at", precision: nil
    t.boolean "allow_password_change", default: false
    t.datetime "remember_created_at", precision: nil
    t.string "confirmation_token"
    t.datetime "confirmed_at", precision: nil
    t.datetime "confirmation_sent_at", precision: nil
    t.string "unconfirmed_email"
    t.integer "sign_in_count", default: 0, null: false
    t.datetime "current_sign_in_at", precision: nil
    t.datetime "last_sign_in_at", precision: nil
    t.string "current_sign_in_ip"
    t.string "last_sign_in_ip"
    t.bigint "imagen_id"
    t.string "nombre"
    t.string "usuario"
    t.string "apellido"
    t.string "sexo"
    t.string "telefono"
    t.string "email"
    t.date "fecha_nacimiento"
    t.boolean "estado"
    t.string "role"
    t.json "tokens"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["confirmation_token"], name: "index_users_on_confirmation_token", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["imagen_id"], name: "index_users_on_imagen_id"
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["uid", "provider"], name: "index_users_on_uid_and_provider", unique: true
  end

  create_table "users_roles", id: false, force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "role_id"
    t.index ["role_id"], name: "index_users_roles_on_role_id"
    t.index ["user_id", "role_id"], name: "index_users_roles_on_user_id_and_role_id"
    t.index ["user_id"], name: "index_users_roles_on_user_id"
  end

  create_table "vehiculos", force: :cascade do |t|
    t.bigint "user_id"
    t.string "marca"
    t.string "modelo"
    t.integer "cantidad_viajes"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "nombre_no_empleado"
    t.string "apellido_no_empleado"
    t.string "telefono_no_empleado"
    t.string "anio"
    t.boolean "estado"
    t.index ["user_id"], name: "index_vehiculos_on_user_id"
  end

  add_foreign_key "identificaciones_cargos_bancarios", "cuentas_contables", column: "cuenta_contrapartida_id"
  add_foreign_key "identificaciones_cargos_bancarios", "detalles_asientos_contables"
  add_foreign_key "identificaciones_cargos_bancarios", "partidas_extractos_bancarios", column: "partida_extracto_bancario_id"
  add_foreign_key "identificaciones_cargos_bancarios", "users", column: "usuario_id"
  add_foreign_key "evidencias_ultimo_costo", "asignaciones_faltantes_notas_credito", column: "asignacion_faltante_nota_credito_id"
  add_foreign_key "evidencias_ultimo_costo", "asignaciones_regularizacion_faltantes", column: "asignacion_regularizacion_faltante_id"
  add_foreign_key "evidencias_ultimo_costo", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id"
  add_foreign_key "evidencias_ultimo_costo", "evidencias_ultimo_costo", column: "reversa_de_id"
  add_foreign_key "evidencias_ultimo_costo", "faltantes_inventario_valorizados", column: "faltante_inventario_valorizado_id"
  add_foreign_key "evidencias_ultimo_costo", "movimientos_inventario_valorizados", column: "movimiento_fuente_id"
  add_foreign_key "evidencias_ultimo_costo", "politicas_ultimo_costo", column: "politica_ultimo_costo_id"
  add_foreign_key "evidencias_ultimo_costo", "users", column: "actor_id"
  add_foreign_key "transitos_bancarios", "conciliaciones_bancarias", column: "conciliacion_bancaria_id"
  add_foreign_key "transitos_bancarios", "detalles_asientos_contables"
  add_foreign_key "transitos_bancarios", "users", column: "usuario_id"
  add_foreign_key "importaciones_extractos_bancarios", "conciliaciones_bancarias", column: "conciliacion_bancaria_id"
  add_foreign_key "importaciones_extractos_bancarios", "users", column: "usuario_id"
  add_foreign_key "ajustes_cobros_contables", "cabecera_facturas"
  add_foreign_key "ajustes_cobros_contables", "clientes"
  add_foreign_key "ajustes_cobros_contables", "cuentas_contables", column: "cuenta_contable_descuento_id"
  add_foreign_key "ajustes_cobros_contables", "cuentas_contables", column: "cuenta_contable_documento_id"
  add_foreign_key "ajustes_cobros_contables", "detalles_asientos_contables", column: "detalle_asiento_factura_id"
  add_foreign_key "ajustes_cobros_contables", "divisas"
  add_foreign_key "ajustes_cobros_contables", "users", column: "usuario_id"
  add_foreign_key "ajustes_existencia_iniciales", "articulos"
  add_foreign_key "ajustes_existencia_iniciales", "users", column: "user_actualizador_id"
  add_foreign_key "ajustes_existencia_iniciales", "users", column: "user_aprobador_id"
  add_foreign_key "ajustes_existencia_iniciales", "users", column: "user_creador_id"
  add_foreign_key "ajustes_inventario", "articulos"
  add_foreign_key "ajustes_inventario", "movimientos_inventario_valorizados", column: "ultimo_movimiento_wac_id"
  add_foreign_key "ajustes_inventario", "users", column: "user_aprobador_id"
  add_foreign_key "ajustes_inventario", "users", column: "user_creador_id"
  add_foreign_key "anticipos_contables", "cuentas_contables", column: "cuenta_contable_anticipo_id"
  add_foreign_key "anticipos_contables", "cuentas_contables", column: "cuenta_contable_efectivo_id"
  add_foreign_key "anticipos_contables", "divisas"
  add_foreign_key "anticipos_contables", "notas", column: "nota_credito_id"
  add_foreign_key "anticipos_contables", "users", column: "usuario_id"
  add_foreign_key "apertura_auxiliar_aplicaciones", "apertura_auxiliar_aplicaciones", column: "aplicacion_origen_id"
  add_foreign_key "apertura_auxiliar_aplicaciones", "apertura_auxiliar_documentos"
  add_foreign_key "apertura_auxiliar_aplicaciones", "detalles_asientos_contables"
  add_foreign_key "apertura_auxiliar_documentos", "apertura_contable_lineas"
  add_foreign_key "apertura_auxiliar_documentos", "cabecera_facturas"
  add_foreign_key "apertura_auxiliar_documentos", "divisas"
  add_foreign_key "apertura_auxiliar_documentos", "divisas", column: "divisa_funcional_id"
  add_foreign_key "apertura_contable_lineas", "aperturas_contables", column: "apertura_contable_id"
  add_foreign_key "apertura_contable_lineas", "detalles_asientos_contables"
  add_foreign_key "apertura_efectivo_divisa_detalles", "aperturas_efectivo_divisas", column: "apertura_efectivo_divisa_id", on_delete: :restrict
  add_foreign_key "apertura_efectivo_divisa_detalles", "cuentas_contables", on_delete: :restrict
  add_foreign_key "apertura_efectivo_divisa_detalles", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "apertura_efectivo_divisa_detalles", "divisas", on_delete: :restrict
  add_foreign_key "apertura_inventario_detalles", "apertura_inventarios"
  add_foreign_key "apertura_inventario_detalles", "articulos"
  add_foreign_key "apertura_inventarios", "users", column: "user_actualizador_id"
  add_foreign_key "apertura_inventarios", "users", column: "user_aprobador_id"
  add_foreign_key "apertura_inventarios", "users", column: "user_creador_id"
  add_foreign_key "aperturas_importaciones_contables", "aperturas_contables", column: "apertura_contable_id"
  add_foreign_key "aperturas_importaciones_contables", "users", column: "actor_id"
  add_foreign_key "aperturas_contables", "periodos_fiscales"
  add_foreign_key "aperturas_contables", "users", column: "user_aprobador_id"
  add_foreign_key "aperturas_contables", "users", column: "user_creador_id"
  add_foreign_key "aperturas_contables", "users", column: "user_descartador_id"
  add_foreign_key "aperturas_efectivo_divisas", "configuraciones_flujos_efectivos", column: "configuracion_flujo_efectivo_id", on_delete: :restrict
  add_foreign_key "aperturas_efectivo_divisas", "periodos_fiscales", on_delete: :restrict
  add_foreign_key "aperturas_efectivo_divisas", "users", column: "user_actualizador_id", on_delete: :restrict
  add_foreign_key "aperturas_efectivo_divisas", "users", column: "user_aprobador_id", on_delete: :restrict
  add_foreign_key "aperturas_efectivo_divisas", "users", column: "user_creador_id", on_delete: :restrict
  add_foreign_key "aperturas_efectivo_divisas", "users", column: "user_descartador_id", on_delete: :restrict
  add_foreign_key "aplicaciones_anticipos_contables", "anticipos_contables", column: "anticipo_contable_id"
  add_foreign_key "aplicaciones_anticipos_contables", "cabecera_facturas"
  add_foreign_key "aplicaciones_anticipos_contables", "cuentas_contables", column: "cuenta_contable_documento_id"
  add_foreign_key "aplicaciones_anticipos_contables", "detalles_asientos_contables", column: "detalle_asiento_factura_id"
  add_foreign_key "aplicaciones_anticipos_contables", "users", column: "usuario_id"
  add_foreign_key "aplicaciones_notas_credito_compra_locales", "cabecera_facturas"
  add_foreign_key "aplicaciones_notas_credito_compra_locales", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id"
  add_foreign_key "aplicaciones_notas_credito_compra_locales", "detalles_asientos_contables", column: "detalle_asiento_cxp_id"
  add_foreign_key "aplicaciones_notas_credito_compra_locales", "notas_credito_compras", column: "nota_credito_compra_id"
  add_foreign_key "aplicaciones_notas_credito_compra_locales", "users", column: "usuario_id"
  add_foreign_key "aplicaciones_pago_factura_divisas", "cabecera_facturas", on_delete: :restrict
  add_foreign_key "aplicaciones_pago_factura_divisas", "divisas", on_delete: :restrict
  add_foreign_key "aplicaciones_pago_factura_divisas", "pago_factura_detalles", on_delete: :restrict
  add_foreign_key "aplicaciones_pago_factura_divisas", "pago_facturas", on_delete: :restrict
  add_foreign_key "aplicaciones_pago_factura_divisas", "partidas_cuentas_pagar_divisas", column: "partida_cuenta_pagar_divisa_id", on_delete: :restrict
  add_foreign_key "aplicaciones_pago_factura_divisas", "suplidores", on_delete: :restrict
  add_foreign_key "aplicaciones_recibo_divisas", "cabecera_facturas", on_delete: :restrict
  add_foreign_key "aplicaciones_recibo_divisas", "clientes", on_delete: :restrict
  add_foreign_key "aplicaciones_recibo_divisas", "detalle_recibos", on_delete: :restrict
  add_foreign_key "aplicaciones_recibo_divisas", "divisas", on_delete: :restrict
  add_foreign_key "aplicaciones_recibo_divisas", "partidas_cuentas_cobrar_divisas", column: "partida_cuenta_cobrar_divisa_id", on_delete: :restrict
  add_foreign_key "aplicaciones_recibo_divisas", "recibos_ingresos", on_delete: :restrict
  add_foreign_key "articulos", "imagenes"
  add_foreign_key "articulos", "tipo_articulos"
  add_foreign_key "asignaciones_conduces_facturas", "cuentas_contables", column: "cuenta_contable_contrapartida_id", on_delete: :restrict
  add_foreign_key "asignaciones_conduces_facturas", "cuentas_contables", column: "cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "asignaciones_conduces_facturas", "cuentas_contables", column: "cuenta_contable_inventario_id", on_delete: :restrict
  add_foreign_key "asignaciones_conduces_facturas", "cuentas_contables", column: "cuenta_contable_transitoria_id", on_delete: :restrict
  add_foreign_key "asignaciones_conduces_facturas", "detalle_conduces", on_delete: :restrict
  add_foreign_key "asignaciones_conduces_facturas", "detalle_facturas", on_delete: :restrict
  add_foreign_key "asignaciones_despachos_notas_credito", "asignaciones_conduces_facturas", column: "asignacion_conduce_factura_id", on_delete: :restrict
  add_foreign_key "asignaciones_despachos_notas_credito", "cuentas_contables", column: "cuenta_contable_contrapartida_id", on_delete: :restrict
  add_foreign_key "asignaciones_despachos_notas_credito", "cuentas_contables", column: "cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "asignaciones_despachos_notas_credito", "detalle_conduces"
  add_foreign_key "asignaciones_despachos_notas_credito", "detalles_facturas_notas"
  add_foreign_key "asignaciones_faltantes_notas_credito", "asignaciones_faltantes_notas_credito", column: "reversa_de_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "asignaciones_regularizacion_faltantes", column: "asignacion_regularizacion_faltante_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "cuentas_contables", column: "cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "cuentas_contables", column: "cuenta_contable_inventario_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "detalles_facturas_notas", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "faltantes_inventario_valorizados", column: "faltante_inventario_valorizado_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "movimientos_inventario_valorizados", column: "movimiento_wac_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "movimientos_inventarios", column: "movimiento_fisico_id", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "notas", on_delete: :restrict
  add_foreign_key "asignaciones_faltantes_notas_credito", "users"
  add_foreign_key "asignaciones_recepciones_compras", "cuentas_contables", column: "cuenta_contable_recepcion_id"
  add_foreign_key "asignaciones_recepciones_compras", "detalle_facturas"
  add_foreign_key "asignaciones_recepciones_compras", "detalles_asientos_contables", column: "detalle_asiento_recepcion_id"
  add_foreign_key "asignaciones_recepciones_compras", "recepciones_compras_detalles", column: "recepcion_compra_detalle_id"
  add_foreign_key "asignaciones_regularizacion_faltantes", "asignaciones_regularizacion_faltantes", column: "reversa_de_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "cuentas_contables", column: "cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "cuentas_contables", column: "cuenta_contable_inventario_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "faltantes_inventario_valorizados", column: "faltante_inventario_valorizado_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "fuentes_asiento_inventario_compras", column: "fuente_asiento_inventario_compra_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "movimientos_inventario_valorizados", column: "movimiento_compra_valorizado_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "movimientos_inventario_valorizados", column: "movimiento_wac_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "movimientos_inventarios", column: "movimiento_fisico_id", on_delete: :restrict
  add_foreign_key "asignaciones_regularizacion_faltantes", "users"
  add_foreign_key "atestaciones_monetarias_depositos", "depositos", on_delete: :restrict
  add_foreign_key "atestaciones_monetarias_depositos", "divisas", column: "moneda_funcional_id", on_delete: :restrict
  add_foreign_key "atestaciones_monetarias_depositos", "divisas", on_delete: :restrict
  add_foreign_key "atestaciones_monetarias_depositos", "users", on_delete: :restrict
  add_foreign_key "cabecera_conduces", "clientes"
  add_foreign_key "cabecera_conduces", "users"
  add_foreign_key "cabecera_facturas", "clientes"
  add_foreign_key "cabecera_facturas", "configuraciones_monedas_extranjeras", column: "configuracion_moneda_extranjera_id", on_delete: :restrict
  add_foreign_key "cabecera_facturas", "divisas"
  add_foreign_key "cabecera_facturas", "divisas", column: "divisa_funcional_id", on_delete: :restrict
  add_foreign_key "cabecera_facturas", "suplidores"
  add_foreign_key "cabecera_facturas", "tasas_de_cambio"
  add_foreign_key "cabecera_facturas", "tipo_facturas"
  add_foreign_key "cabecera_facturas", "users"
  add_foreign_key "cabezas_asientos_contables", "cierres_anuales", column: "cierre_anual_id"
  add_foreign_key "cabezas_asientos_contables", "periodos_fiscales"
  add_foreign_key "cabezas_asientos_contables", "users", column: "usuario_anulador_id"
  add_foreign_key "cabezas_asientos_contables", "users", column: "usuario_creador_id"
  add_foreign_key "caja_operativa_eventos", "caja_operativas"
  add_foreign_key "caja_operativa_eventos", "users"
  add_foreign_key "caja_operativas", "cuadre_cajas", on_delete: :nullify
  add_foreign_key "caja_operativas", "users", column: "cerrada_por_id"
  add_foreign_key "calendar_event_links", "calendar_events"
  add_foreign_key "calendar_events", "calendar_event_types"
  add_foreign_key "calendar_events", "users", column: "created_by_id"
  add_foreign_key "calendar_events", "users", column: "updated_by_id"
  add_foreign_key "camiones_viajes", "vehiculos"
  add_foreign_key "categorias_entidades_contables", "configuraciones_entidades_cuentas"
  add_foreign_key "categorias_entidades_contables", "cuentas_contables", column: "cuenta_contable_auxiliar_id"
  add_foreign_key "categorias_entidades_contables", "cuentas_contables", column: "cuenta_contable_control_id"
  add_foreign_key "cheques", "cuentas_bancarias", column: "cuenta_bancaria_id"
  add_foreign_key "cheques", "divisas"
  add_foreign_key "cheques", "pago_facturas"
  add_foreign_key "cheques", "users", column: "last_user_update_id"
  add_foreign_key "cheques", "users", column: "user_anulador_id"
  add_foreign_key "cheques", "users", column: "user_creador_id"
  add_foreign_key "choferes_viajes", "recibos_ingresos"
  add_foreign_key "choferes_viajes", "users"
  add_foreign_key "cierre_cuentas", "cuentas_contables"
  add_foreign_key "cierre_cuentas", "periodos_fiscales"
  add_foreign_key "cierres_anuales", "cierres_anuales", column: "reversa_de_id"
  add_foreign_key "cierres_anuales", "periodos_fiscales"
  add_foreign_key "cierres_anuales", "users", column: "actor_id"
  add_foreign_key "clasificaciones_financieras_cuentas", "cuentas_contables", on_delete: :restrict
  add_foreign_key "clasificaciones_financieras_cuentas", "users", column: "actor_id", on_delete: :restrict
  add_foreign_key "clasificaciones_patrimonio", "cuentas_contables"
  add_foreign_key "clasificaciones_patrimonio", "users"
  add_foreign_key "clientes", "imagenes"
  add_foreign_key "clientes", "municipios"
  add_foreign_key "commertial_approval_receptions", "cabecera_facturas"
  add_foreign_key "commertial_approval_receptions", "suplidores"
  add_foreign_key "conciliaciones_bancarias", "cabezas_asientos_contables", column: "asiento_revaluacion_apertura_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "cabezas_asientos_contables", column: "asiento_revaluacion_cierre_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "cabezas_asientos_contables", column: "asiento_reversa_revaluacion_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "configuraciones_monedas_extranjeras", column: "configuracion_moneda_extranjera_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "cuentas_bancarias", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "cuentas_contables", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "divisas", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "periodos_fiscales", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "tasas_de_cambio", column: "tasa_cambio_apertura_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "tasas_de_cambio", column: "tasa_cambio_cierre_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "users", column: "usuario_cancelador_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "users", column: "usuario_cerrador_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias", "users", column: "usuario_creador_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias_matches", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias_matches", "divisas", column: "divisa_id_snapshot", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias_matches", "partidas_extractos_bancarios", column: "partida_extracto_bancario_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias_matches", "users", column: "usuario_desvinculador_id", on_delete: :restrict
  add_foreign_key "conciliaciones_bancarias_matches", "users", column: "usuario_id", on_delete: :restrict
  add_foreign_key "configuraciones_cierres_anuales", "cuentas_contables", column: "cuenta_acumulacion_id"
  add_foreign_key "configuraciones_cierres_anuales", "cuentas_contables", column: "cuenta_puente_id"
  add_foreign_key "configuraciones_cierres_anuales", "users", column: "user_actualizacion_id"
  add_foreign_key "configuraciones_conversiones_informativas", "users", column: "actor_id"
  add_foreign_key "configuraciones_entidades_cuentas", "cuentas_contables"
  add_foreign_key "configuraciones_fiscales", "users", column: "actor_id"
  add_foreign_key "configuraciones_flujos_efectivos", "users", column: "user_creacion_id", on_delete: :restrict
  add_foreign_key "configuraciones_inventario_costeo", "users", column: "user_actualizacion_id"
  add_foreign_key "configuraciones_liquidaciones_depositos", "users", column: "user_creacion_id", on_delete: :restrict
  add_foreign_key "configuraciones_liquidaciones_transferencias", "cuentas_contables", column: "cuenta_contable_transito_id", on_delete: :restrict
  add_foreign_key "configuraciones_liquidaciones_transferencias", "users", column: "user_creacion_id", on_delete: :restrict
  add_foreign_key "configuraciones_monedas_extranjeras", "users", column: "user_creacion_id", on_delete: :restrict
  add_foreign_key "configuraciones_revaluacion_auxiliares_fx", "cuentas_contables", column: "cuenta_ganancia_id"
  add_foreign_key "configuraciones_revaluacion_auxiliares_fx", "cuentas_contables", column: "cuenta_perdida_id"
  add_foreign_key "configuraciones_revaluacion_auxiliares_fx", "users", column: "actor_id"
  add_foreign_key "contabilizaciones_automaticas", "cabezas_asientos_contables"
  add_foreign_key "contenido_articulos", "articulos"
  add_foreign_key "conversiones_informativas", "cabecera_facturas", column: "destino_id"
  add_foreign_key "conversiones_informativas", "cabecera_facturas", column: "origen_id"
  add_foreign_key "conversiones_informativas", "configuraciones_conversiones_informativas", column: "configuracion_conversion_informativa_id"
  add_foreign_key "conversiones_informativas", "users", column: "actor_id"
  add_foreign_key "costo_fletes", "municipios"
  add_foreign_key "costos_fletes_historiales", "costo_fletes"
  add_foreign_key "costos_fletes_historiales", "users"
  add_foreign_key "cuadre_caja_denominaciones", "cuadre_cajas"
  add_foreign_key "cuadre_caja_denominaciones", "divisas"
  add_foreign_key "cuadre_caja_denominaciones", "tasas_de_cambio"
  add_foreign_key "cuadre_caja_eventos", "cuadre_cajas"
  add_foreign_key "cuadre_caja_eventos", "users"
  add_foreign_key "cuadre_caja_movimientos", "cuadre_cajas"
  add_foreign_key "cuadre_cajas", "users"
  add_foreign_key "cuadre_cajas", "users", column: "approved_by_id"
  add_foreign_key "cuadre_cajas", "users", column: "prepared_by_id"
  add_foreign_key "cuadre_cajas", "users", column: "rejected_by_id"
  add_foreign_key "cuadre_cajas", "users", column: "reopened_by_id"
  add_foreign_key "cuadre_cajas", "users", column: "submitted_by_id"
  add_foreign_key "cuentas_bancarias", "bancos"
  add_foreign_key "cuentas_bancarias", "cuentas_contables"
  add_foreign_key "cuentas_bancarias", "cuentas_contables", column: "cuenta_contable_prima_id"
  add_foreign_key "cuentas_bancarias", "divisas"
  add_foreign_key "cuentas_bancarias", "tipo_cuentas_bancarias"
  add_foreign_key "cuentas_contables", "cuentas_contables", column: "cuenta_control_id"
  add_foreign_key "cuentas_contables", "grupos_de_cuentas"
  add_foreign_key "cuentas_efectivo_configuradas", "configuraciones_flujos_efectivos", column: "configuracion_flujo_efectivo_id", on_delete: :restrict
  add_foreign_key "cuentas_efectivo_configuradas", "cuentas_contables", on_delete: :restrict
  add_foreign_key "cuentas_nominales_cierre_anual", "configuraciones_cierres_anuales", column: "configuracion_cierre_anual_id"
  add_foreign_key "cuentas_nominales_cierre_anual", "cuentas_contables"
  add_foreign_key "declaraciones_fiscales", "configuraciones_fiscales", column: "configuracion_fiscal_id"
  add_foreign_key "declaraciones_fiscales", "periodos_fiscales"
  add_foreign_key "declaraciones_fiscales", "users", column: "actor_id"
  add_foreign_key "presentaciones_fiscales", "declaraciones_fiscales", column: "declaracion_fiscal_id"
  add_foreign_key "presentaciones_fiscales", "users", column: "actor_id"
  add_foreign_key "depositos", "cuentas_bancarias"
  add_foreign_key "depositos", "cuentas_contables", column: "cuenta_contable_contrapartida_id", on_delete: :restrict
  add_foreign_key "depositos", "divisas"
  add_foreign_key "depositos", "users", column: "last_user_update_id"
  add_foreign_key "depositos", "users", column: "user_anulador_id"
  add_foreign_key "depositos", "users", column: "user_creador_id"
  add_foreign_key "detalle_cheques", "cheques"
  add_foreign_key "detalle_conduces", "articulos"
  add_foreign_key "detalle_conduces", "cabecera_conduces"
  add_foreign_key "detalle_conduces", "detalle_facturas"
  add_foreign_key "detalle_facturas", "articulos"
  add_foreign_key "detalle_facturas", "cabecera_facturas"
  add_foreign_key "detalle_recibos", "apertura_auxiliar_documentos"
  add_foreign_key "detalle_recibos", "cabecera_facturas"
  add_foreign_key "detalle_recibos", "recibos_ingresos"
  add_foreign_key "detalles_asientos_contables", "cabezas_asientos_contables"
  add_foreign_key "detalles_asientos_contables", "cuentas_contables", column: "cuenta_contable_auxiliar_id"
  add_foreign_key "detalles_asientos_contables", "cuentas_contables", column: "cuenta_contable_control_id"
  add_foreign_key "detalles_facturas_notas", "articulos"
  add_foreign_key "detalles_facturas_notas", "detalle_facturas"
  add_foreign_key "detalles_facturas_notas", "facturas_aplicadas"
  add_foreign_key "detalles_notas_credito_compras", "detalle_facturas", on_delete: :restrict
  add_foreign_key "detalles_notas_credito_compras", "movimientos_inventario_valorizados", column: "movimiento_inventario_valorizado_id", on_delete: :restrict
  add_foreign_key "detalles_notas_credito_compras", "movimientos_inventario_valorizados", column: "movimiento_wac_devolucion_id", on_delete: :restrict
  add_foreign_key "detalles_notas_credito_compras", "notas_credito_compras", column: "nota_credito_compra_id", on_delete: :restrict
  add_foreign_key "detalles_periodos_fiscales", "periodos_fiscales"
  add_foreign_key "detalles_produccion", "articulos"
  add_foreign_key "detalles_produccion", "producciones"
  add_foreign_key "detalles_produccion_ingredientes", "articulos"
  add_foreign_key "detalles_produccion_ingredientes", "detalles_produccion"
  add_foreign_key "devoluciones_anticipos_contables", "anticipos_contables", column: "anticipo_contable_id"
  add_foreign_key "devoluciones_anticipos_contables", "users", column: "usuario_id"
  add_foreign_key "dgii_send_job_attempts", "dgii_send_jobs"
  add_foreign_key "diferencias_cuadre_caja", "cuadre_cajas"
  add_foreign_key "diferencias_cuadre_caja", "cuentas_contables", column: "cuenta_contable_caja_id"
  add_foreign_key "diferencias_cuadre_caja", "diferencias_cuadre_caja", column: "diferencia_original_id"
  add_foreign_key "diferencias_cuadre_caja", "users", column: "usuario_id"
  add_foreign_key "disposiciones_notas_credito_compras", "notas_credito_compras", column: "nota_credito_compra_id", on_delete: :restrict
  add_foreign_key "disposiciones_notas_credito_compras", "users", on_delete: :restrict
  add_foreign_key "distribuciones_tenders_aplicaciones_divisas", "aplicaciones_recibo_divisas", column: "aplicacion_recibo_divisa_id", on_delete: :restrict
  add_foreign_key "distribuciones_tenders_aplicaciones_divisas", "recibos_ingresos", on_delete: :restrict
  add_foreign_key "distribuciones_tenders_aplicaciones_divisas", "tenders_recibo_divisas", column: "tender_recibo_divisa_id", on_delete: :restrict
  add_foreign_key "document_references", "users", column: "referenced_by_id"
  add_foreign_key "documentos_de_identidad", "clientes"
  add_foreign_key "documentos_de_identidad", "suplidores"
  add_foreign_key "documentos_de_identidad", "users"
  add_foreign_key "ecf_receptions", "suplidores"
  add_foreign_key "entidad_cuentas_contables", "configuraciones_entidades_cuentas"
  add_foreign_key "entidad_cuentas_contables", "cuentas_contables"
  add_foreign_key "eventos_clasificacion_manual_flujo_efectivo", "detalles_asientos_contables", on_delete: :nullify
  add_foreign_key "eventos_clasificacion_manual_flujo_efectivo", "reglas_flujo_efectivo", column: "regla_flujo_efectivo_id", on_delete: :restrict
  add_foreign_key "eventos_clasificacion_manual_flujo_efectivo", "users", column: "usuario_id", on_delete: :restrict
  add_foreign_key "evidencias_fiscales", "users", column: "actor_id"
  add_foreign_key "evidencias_moneda_detalles_asientos", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "evidencias_moneda_detalles_asientos", "divisas", on_delete: :restrict
  add_foreign_key "evidencias_moneda_detalles_asientos", "lineas_plantillas_asientos_automaticos", column: "linea_plantilla_asiento_automatico_id", on_delete: :restrict
  add_foreign_key "evidencias_moneda_detalles_asientos", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "facturas_aplicadas", "cabecera_facturas"
  add_foreign_key "facturas_aplicadas", "notas"
  add_foreign_key "faltantes_inventario_valorizados", "articulos"
  add_foreign_key "faltantes_inventario_valorizados", "configuraciones_entidades_cuentas", column: "configuracion_entidad_cuenta_costo_ventas_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "cuentas_contables", column: "cuenta_contable_costo_ventas_control_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "cuentas_contables", column: "cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "entidad_cuentas_contables", column: "entidad_cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "faltantes_inventario_valorizados", column: "reversa_de_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "lineas_plantillas_asientos_automaticos", column: "linea_plantilla_costo_ventas_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "movimientos_inventario_valorizados", column: "movimiento_wac_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "movimientos_inventarios", column: "movimiento_fisico_id"
  add_foreign_key "faltantes_inventario_valorizados", "plantillas_asientos_automaticos", column: "plantilla_costo_ventas_id", on_delete: :restrict
  add_foreign_key "faltantes_inventario_valorizados", "users"
  add_foreign_key "formulas_productos_terminados", "articulos"
  add_foreign_key "formulas_productos_terminados", "articulos", column: "articulo_combo_id"
  add_foreign_key "fuentes_asiento_inventario_compras", "articulos", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "cabecera_facturas", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "cuentas_contables", column: "cuenta_contable_auxiliar_id", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "cuentas_contables", column: "cuenta_contable_control_id", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "detalle_facturas", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "divisas", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "movimientos_inventario_valorizados", column: "movimiento_inventario_valorizado_id", on_delete: :restrict
  add_foreign_key "fuentes_asiento_inventario_compras", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "historico_produccion_ingredientes", "articulos"
  add_foreign_key "historico_produccion_ingredientes", "historico_producciones"
  add_foreign_key "historico_producciones", "articulos"
  add_foreign_key "historico_producciones", "users"
  add_foreign_key "intentos_reproceso_contable", "cabezas_asientos_contables"
  add_foreign_key "intentos_reproceso_contable", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id"
  add_foreign_key "intentos_reproceso_contable", "solicitudes_contables_pendientes", column: "solicitud_contable_pendiente_id"
  add_foreign_key "intentos_reproceso_contable", "users", column: "usuario_id"
  add_foreign_key "inventario_idempotency_requests", "users", column: "actor_id"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "configuraciones_entidades_cuentas"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "cuentas_contables"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "plantillas_asientos_automaticos", column: "plantilla_asiento_automatico_id"
  add_foreign_key "lineas_revaluacion_auxiliares_fx", "cabecera_facturas"
  add_foreign_key "lineas_revaluacion_auxiliares_fx", "cuentas_contables"
  add_foreign_key "lineas_revaluacion_auxiliares_fx", "divisas"
  add_foreign_key "lineas_revaluacion_auxiliares_fx", "revaluaciones_auxiliares_fx", column: "revaluacion_auxiliar_fx_id"
  add_foreign_key "lineas_revaluacion_auxiliares_fx", "tasas_de_cambio"
  add_foreign_key "liquidaciones_contables_cheques", "cabezas_asientos_contables", column: "asiento_original_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cheques", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "contabilizaciones_automaticas", column: "contabilizacion_original_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cuentas_bancarias", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cuentas_contables", column: "cuenta_contable_banco_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cuentas_contables", column: "cuenta_contable_transito_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cuentas_contables", column: "cuenta_control_banco_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "cuentas_contables", column: "cuenta_control_transito_id", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "pago_facturas", on_delete: :restrict
  add_foreign_key "liquidaciones_contables_cheques", "users", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "configuraciones_liquidaciones_depositos", column: "configuracion_liquidacion_deposito_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "cuentas_bancarias", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "cuentas_contables", column: "cuenta_contable_banco_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "cuentas_contables", column: "cuenta_contable_contrapartida_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "cuentas_contables", column: "cuenta_control_banco_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "cuentas_contables", column: "cuenta_control_contrapartida_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "depositos", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "divisas", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "origenes_configuracion_liquidaciones_depositos", column: "origen_configuracion_liquidacion_deposito_id", on_delete: :restrict
  add_foreign_key "liquidaciones_depositos", "recibos_ingresos", column: "recibo_ingreso_id"
  add_foreign_key "liquidaciones_depositos", "tenders_recibo_divisas", column: "tender_recibo_divisa_id"
  add_foreign_key "liquidaciones_depositos", "users", on_delete: :restrict
  add_foreign_key "liquidaciones_tarjetas", "cuentas_bancarias"
  add_foreign_key "liquidaciones_tarjetas", "cuentas_contables", column: "cuenta_contable_banco_id"
  add_foreign_key "liquidaciones_tarjetas", "cuentas_contables", column: "cuenta_contable_comision_id"
  add_foreign_key "liquidaciones_tarjetas", "cuentas_contables", column: "cuenta_contable_puente_id"
  add_foreign_key "liquidaciones_tarjetas", "detalles_asientos_contables", column: "detalle_asiento_origen_id"
  add_foreign_key "liquidaciones_tarjetas", "divisas"
  add_foreign_key "liquidaciones_tarjetas", "users", column: "usuario_id"
  add_foreign_key "liquidaciones_transferencias", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "configuraciones_liquidaciones_transferencias", column: "configuracion_liquidacion_transferencia_id", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "cuentas_bancarias", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "cuentas_contables", column: "cuenta_contable_banco_id", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "cuentas_contables", column: "cuenta_contable_transito_id", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "cuentas_contables", column: "cuenta_control_banco_id", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "cuentas_contables", column: "cuenta_control_transito_id", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "divisas", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "transferencias", on_delete: :restrict
  add_foreign_key "liquidaciones_transferencias", "users", on_delete: :restrict
  add_foreign_key "mantenimiento_articulos", "articulos"
  add_foreign_key "mantenimiento_articulos", "users"
  add_foreign_key "modelos", "marcas"
  add_foreign_key "movimientos_inventario_valorizados", "apertura_inventario_detalles"
  add_foreign_key "movimientos_inventario_valorizados", "articulos"
  add_foreign_key "movimientos_inventario_valorizados", "asignaciones_faltantes_notas_credito", column: "asignacion_faltante_nota_credito_id", on_delete: :restrict
  add_foreign_key "movimientos_inventario_valorizados", "movimientos_inventario_valorizados", column: "movimiento_venta_origen_id"
  add_foreign_key "movimientos_inventario_valorizados", "movimientos_inventario_valorizados", column: "reversa_de_id"
  add_foreign_key "movimientos_inventario_valorizados", "reversiones_asignaciones_regularizacion_faltantes", column: "reversion_asignacion_regularizacion_faltante_id", on_delete: :restrict
  add_foreign_key "movimientos_inventario_valorizados", "users"
  add_foreign_key "movimientos_inventarios", "articulos"
  add_foreign_key "movimientos_inventarios", "asignaciones_faltantes_notas_credito", column: "asignacion_faltante_nota_credito_id", on_delete: :restrict
  add_foreign_key "movimientos_inventarios", "movimientos_inventarios", column: "reversa_de_id", name: "fk_movimientos_inventario_reversa"
  add_foreign_key "movimientos_inventarios", "reversiones_asignaciones_regularizacion_faltantes", column: "reversion_asignacion_regularizacion_faltante_id", on_delete: :restrict
  add_foreign_key "movimientos_inventarios", "users"
  add_foreign_key "movimientos_viaje", "cabecera_facturas"
  add_foreign_key "movimientos_viaje", "users"
  add_foreign_key "movimientos_viaje", "vehiculos"
  add_foreign_key "municipios", "provincias"
  add_foreign_key "nota_credito_compra_reservas_documentos", "notas_credito_compras", column: "nota_credito_compra_id", on_delete: :restrict
  add_foreign_key "nota_credito_compra_reservas_documentos", "suplidores", on_delete: :restrict
  add_foreign_key "notas", "clientes"
  add_foreign_key "notas", "tipo_facturas"
  add_foreign_key "notas", "users"
  add_foreign_key "notas", "users", column: "anulada_por_id"
  add_foreign_key "notas_credito_compras", "cabecera_facturas", on_delete: :restrict
  add_foreign_key "notas_credito_compras", "divisas", on_delete: :restrict
  add_foreign_key "notas_credito_compras", "suplidores", on_delete: :restrict
  add_foreign_key "notas_credito_compras", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "notas_credito_compras", "users", on_delete: :restrict
  add_foreign_key "notas_estados_financieros", "cuentas_contables"
  add_foreign_key "notas_estados_financieros", "users"
  add_foreign_key "origenes_configuracion_liquidaciones_depositos", "configuraciones_liquidaciones_depositos", column: "configuracion_liquidacion_deposito_id", on_delete: :restrict
  add_foreign_key "origenes_configuracion_liquidaciones_depositos", "cuentas_contables", column: "cuenta_ganancia_realizada_fx_id", on_delete: :restrict
  add_foreign_key "origenes_configuracion_liquidaciones_depositos", "cuentas_contables", column: "cuenta_perdida_realizada_fx_id", on_delete: :restrict
  add_foreign_key "origenes_configuracion_liquidaciones_depositos", "cuentas_contables", on_delete: :restrict
  add_foreign_key "pago_factura_detalles", "apertura_auxiliar_documentos"
  add_foreign_key "pago_factura_detalles", "cabecera_facturas"
  add_foreign_key "pago_factura_detalles", "pago_facturas"
  add_foreign_key "pago_facturas", "suplidores"
  add_foreign_key "pago_facturas", "tipo_facturas"
  add_foreign_key "pago_facturas", "users"
  add_foreign_key "pagos_suplidor_local_mixto", "cuentas_bancarias"
  add_foreign_key "pagos_suplidor_local_mixto", "cuentas_contables", column: "cuenta_contable_banco_id"
  add_foreign_key "pagos_suplidor_local_mixto", "cuentas_contables", column: "cuenta_contable_efectivo_id"
  add_foreign_key "pagos_suplidor_local_mixto", "divisas"
  add_foreign_key "pagos_suplidor_local_mixto", "pago_facturas"
  add_foreign_key "partidas_cuentas_cobrar_divisas", "apertura_auxiliar_documentos"
  add_foreign_key "partidas_cuentas_cobrar_divisas", "cabecera_facturas", on_delete: :restrict
  add_foreign_key "partidas_cuentas_cobrar_divisas", "clientes", on_delete: :restrict
  add_foreign_key "partidas_cuentas_cobrar_divisas", "configuraciones_monedas_extranjeras", column: "configuracion_moneda_extranjera_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_cobrar_divisas", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "partidas_cuentas_cobrar_divisas", "divisas", on_delete: :restrict
  add_foreign_key "partidas_cuentas_cobrar_divisas", "lineas_revaluacion_auxiliares_fx", column: "linea_revaluacion_auxiliar_fx_id"
  add_foreign_key "partidas_cuentas_cobrar_divisas", "partidas_cuentas_cobrar_divisas", column: "partida_origen_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_cobrar_divisas", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "apertura_auxiliar_documentos"
  add_foreign_key "partidas_cuentas_pagar_divisas", "aplicaciones_pago_factura_divisas", column: "aplicacion_pago_factura_divisa_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "cabecera_facturas", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "divisas", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "lineas_revaluacion_auxiliares_fx", column: "linea_revaluacion_auxiliar_fx_id"
  add_foreign_key "partidas_cuentas_pagar_divisas", "notas_credito_compras", column: "nota_credito_compra_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "pago_factura_detalles", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "pago_facturas", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "partidas_cuentas_pagar_divisas", column: "partida_origen_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "reversiones_notas_credito_compras", column: "reversion_nota_credito_compra_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "reversiones_pago_factura_divisas", column: "reversion_pago_factura_divisa_id", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "suplidores", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "partidas_cuentas_pagar_divisas", "tenders_pago_factura_divisas", column: "tender_pago_factura_divisa_id", on_delete: :restrict
  add_foreign_key "partidas_extractos_bancarios", "conciliaciones_bancarias", column: "conciliacion_bancaria_id", on_delete: :restrict
  add_foreign_key "partidas_extractos_bancarios", "users", column: "usuario_creador_id", on_delete: :restrict
  add_foreign_key "periodos_fiscales", "users", column: "usuario_cerrador_id"
  add_foreign_key "permisos_acciones", "acciones"
  add_foreign_key "permisos_acciones", "permisos"
  add_foreign_key "politicas_flujo_efectivo", "configuraciones_flujos_efectivos", column: "configuracion_flujo_efectivo_id", on_delete: :restrict
  add_foreign_key "politicas_flujo_efectivo", "cuentas_contables", on_delete: :restrict
  add_foreign_key "politicas_ultimo_costo", "cuentas_contables", column: "cuenta_costo_ventas_id"
  add_foreign_key "politicas_ultimo_costo", "cuentas_contables", column: "cuenta_transitoria_id"
  add_foreign_key "politicas_ultimo_costo", "users", column: "actor_id"
  add_foreign_key "politicas_monedas_extranjeras", "configuraciones_monedas_extranjeras", column: "configuracion_moneda_extranjera_id", on_delete: :restrict
  add_foreign_key "politicas_monedas_extranjeras", "cuentas_contables", column: "cuenta_ganancia_realizada_id", on_delete: :restrict
  add_foreign_key "politicas_monedas_extranjeras", "cuentas_contables", column: "cuenta_perdida_realizada_id", on_delete: :restrict
  add_foreign_key "producciones", "users"
  add_foreign_key "recepciones_compras", "suplidores"
  add_foreign_key "recepciones_compras", "users"
  add_foreign_key "recepciones_compras_detalles", "articulos"
  add_foreign_key "recepciones_compras_detalles", "recepciones_compras", column: "recepcion_compra_id"
  add_foreign_key "recibos_ingresos", "clientes"
  add_foreign_key "recibos_ingresos", "tipo_facturas"
  add_foreign_key "recibos_ingresos", "users"
  add_foreign_key "recibos_ingresos", "vehiculos"
  add_foreign_key "reglas_flujo_efectivo", "configuraciones_flujos_efectivos", column: "configuracion_flujo_efectivo_id", on_delete: :restrict
  add_foreign_key "reglas_flujo_efectivo", "cuentas_contables", on_delete: :restrict
  add_foreign_key "reservas_conversiones_informativas", "cabecera_facturas", column: "destino_id"
  add_foreign_key "reservas_conversiones_informativas", "cabecera_facturas", column: "origen_id"
  add_foreign_key "reservas_conversiones_informativas", "configuraciones_conversiones_informativas", column: "configuracion_conversion_informativa_id"
  add_foreign_key "reservas_conversiones_informativas", "reconocimientos_ventas_electronicas", column: "reconocimiento_venta_electronica_id"
  add_foreign_key "retenciones_aplicadas_contables", "cabecera_facturas"
  add_foreign_key "retenciones_aplicadas_contables", "cuentas_contables", column: "cuenta_contable_documento_id"
  add_foreign_key "retenciones_aplicadas_contables", "cuentas_contables", column: "cuenta_contable_retencion_id"
  add_foreign_key "retenciones_aplicadas_contables", "detalles_asientos_contables", column: "detalle_asiento_factura_id"
  add_foreign_key "retenciones_aplicadas_contables", "evidencias_fiscales", column: "evidencia_fiscal_id"
  add_foreign_key "retenciones_aplicadas_contables", "users", column: "usuario_id"
  add_foreign_key "retenciones_fiscales", "detalles_asientos_contables"
  add_foreign_key "retenciones_fiscales", "evidencias_fiscales", column: "evidencia_fiscal_id"
  add_foreign_key "retenciones_fiscales", "retenciones_fiscales", column: "reversa_de_id"
  add_foreign_key "retenciones_fiscales", "users", column: "actor_id"
  add_foreign_key "revaluaciones_auxiliares_fx", "configuraciones_revaluacion_auxiliares_fx", column: "configuracion_revaluacion_auxiliar_fx_id"
  add_foreign_key "revaluaciones_auxiliares_fx", "divisas", column: "divisa_funcional_id"
  add_foreign_key "revaluaciones_auxiliares_fx", "periodos_fiscales"
  add_foreign_key "revaluaciones_auxiliares_fx", "revaluaciones_auxiliares_fx", column: "reversa_de_id"
  add_foreign_key "revaluaciones_auxiliares_fx", "users", column: "actor_id"
  add_foreign_key "reversiones_ajustes_cobros_contables", "ajustes_cobros_contables", column: "ajuste_cobro_contable_id"
  add_foreign_key "reversiones_ajustes_cobros_contables", "users", column: "usuario_id"
  add_foreign_key "reversiones_ajustes_existencia_iniciales", "ajustes_existencia_iniciales", column: "ajuste_existencia_inicial_id"
  add_foreign_key "reversiones_ajustes_existencia_iniciales", "users"
  add_foreign_key "reversiones_ajustes_inventario", "ajustes_inventario", column: "ajuste_inventario_id"
  add_foreign_key "reversiones_ajustes_inventario", "users"
  add_foreign_key "reversiones_anticipos_contables", "anticipos_contables", column: "anticipo_contable_id"
  add_foreign_key "reversiones_anticipos_contables", "aplicaciones_anticipos_contables", column: "aplicacion_anticipo_contable_id"
  add_foreign_key "reversiones_anticipos_contables", "devoluciones_anticipos_contables", column: "devolucion_anticipo_contable_id"
  add_foreign_key "reversiones_anticipos_contables", "users", column: "usuario_id"
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "asignaciones_faltantes_notas_credito", column: "asignacion_faltante_nota_credito_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "asignaciones_regularizacion_faltantes", column: "asignacion_regularizacion_faltante_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "cuentas_contables", column: "cuenta_contable_costo_ventas_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "cuentas_contables", column: "cuenta_contable_inventario_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "movimientos_inventario_valorizados", column: "movimiento_wac_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "movimientos_inventarios", column: "movimiento_fisico_id", on_delete: :restrict
  add_foreign_key "reversiones_asignaciones_regularizacion_faltantes", "users"
  add_foreign_key "reversiones_cabeceras_conduces", "cabecera_conduces"
  add_foreign_key "reversiones_cabeceras_conduces", "users"
  add_foreign_key "reversiones_conciliaciones_bancarias", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "reversiones_conciliaciones_bancarias", "conciliaciones_bancarias", column: "conciliacion_bancaria_id", on_delete: :restrict
  add_foreign_key "reversiones_conciliaciones_bancarias", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "reversiones_conciliaciones_bancarias", "users", on_delete: :restrict
  add_foreign_key "reversiones_facturas_recepciones_compras", "cabecera_facturas"
  add_foreign_key "reversiones_facturas_recepciones_compras", "users"
  add_foreign_key "reversiones_liquidaciones_contables_cheques", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_contables_cheques", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_contables_cheques", "liquidaciones_contables_cheques", column: "liquidacion_contable_cheque_id", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_contables_cheques", "users", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_depositos", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_depositos", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_depositos", "liquidaciones_depositos", column: "liquidacion_deposito_id", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_depositos", "users", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_tarjetas", "liquidaciones_tarjetas", column: "liquidacion_tarjeta_id"
  add_foreign_key "reversiones_liquidaciones_tarjetas", "users", column: "usuario_id"
  add_foreign_key "reversiones_liquidaciones_transferencias", "cabezas_asientos_contables", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_transferencias", "contabilizaciones_automaticas", column: "contabilizacion_automatica_id", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_transferencias", "liquidaciones_transferencias", column: "liquidacion_transferencia_id", on_delete: :restrict
  add_foreign_key "reversiones_liquidaciones_transferencias", "users", on_delete: :restrict
  add_foreign_key "reversiones_notas_credito_compras", "cabezas_asientos_contables", column: "cabeza_asiento_original_id", on_delete: :restrict
  add_foreign_key "reversiones_notas_credito_compras", "cabezas_asientos_contables", column: "cabeza_asiento_reverso_id", on_delete: :restrict
  add_foreign_key "reversiones_notas_credito_compras", "contabilizaciones_automaticas", column: "contabilizacion_automatica_original_id", on_delete: :restrict
  add_foreign_key "reversiones_notas_credito_compras", "contabilizaciones_automaticas", column: "contabilizacion_automatica_reversa_id", on_delete: :restrict
  add_foreign_key "reversiones_notas_credito_compras", "notas_credito_compras", column: "nota_credito_compra_id", on_delete: :restrict
  add_foreign_key "reversiones_notas_credito_compras", "users", on_delete: :restrict
  add_foreign_key "reversiones_pago_aperturas", "cabezas_asientos_contables", column: "cabeza_asiento_reverso_id"
  add_foreign_key "reversiones_pago_aperturas", "contabilizaciones_automaticas", column: "contabilizacion_automatica_original_id"
  add_foreign_key "reversiones_pago_aperturas", "pago_facturas"
  add_foreign_key "reversiones_pago_aperturas", "users"
  add_foreign_key "reversiones_pago_factura_divisas", "cabezas_asientos_contables", column: "cabeza_asiento_original_id", on_delete: :restrict
  add_foreign_key "reversiones_pago_factura_divisas", "cabezas_asientos_contables", column: "cabeza_asiento_reverso_id", on_delete: :restrict
  add_foreign_key "reversiones_pago_factura_divisas", "contabilizaciones_automaticas", column: "contabilizacion_automatica_original_id", on_delete: :restrict
  add_foreign_key "reversiones_pago_factura_divisas", "contabilizaciones_automaticas", column: "contabilizacion_automatica_reversa_id", on_delete: :restrict
  add_foreign_key "reversiones_pago_factura_divisas", "pago_facturas", on_delete: :restrict
  add_foreign_key "reversiones_pago_factura_divisas", "users", on_delete: :restrict
  add_foreign_key "reversiones_pagos_contables", "cabezas_asientos_contables", column: "cabeza_asiento_reverso_id"
  add_foreign_key "reversiones_pagos_contables", "contabilizaciones_automaticas", column: "contabilizacion_original_id"
  add_foreign_key "reversiones_pagos_contables", "pago_facturas"
  add_foreign_key "reversiones_pagos_contables", "users"
  add_foreign_key "reversiones_producciones", "producciones", on_delete: :restrict
  add_foreign_key "reversiones_producciones", "users", on_delete: :restrict
  add_foreign_key "reversiones_recepciones_compras", "recepciones_compras", column: "recepcion_compra_id"
  add_foreign_key "reversiones_recepciones_compras", "users"
  add_foreign_key "reversiones_recibos_ingresos", "cabezas_asientos_contables", column: "cabeza_asiento_original_id"
  add_foreign_key "reversiones_recibos_ingresos", "cabezas_asientos_contables", column: "cabeza_asiento_reverso_id"
  add_foreign_key "reversiones_recibos_ingresos", "contabilizaciones_automaticas", column: "contabilizacion_automatica_original_id"
  add_foreign_key "reversiones_recibos_ingresos", "recibos_ingresos"
  add_foreign_key "reversiones_recibos_ingresos", "users"
  add_foreign_key "reversiones_retenciones_aplicadas_contables", "retenciones_aplicadas_contables", column: "retencion_aplicada_contable_id"
  add_foreign_key "reversiones_retenciones_aplicadas_contables", "users", column: "usuario_id"
  add_foreign_key "roles_permisos_acciones", "permisos_acciones"
  add_foreign_key "roles_permisos_acciones", "roles"
  add_foreign_key "saldos_inventario_valorizados", "articulos"
  add_foreign_key "secuencia_comprobantes", "tipo_facturas"
  add_foreign_key "secuencia_facturas", "tipo_facturas"
  add_foreign_key "solicitudes_contables_pendientes", "cabecera_facturas"
  add_foreign_key "solicitudes_contables_pendientes", "recibos_ingresos"
  add_foreign_key "solicitudes_contables_pendientes", "users", column: "usuario_id"
  add_foreign_key "sub_tipo_articulos", "tipo_articulos"
  add_foreign_key "tasas_de_cambio", "divisas"
  add_foreign_key "tasas_de_cambio", "users"
  add_foreign_key "tasas_de_cambio", "users", column: "last_user_update_id"
  add_foreign_key "tenders_pago_factura_divisas", "configuraciones_monedas_extranjeras", column: "configuracion_moneda_extranjera_id", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "cuentas_bancarias", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "cuentas_contables", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "detalles_asientos_contables", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "divisas", column: "divisa_funcional_id", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "divisas", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "metodo_de_pago", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "pago_facturas", on_delete: :restrict
  add_foreign_key "tenders_pago_factura_divisas", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "configuraciones_monedas_extranjeras", column: "configuracion_moneda_extranjera_id", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "cuentas_bancarias", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "cuentas_contables", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "divisas", column: "divisa_funcional_id", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "divisas", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "metodo_de_pago", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "recibos_ingresos", on_delete: :restrict
  add_foreign_key "tenders_recibo_divisas", "tasas_de_cambio", on_delete: :restrict
  add_foreign_key "tipo_articulo_cuentas_contables", "configuraciones_entidades_cuentas"
  add_foreign_key "tipo_articulo_cuentas_contables", "cuentas_contables", column: "cuenta_contable_auxiliar_id"
  add_foreign_key "tipo_articulo_cuentas_contables", "cuentas_contables", column: "cuenta_contable_control_id"
  add_foreign_key "transferencias", "cuentas_bancarias", column: "cuenta_bancaria_destino_id"
  add_foreign_key "transferencias", "cuentas_bancarias", column: "cuenta_bancaria_origen_id"
  add_foreign_key "transferencias", "divisas"
  add_foreign_key "transferencias", "users", column: "last_user_update_id"
  add_foreign_key "transferencias", "users", column: "user_anulador_id"
  add_foreign_key "transferencias", "users", column: "user_creador_id"
  add_foreign_key "transiciones_mensuales_periodos_fiscales", "detalles_periodos_fiscales"
  add_foreign_key "transiciones_mensuales_periodos_fiscales", "periodos_fiscales"
  add_foreign_key "transiciones_mensuales_periodos_fiscales", "users", column: "actor_id"
  add_foreign_key "users", "imagenes"
  add_foreign_key "vehiculos", "users"
  add_foreign_key "configuraciones_reemplazos_fiscales", "users", column: "actor_id"
  add_foreign_key "reconsultas_reemplazos_fiscales", "reemplazos_fiscales_electronicos", column: "reemplazo_fiscal_electronico_id"
  add_foreign_key "reconsultas_reemplazos_fiscales", "users", column: "actor_id"
  add_foreign_key "reemplazos_fiscales_electronicos", "cabecera_facturas", column: "factura_fiscal_id"
  add_foreign_key "reemplazos_fiscales_electronicos", "cabecera_facturas", column: "factura_origen_id"
  add_foreign_key "reemplazos_fiscales_electronicos", "configuraciones_reemplazos_fiscales", column: "configuracion_reemplazo_fiscal_id"
  add_foreign_key "reemplazos_fiscales_electronicos", "users", column: "actor_id"

  # Rails no exporta funciones y triggers PostgreSQL al schema.rb.
  add_foreign_key "cheques_recibidos", "configuraciones_cheques_recibidos", column: "configuracion_cheques_recibidos_id"
  add_foreign_key "cheques_recibidos", "cuentas_contables", column: "cuenta_transitoria_id"
  add_foreign_key "cheques_recibidos", "detalles_asientos_contables"
  add_foreign_key "cheques_recibidos", "metodo_de_pago"
  add_foreign_key "cheques_recibidos", "recibos_ingresos"
  add_foreign_key "cheques_recibidos", "users"
  add_foreign_key "configuraciones_cheques_recibidos", "cuentas_contables", column: "cuenta_transitoria_id"
  add_foreign_key "configuraciones_cheques_recibidos", "users"
  add_foreign_key "liquidaciones_depositos", "cheques_recibidos", column: "cheque_recibido_id"
  add_foreign_key "cheques_recibidos", "divisas"

  add_foreign_key "rechazos_cheques_recibidos", "cheques_recibidos", column: "cheque_recibido_id"
  add_foreign_key "rechazos_cheques_recibidos", "configuraciones_cheques_recibidos", column: "configuracion_cheques_recibidos_id"
  add_foreign_key "rechazos_cheques_recibidos", "reversiones_liquidaciones_depositos", column: "reversion_liquidacion_deposito_id"
  add_foreign_key "rechazos_cheques_recibidos", "reversiones_recibos_ingresos", column: "reversion_recibo_ingreso_id"
  add_foreign_key "rechazos_cheques_recibidos", "users"

  execute File.read(Rails.root.join('db/schema_support.sql'))

  add_foreign_key "configuraciones_reconocimiento_electronico", "users", column: "actor_id"
  add_foreign_key "reconocimientos_ventas_electronicas", "cabecera_facturas"
  add_foreign_key "reconocimientos_ventas_electronicas", "configuraciones_reconocimiento_electronico", column: "configuracion_reconocimiento_electronico_id", name: "fk_recon_venta_config"
  add_foreign_key "reconocimientos_ventas_electronicas", "users", column: "actor_id"
  add_foreign_key "reconsultas_reconocimiento_electronico", "reconocimientos_ventas_electronicas", column: "reconocimiento_venta_electronica_id", name: "fk_reconsulta_recon_venta"
  add_foreign_key "reconsultas_reconocimiento_electronico", "users", column: "actor_id"
  add_foreign_key "configuraciones_reconocimiento_notas_credito", "users", column: "actor_id"
  add_foreign_key "reconsultas_notas_credito_locales", "reservas_notas_credito_electronicas_locales", column: "reserva_nota_credito_electronica_local_id", name: "fk_reconsulta_nota_elec_reserva"
  add_foreign_key "reconsultas_notas_credito_locales", "users", column: "actor_id"
  add_foreign_key "reservas_notas_credito_electronicas_locales", "cabecera_facturas"
  add_foreign_key "reservas_notas_credito_electronicas_locales", "configuraciones_reconocimiento_notas_credito", column: "configuracion_reconocimiento_nota_credito_id", name: "fk_res_nota_elec_config"
  add_foreign_key "reservas_notas_credito_electronicas_locales", "notas"
  add_foreign_key "reservas_notas_credito_electronicas_locales", "users", column: "actor_id"
end
