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

ActiveRecord::Schema[7.2].define(version: 2026_12_03_190000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_trgm"
  enable_extension "pgcrypto"
  enable_extension "plpgsql"
  enable_extension "unaccent"

  create_table "acciones", force: :cascade do |t|
    t.string "nombre"
    t.string "descripcion"
    t.string "metodo"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "mostrar_front"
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
    t.string "evento_salida_factura_adelantada"
    t.boolean "is_nota"
    t.boolean "is_viaje"
    t.boolean "tiene_nota"
    t.string "aplicada_a"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "identificador"
    t.integer "pre_factura"
    t.integer "cotizacion"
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
    t.boolean "can_pagar"
    t.bigint "divisa_id"
    t.bigint "tasa_cambio_id"
    t.decimal "tasa_aplicada", precision: 20, scale: 10
    t.date "tasa_fecha_aplicada"
    t.string "divisa_codigo_snapshot"
    t.index ["divisa_id"], name: "index_cabecera_facturas_on_divisa_id"
    t.index ["tasa_cambio_id"], name: "index_cabecera_facturas_on_tasa_cambio_id"
    t.index ["cliente_id"], name: "index_cabecera_facturas_on_cliente_id"
    t.index ["suplidor_id"], name: "index_cabecera_facturas_on_suplidor_id"
    t.index ["tipo_factura_id"], name: "index_cabecera_facturas_on_tipo_factura_id"
    t.index ["user_id"], name: "index_cabecera_facturas_on_user_id"
    t.string "dgii_send_status"
    t.string "dgii_fiscal_status"
    t.string "dgii_sequence_status"
    t.boolean "dgii_contingency", default: false, null: false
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
    t.index ["periodo_fiscal_id"], name: "index_cabezas_asientos_contables_on_periodo_fiscal_id"
    t.bigint "cierre_anual_id"
    t.string "operacion_cierre_anual"
    t.index ["cierre_anual_id", "operacion_cierre_anual"], name: "idx_asientos_cierre_anual_operacion"
    t.index ["cierre_anual_id"], name: "index_cabezas_asientos_contables_on_cierre_anual_id"
    t.index ["usuario_anulador_id"], name: "index_cabezas_asientos_contables_on_usuario_anulador_id"
    t.index ["usuario_creador_id"], name: "index_cabezas_asientos_contables_on_usuario_creador_id"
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
    t.jsonb "origen_snapshot"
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
    t.index ["singleton_key"], name: "idx_config_inventario_costeo_singleton", unique: true
    t.index ["user_actualizacion_id"], name: "index_configuraciones_inventario_costeo_on_user_actualizacion_id"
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

  create_table "conciliaciones_bancarias", force: :cascade do |t|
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
    t.index ["cuenta_bancaria_id"], name: "idx_conciliaciones_bancarias_una_abierta", unique: true, where: "((estado)::text = 'abierta'::text)"
    t.index ["cuenta_bancaria_id", "fecha_desde", "fecha_hasta"], name: "idx_conciliaciones_bancarias_rango"
    t.index ["cuenta_contable_id"], name: "index_conciliaciones_bancarias_on_cuenta_contable_id"
    t.index ["divisa_id"], name: "index_conciliaciones_bancarias_on_divisa_id"
    t.index ["periodo_fiscal_id"], name: "index_conciliaciones_bancarias_on_periodo_fiscal_id"
    t.index ["usuario_creador_id"], name: "index_conciliaciones_bancarias_on_usuario_creador_id"
    t.index ["usuario_cerrador_id"], name: "index_conciliaciones_bancarias_on_usuario_cerrador_id"
    t.index ["usuario_cancelador_id"], name: "index_conciliaciones_bancarias_on_usuario_cancelador_id"
    t.check_constraint "fecha_desde <= fecha_hasta", name: "chk_conciliaciones_bancarias_fechas"
    t.check_constraint "estado::text = ANY (ARRAY['abierta'::character varying, 'cerrada'::character varying, 'cancelada'::character varying]::text[])", name: "chk_conciliaciones_bancarias_estado"
    t.check_constraint "(estado::text = 'abierta'::text AND usuario_cerrador_id IS NULL AND cerrada_at IS NULL AND usuario_cancelador_id IS NULL AND cancelada_at IS NULL AND motivo_cancelacion IS NULL) OR (estado::text = 'cerrada'::text AND usuario_cerrador_id IS NOT NULL AND cerrada_at IS NOT NULL AND usuario_cancelador_id IS NULL AND cancelada_at IS NULL AND motivo_cancelacion IS NULL) OR (estado::text = 'cancelada'::text AND usuario_cerrador_id IS NULL AND cerrada_at IS NULL AND usuario_cancelador_id IS NOT NULL AND cancelada_at IS NOT NULL AND motivo_cancelacion IS NOT NULL AND length(btrim((motivo_cancelacion)::text)) > 0)", name: "chk_conciliaciones_bancarias_cierre"
    t.check_constraint "(estado::text = 'abierta'::text AND saldo_libro_inicial IS NULL AND saldo_libro_final IS NULL AND movimientos_gl_transito IS NULL AND saldo_banco_ajustado IS NULL AND diferencia_cierre IS NULL) OR (estado::text = 'cerrada'::text AND saldo_libro_inicial IS NOT NULL AND saldo_libro_final IS NOT NULL AND movimientos_gl_transito IS NOT NULL AND saldo_banco_ajustado IS NOT NULL AND diferencia_cierre IS NOT NULL) OR (estado::text = 'cancelada'::text AND saldo_libro_inicial IS NULL AND saldo_libro_final IS NULL AND movimientos_gl_transito IS NULL AND saldo_banco_ajustado IS NULL AND diferencia_cierre IS NULL)", name: "chk_conciliaciones_bancarias_snapshots_cierre"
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
    t.index ["conciliacion_bancaria_id"], name: "index_partidas_extractos_bancarios_on_conciliacion_bancaria_id"
    t.index ["conciliacion_bancaria_id", "fecha"], name: "idx_partidas_extracto_fecha"
    t.index ["conciliacion_bancaria_id", "referencia"], name: "idx_partidas_extracto_referencia", unique: true
    t.index ["usuario_creador_id"], name: "index_partidas_extractos_bancarios_on_usuario_creador_id"
    t.check_constraint "monto <> 0::numeric", name: "chk_partida_extracto_monto"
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
    t.index ["detalle_asiento_contable_id"], name: "idx_conciliacion_match_detalle_activo", unique: true, where: "(desvinculado_at IS NULL)"
    t.index ["partida_extracto_bancario_id"], name: "idx_conciliacion_match_historial_partida"
    t.index ["partida_extracto_bancario_id"], name: "idx_conciliacion_match_partida_activa", unique: true, where: "(desvinculado_at IS NULL)"
    t.index ["usuario_desvinculador_id"], name: "index_conciliaciones_bancarias_matches_on_usuario_desvinculador_id"
    t.index ["usuario_id"], name: "index_conciliaciones_bancarias_matches_on_usuario_id"
    t.check_constraint "(desvinculado_at IS NULL AND usuario_desvinculador_id IS NULL) OR (desvinculado_at IS NOT NULL AND usuario_desvinculador_id IS NOT NULL)", name: "chk_conciliacion_match_desvinculacion"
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

  create_table "cuentas_nominales_cierre_anual", force: :cascade do |t|
    t.bigint "configuracion_cierre_anual_id", null: false
    t.bigint "cuenta_contable_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_cierre_anual_id", "cuenta_contable_id"], name: "idx_cuentas_nominales_cierre_anual_unique", unique: true
    t.index ["configuracion_cierre_anual_id"], name: "index_cuentas_nominales_cierre_anual_on_configuracion_cierre_anual_id"
    t.index ["cuenta_contable_id"], name: "index_cuentas_nominales_cierre_anual_on_cuenta_contable_id"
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
    t.index ["cuenta_bancaria_id"], name: "index_depositos_on_cuenta_bancaria_id"
    t.index ["divisa_id"], name: "index_depositos_on_divisa_id"
    t.index ["last_user_update_id"], name: "index_depositos_on_last_user_update_id"
    t.index ["user_anulador_id"], name: "index_depositos_on_user_anulador_id"
    t.index ["user_creador_id"], name: "index_depositos_on_user_creador_id"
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
    t.string "evento_salida_factura_adelantada"
    t.float "cantidad"
    t.decimal "cantidad_en_unidades", precision: 30, scale: 12
    t.string "unidad"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["articulo_id"], name: "index_detalle_conduces_on_articulo_id"
    t.index ["cabecera_conduce_id"], name: "index_detalle_conduces_on_cabecera_conduce_id"
    t.index ["detalle_factura_id"], name: "index_detalle_conduces_on_detalle_factura_id"
  end

  create_table "detalle_facturas", force: :cascade do |t|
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
    t.index ["articulo_id"], name: "index_detalle_facturas_on_articulo_id"
    t.index ["cabecera_factura_id"], name: "index_detalle_facturas_on_cabecera_factura_id"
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
    t.index ["cabecera_factura_id"], name: "index_detalle_recibos_on_cabecera_factura_id"
    t.index ["recibos_ingreso_id"], name: "index_detalle_recibos_on_recibos_ingreso_id"
  end

  create_table "detalles_asientos_contables", force: :cascade do |t|
    t.bigint "cabeza_asiento_contable_id", null: false
    t.bigint "cuenta_contable_auxiliar_id", null: false
    t.bigint "cuenta_contable_control_id", null: false
    t.float "valor_debito"
    t.float "valor_credito"
    t.decimal "valor_debito_decimal", precision: 20, scale: 6
    t.decimal "valor_credito_decimal", precision: 20, scale: 6
    t.string "tercero_type"
    t.bigint "tercero_id"
    t.string "origen_type"
    t.bigint "origen_id"
    t.string "origen_detalle_type"
    t.bigint "origen_detalle_id"
    t.jsonb "origen_detalle_snapshot"
    t.string "entidad_type"
    t.bigint "entidad_id"
    t.boolean "cuenta_comun", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cabeza_asiento_contable_id"], name: "idx_det_as_cont_cabeza_asi_cont"
    t.index ["cuenta_contable_auxiliar_id"], name: "idx_det_as_cont_cuenta_cont_aux"
    t.index ["cuenta_contable_control_id"], name: "idx_det_as_cont_cuenta_cont_cont"
    t.index ["entidad_type", "entidad_id"], name: "idx_detalles_asientos_entidad"
    t.index ["origen_type", "origen_id"], name: "idx_detalles_asientos_origen"
    t.index ["origen_detalle_type", "origen_detalle_id"], name: "idx_detalles_asientos_origen_detalle"
    t.index ["tercero_type", "tercero_id"], name: "idx_detalles_asientos_tercero"
  end

  create_table "detalles_facturas_notas", force: :cascade do |t|
    t.bigint "factura_aplicada_id", null: false
    t.bigint "articulo_id", null: false
    t.bigint "detalle_factura_id", null: false
    t.string "unidad"
    t.float "cantidad"
    t.float "cantidad_en_unidades"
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
    t.index ["actor_id"], name: "index_transiciones_mensuales_periodos_fiscales_on_actor_id"
    t.index ["detalle_periodo_fiscal_id"], name: "index_transiciones_mensuales_periodos_fiscales_on_detalle_periodo_fiscal_id"
    t.index ["periodo_fiscal_id", "fecha"], name: "idx_transiciones_mensuales_periodo_fecha"
    t.index ["periodo_fiscal_id"], name: "index_transiciones_mensuales_periodos_fiscales_on_periodo_fiscal_id"
  end

  create_table "detalles_produccion", force: :cascade do |t|
    t.bigint "produccion_id"
    t.bigint "articulo_id"
    t.float "cantidad"
    t.float "cantidad_en_unidades"
    t.string "medida"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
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
    t.index ["articulo_id"], name: "index_detalles_produccion_ingredientes_on_articulo_id"
    t.index ["detalle_produccion_id"], name: "idx_det_prod_ing_detalle"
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

  create_table "historico_producciones", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "articulo_id"
    t.float "cantidad"
    t.string "medida"
    t.string "idempotency_key", limit: 128
    t.string "request_fingerprint", limit: 64
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["articulo_id"], name: "index_historico_producciones_on_articulo_id"
    t.index ["user_id"], name: "index_historico_producciones_on_user_id"
    t.index ["idempotency_key"], name: "idx_historico_producciones_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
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

  create_table "lineas_plantillas_asientos_automaticos", force: :cascade do |t|
    t.bigint "plantilla_asiento_automatico_id", null: false
    t.integer "orden", null: false
    t.string "concepto", null: false
    t.string "lado", null: false
    t.string "importe_key", null: false
    t.string "ambito", default: "documento", null: false
    t.boolean "omitir_si_cero", default: false, null: false
    t.string "selector_tipo", null: false
    t.string "selector_entidad"
    t.string "selector_key"
    t.bigint "cuenta_contable_id"
    t.bigint "configuracion_entidad_cuenta_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["configuracion_entidad_cuenta_id"], name: "index_lineas_plantillas_asientos_automaticos_on_configuracion_entidad_cuenta_id"
    t.index ["cuenta_contable_id"], name: "index_lineas_plantillas_asientos_automaticos_on_cuenta_contable_id"
    t.index ["plantilla_asiento_automatico_id"], name: "index_lineas_plantillas_asientos_automaticos_on_plantilla_asiento_automatico_id"
    t.index ["plantilla_asiento_automatico_id", "orden"], name: "idx_lineas_plantillas_asientos_auto_orden", unique: true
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
    t.index ["articulo_id"], name: "index_movimientos_inventarios_on_articulo_id"
    t.index ["origen_type", "origen_id", "origen_detalle_type", "origen_detalle_id"], name: "index_movimientos_inventarios_on_origen_y_detalle"
    t.index ["request_key"], name: "index_movimientos_inventarios_on_request_key", unique: true, where: "request_key IS NOT NULL"
    t.index ["reversa_de_id"], name: "index_movimientos_inventarios_on_reversa_de_id", unique: true, where: "reversa_de_id IS NOT NULL"
    t.index ["user_id"], name: "index_movimientos_inventarios_on_user_id"
    t.check_constraint "origen_id IS NULL OR origen_type IS NOT NULL", name: "movimientos_inventario_origen_identidad_consistente"
    t.check_constraint "origen_detalle_id IS NULL OR origen_detalle_type IS NOT NULL", name: "movimientos_inventario_detalle_identidad_consistente"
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
    t.index ["cliente_id"], name: "index_notas_on_cliente_id"
    t.index ["anulada_por_id"], name: "index_notas_on_anulada_por_id"
    t.index ["tipo_factura_id"], name: "index_notas_on_tipo_factura_id"
    t.index ["user_id"], name: "index_notas_on_user_id"
    t.string "dgii_send_status"
    t.string "dgii_fiscal_status"
    t.string "dgii_sequence_status"
    t.boolean "dgii_contingency", default: false, null: false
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

  create_table "permisos", force: :cascade do |t|
    t.string "nombre"
    t.string "descripcion"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "controlador"
    t.boolean "mostrar_front"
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

  create_table "producciones", force: :cascade do |t|
    t.bigint "user_id"
    t.integer "numero"
    t.datetime "fecha_equivalente", precision: nil
    t.string "idempotency_key", limit: 128
    t.string "request_fingerprint", limit: 64
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.index ["idempotency_key"], name: "idx_producciones_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["user_id"], name: "index_producciones_on_user_id"
  end

  create_table "provincias", force: :cascade do |t|
    t.string "nombre"
    t.datetime "created_at", precision: nil, null: false
    t.datetime "updated_at", precision: nil, null: false
    t.string "codigo"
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

  create_table "roles", force: :cascade do |t|
    t.string "nombre"
    t.string "descripcion"
    t.string "ruta_defecto"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "estado"
    t.string "key"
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
    t.index ["tipo_factura_id"], name: "index_secuencia_facturas_on_tipo_factura_id"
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
    t.index ["cuenta_bancaria_destino_id"], name: "index_transferencias_on_cuenta_bancaria_destino_id"
    t.index ["cuenta_bancaria_origen_id"], name: "index_transferencias_on_cuenta_bancaria_origen_id"
    t.index ["divisa_id"], name: "index_transferencias_on_divisa_id"
    t.index ["last_user_update_id"], name: "index_transferencias_on_last_user_update_id"
    t.index ["user_anulador_id"], name: "index_transferencias_on_user_anulador_id"
    t.index ["user_creador_id"], name: "index_transferencias_on_user_creador_id"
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

  create_table "saldos_inventario_valorizados", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, default: "0.0", null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, default: "0.0", null: false
    t.decimal "costo_promedio_funcional", precision: 26, scale: 12, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["articulo_id"], name: "idx_saldos_inventario_valorizados_articulo", unique: true
  end

  create_table "movimientos_inventario_valorizados", force: :cascade do |t|
    t.bigint "articulo_id", null: false
    t.bigint "apertura_inventario_detalle_id"
    t.string "origen_type", null: false
    t.bigint "origen_id", null: false
    t.string "origen_detalle_type", null: false
    t.bigint "origen_detalle_id", null: false
    t.string "direccion", null: false
    t.string "request_fingerprint", null: false
    t.bigint "reversa_de_id"
    t.date "fecha_efectiva", null: false
    t.string "tipo", default: "apertura", null: false
    t.decimal "cantidad_base", precision: 30, scale: 12, null: false
    t.decimal "costo_unitario_funcional", precision: 41, scale: 27, null: false
    t.decimal "valor_funcional", precision: 24, scale: 8, null: false
    t.bigint "user_id", null: false
    t.string "request_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.check_constraint "direccion IN ('entrada', 'salida')", name: "chk_mov_inv_valorizados_direccion"
    t.index ["apertura_inventario_detalle_id"], name: "idx_movimientos_inventario_valorizados_detalle", unique: true, where: "(apertura_inventario_detalle_id IS NOT NULL)"
    t.index ["origen_type", "origen_id"], name: "idx_mov_inv_valorizados_origen"
    t.index ["origen_detalle_type", "origen_detalle_id"], name: "idx_mov_inv_valorizados_origen_detalle"
    t.index ["reversa_de_id"], name: "idx_mov_inv_valorizados_una_reversa", unique: true, where: "(reversa_de_id IS NOT NULL)"
    t.index ["articulo_id", "fecha_efectiva"], name: "idx_movimientos_inventario_valorizados_articulo_fecha"
    t.index ["articulo_id"], name: "index_movimientos_inventario_valorizados_on_articulo_id"
    t.index ["request_key"], name: "idx_movimientos_inventario_valorizados_request_key", unique: true
    t.index ["user_id"], name: "index_movimientos_inventario_valorizados_on_user_id"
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
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "transmission_started_at"
    t.index ["dgii_send_job_id", "attempt_number"], name: "index_dgii_send_job_attempts_unique_number", unique: true
    t.index ["dgii_send_job_id"], name: "index_dgii_send_job_attempts_on_dgii_send_job_id"
    t.index ["track_id"], name: "index_dgii_send_job_attempts_on_track_id"
  end

  create_table "dgii_send_jobs", force: :cascade do |t|
    t.string "document_type", null: false
    t.bigint "document_id", null: false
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
    t.string "encf"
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

  add_foreign_key "articulos", "imagenes"
  add_foreign_key "articulos", "tipo_articulos"
  add_foreign_key "apertura_inventarios", "users", column: "user_aprobador_id"
  add_foreign_key "apertura_inventarios", "users", column: "user_actualizador_id"
  add_foreign_key "apertura_inventarios", "users", column: "user_creador_id"
  add_foreign_key "apertura_inventario_detalles", "apertura_inventarios"
  add_foreign_key "apertura_inventario_detalles", "articulos"
  add_foreign_key "cabecera_conduces", "clientes"
  add_foreign_key "cabecera_conduces", "users"
  add_foreign_key "cabecera_facturas", "clientes"
  add_foreign_key "cabecera_facturas", "divisas"
  add_foreign_key "cabecera_facturas", "suplidores"
  add_foreign_key "cabecera_facturas", "tasas_de_cambio", column: "tasa_cambio_id"
  add_foreign_key "cabecera_facturas", "tipo_facturas"
  add_foreign_key "cabecera_facturas", "users"
  add_foreign_key "cabezas_asientos_contables", "periodos_fiscales"
  add_foreign_key "cabezas_asientos_contables", "cierres_anuales"
  add_foreign_key "cabezas_asientos_contables", "users", column: "usuario_anulador_id"
  add_foreign_key "cabezas_asientos_contables", "users", column: "usuario_creador_id"
  add_foreign_key "calendar_event_links", "calendar_events"
  add_foreign_key "calendar_events", "calendar_event_types"
  add_foreign_key "calendar_events", "users", column: "created_by_id"
  add_foreign_key "calendar_events", "users", column: "updated_by_id"
  add_foreign_key "camiones_viajes", "vehiculos"
  add_foreign_key "categorias_entidades_contables", "configuraciones_entidades_cuentas"
  add_foreign_key "categorias_entidades_contables", "cuentas_contables", column: "cuenta_contable_auxiliar_id"
  add_foreign_key "categorias_entidades_contables", "cuentas_contables", column: "cuenta_contable_control_id"
  add_foreign_key "cheques", "cuentas_bancarias"
  add_foreign_key "cheques", "divisas"
  add_foreign_key "cheques", "pago_facturas"
  add_foreign_key "cheques", "users", column: "last_user_update_id"
  add_foreign_key "cheques", "users", column: "user_anulador_id"
  add_foreign_key "cheques", "users", column: "user_creador_id"
  add_foreign_key "cierres_anuales", "cierres_anuales", column: "reversa_de_id"
  add_foreign_key "cierres_anuales", "periodos_fiscales"
  add_foreign_key "cierres_anuales", "users", column: "actor_id"
  add_foreign_key "choferes_viajes", "recibos_ingresos"
  add_foreign_key "choferes_viajes", "users"
  add_foreign_key "cierre_cuentas", "cuentas_contables"
  add_foreign_key "cierre_cuentas", "periodos_fiscales"
  add_foreign_key "clientes", "imagenes"
  add_foreign_key "clientes", "municipios"
  add_foreign_key "commertial_approval_receptions", "cabecera_facturas"
  add_foreign_key "commertial_approval_receptions", "suplidores"
  add_foreign_key "configuraciones_cierres_anuales", "cuentas_contables", column: "cuenta_acumulacion_id"
  add_foreign_key "configuraciones_cierres_anuales", "cuentas_contables", column: "cuenta_puente_id"
  add_foreign_key "configuraciones_cierres_anuales", "users", column: "user_actualizacion_id"
  add_foreign_key "configuraciones_inventario_costeo", "users", column: "user_actualizacion_id"
  add_foreign_key "configuraciones_entidades_cuentas", "cuentas_contables"
  add_foreign_key "contabilizaciones_automaticas", "cabezas_asientos_contables"
  add_foreign_key "contenido_articulos", "articulos"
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
  add_foreign_key "cuentas_nominales_cierre_anual", "configuraciones_cierres_anuales", column: "configuracion_cierre_anual_id"
  add_foreign_key "cuentas_nominales_cierre_anual", "cuentas_contables"
  add_foreign_key "depositos", "cuentas_bancarias"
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
  add_foreign_key "detalle_recibos", "cabecera_facturas"
  add_foreign_key "detalle_recibos", "recibos_ingresos"
  add_foreign_key "detalles_asientos_contables", "cabezas_asientos_contables"
  add_foreign_key "detalles_asientos_contables", "cuentas_contables", column: "cuenta_contable_auxiliar_id"
  add_foreign_key "detalles_asientos_contables", "cuentas_contables", column: "cuenta_contable_control_id"
  add_foreign_key "detalles_facturas_notas", "articulos"
  add_foreign_key "detalles_facturas_notas", "detalle_facturas"
  add_foreign_key "detalles_facturas_notas", "facturas_aplicadas"
  add_foreign_key "detalles_periodos_fiscales", "periodos_fiscales"
  add_foreign_key "detalles_produccion", "articulos"
  add_foreign_key "detalles_produccion", "producciones"
  add_foreign_key "detalles_produccion_ingredientes", "articulos"
  add_foreign_key "detalles_produccion_ingredientes", "detalles_produccion"
  add_foreign_key "document_references", "users", column: "referenced_by_id"
  add_foreign_key "documentos_de_identidad", "clientes"
  add_foreign_key "documentos_de_identidad", "suplidores"
  add_foreign_key "documentos_de_identidad", "users"
  add_foreign_key "ecf_receptions", "suplidores"
  add_foreign_key "entidad_cuentas_contables", "configuraciones_entidades_cuentas"
  add_foreign_key "entidad_cuentas_contables", "cuentas_contables"
  add_foreign_key "facturas_aplicadas", "cabecera_facturas"
  add_foreign_key "facturas_aplicadas", "notas"
  add_foreign_key "formulas_productos_terminados", "articulos"
  add_foreign_key "formulas_productos_terminados", "articulos", column: "articulo_combo_id"
  add_foreign_key "historico_producciones", "articulos"
  add_foreign_key "historico_producciones", "users"
  add_foreign_key "historico_produccion_ingredientes", "articulos"
  add_foreign_key "historico_produccion_ingredientes", "historico_producciones"
  add_foreign_key "inventario_idempotency_requests", "users", column: "actor_id"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "configuraciones_entidades_cuentas"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "cuentas_contables"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "plantillas_asientos_automaticos", column: "plantilla_asiento_automatico_id"
  add_foreign_key "mantenimiento_articulos", "articulos"
  add_foreign_key "mantenimiento_articulos", "users"
  add_foreign_key "modelos", "marcas"
  add_foreign_key "movimientos_inventarios", "articulos"
  add_foreign_key "movimientos_inventarios", "movimientos_inventarios", column: "reversa_de_id", name: "fk_movimientos_inventario_reversa"
  add_foreign_key "movimientos_inventarios", "users"
  add_foreign_key "movimientos_inventario_valorizados", "apertura_inventario_detalles"
  add_foreign_key "movimientos_inventario_valorizados", "articulos"
  add_foreign_key "movimientos_inventario_valorizados", "movimientos_inventario_valorizados", column: "reversa_de_id"
  add_foreign_key "movimientos_inventario_valorizados", "users"
  add_foreign_key "movimientos_viaje", "cabecera_facturas"
  add_foreign_key "movimientos_viaje", "users"
  add_foreign_key "movimientos_viaje", "vehiculos"
  add_foreign_key "municipios", "provincias"
  add_foreign_key "notas", "clientes"
  add_foreign_key "notas", "tipo_facturas"
  add_foreign_key "notas", "users"
  add_foreign_key "pago_factura_detalles", "cabecera_facturas"
  add_foreign_key "pago_factura_detalles", "pago_facturas"
  add_foreign_key "pago_facturas", "suplidores"
  add_foreign_key "pago_facturas", "tipo_facturas"
  add_foreign_key "pago_facturas", "users"
  add_foreign_key "periodos_fiscales", "users", column: "usuario_cerrador_id"
  add_foreign_key "permisos_acciones", "acciones"
  add_foreign_key "permisos_acciones", "permisos"
  add_foreign_key "producciones", "users"
  add_foreign_key "recibos_ingresos", "clientes"
  add_foreign_key "recibos_ingresos", "tipo_facturas"
  add_foreign_key "recibos_ingresos", "users"
  add_foreign_key "recibos_ingresos", "vehiculos"
  add_foreign_key "roles_permisos_acciones", "permisos_acciones"
  add_foreign_key "roles_permisos_acciones", "roles"
  add_foreign_key "saldos_inventario_valorizados", "articulos"
  add_foreign_key "secuencia_comprobantes", "tipo_facturas"
  add_foreign_key "secuencia_facturas", "tipo_facturas"
  add_foreign_key "sub_tipo_articulos", "tipo_articulos"
  add_foreign_key "tasas_de_cambio", "divisas"
  add_foreign_key "tasas_de_cambio", "users"
  add_foreign_key "tasas_de_cambio", "users", column: "last_user_update_id"
  add_foreign_key "transiciones_mensuales_periodos_fiscales", "detalles_periodos_fiscales"
  add_foreign_key "transiciones_mensuales_periodos_fiscales", "periodos_fiscales"
  add_foreign_key "transiciones_mensuales_periodos_fiscales", "users", column: "actor_id"
  add_foreign_key "tipo_articulo_cuentas_contables", "configuraciones_entidades_cuentas"
  add_foreign_key "tipo_articulo_cuentas_contables", "cuentas_contables", column: "cuenta_contable_auxiliar_id"
  add_foreign_key "tipo_articulo_cuentas_contables", "cuentas_contables", column: "cuenta_contable_control_id"
  add_foreign_key "transferencias", "cuentas_bancarias", column: "cuenta_bancaria_destino_id"
  add_foreign_key "transferencias", "cuentas_bancarias", column: "cuenta_bancaria_origen_id"
  add_foreign_key "transferencias", "divisas"
  add_foreign_key "transferencias", "users", column: "last_user_update_id"
  add_foreign_key "transferencias", "users", column: "user_anulador_id"
  add_foreign_key "transferencias", "users", column: "user_creador_id"
  add_foreign_key "users", "imagenes"
  add_foreign_key "vehiculos", "users"
  add_foreign_key "notas", "users", column: "anulada_por_id"
  add_foreign_key "cabezas_asientos_contables", "periodos_fiscales", column: "periodo_fiscal_id"
  add_foreign_key "categorias_entidades_contables", "configuraciones_entidades_cuentas", column: "configuracion_entidad_cuenta_id"
  add_foreign_key "cheques", "cuentas_bancarias", column: "cuenta_bancaria_id"
  add_foreign_key "cierre_cuentas", "cuentas_contables", column: "cuenta_contable_id"
  add_foreign_key "cierre_cuentas", "periodos_fiscales", column: "periodo_fiscal_id"
  add_foreign_key "configuraciones_entidades_cuentas", "cuentas_contables", column: "cuenta_contable_id"
  add_foreign_key "cuentas_bancarias", "cuentas_contables", column: "cuenta_contable_id"
  add_foreign_key "cuentas_bancarias", "tipo_cuentas_bancarias", column: "tipo_cuenta_bancaria_id"
  add_foreign_key "cuentas_contables", "grupos_de_cuentas", column: "grupo_cuenta_id"
  add_foreign_key "depositos", "cuentas_bancarias", column: "cuenta_bancaria_id"
  add_foreign_key "detalles_asientos_contables", "cabezas_asientos_contables", column: "cabeza_asiento_contable_id"
  add_foreign_key "detalles_periodos_fiscales", "periodos_fiscales", column: "periodo_fiscal_id"
  add_foreign_key "dgii_send_job_attempts", "dgii_send_jobs"
  add_foreign_key "entidad_cuentas_contables", "configuraciones_entidades_cuentas", column: "configuracion_entidad_cuenta_id"
  add_foreign_key "entidad_cuentas_contables", "cuentas_contables", column: "cuenta_contable_id"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "configuraciones_entidades_cuentas", column: "configuracion_entidad_cuenta_id"
  add_foreign_key "lineas_plantillas_asientos_automaticos", "cuentas_contables", column: "cuenta_contable_id"
  add_foreign_key "tipo_articulo_cuentas_contables", "configuraciones_entidades_cuentas", column: "configuracion_entidad_cuenta_id"
  add_foreign_key "conciliaciones_bancarias", "cuentas_bancarias", column: "cuenta_bancaria_id"
  add_foreign_key "conciliaciones_bancarias", "cuentas_contables", column: "cuenta_contable_id"
  add_foreign_key "conciliaciones_bancarias", "divisas", column: "divisa_id"
  add_foreign_key "conciliaciones_bancarias", "periodos_fiscales", column: "periodo_fiscal_id"
  add_foreign_key "conciliaciones_bancarias", "users", column: "usuario_creador_id"
  add_foreign_key "conciliaciones_bancarias", "users", column: "usuario_cerrador_id"
  add_foreign_key "conciliaciones_bancarias", "users", column: "usuario_cancelador_id"
  add_foreign_key "partidas_extractos_bancarios", "conciliaciones_bancarias", column: "conciliacion_bancaria_id"
  add_foreign_key "partidas_extractos_bancarios", "users", column: "usuario_creador_id"
  add_foreign_key "conciliaciones_bancarias_matches", "partidas_extractos_bancarios", column: "partida_extracto_bancario_id"
  add_foreign_key "conciliaciones_bancarias_matches", "detalles_asientos_contables", column: "detalle_asiento_contable_id"
  add_foreign_key "conciliaciones_bancarias_matches", "users", column: "usuario_id"
  add_foreign_key "conciliaciones_bancarias_matches", "users", column: "usuario_desvinculador_id"

end
