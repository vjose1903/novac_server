Rails.application.routes.draw do
  resources :entidad_cuentas_contables, only: [:index, :show, :create, :update, :destroy]
  resources :categorias_entidades_contables, only: [:index, :show, :create, :update]
  resources :sub_tipo_articulos, only: [:index, :show, :create, :update]
  resources :cuentas_bancarias, only: [:index, :show, :create, :update, :destroy]
  resources :conciliaciones_bancarias, only: [:index, :show, :create] do
    member do
      get 'candidatos' => 'conciliaciones_bancarias#candidatos'
      post 'partidas' => 'conciliaciones_bancarias#partidas'
      post 'importar_partidas' => 'conciliaciones_bancarias#importar_partidas'
      get 'transitos' => 'conciliaciones_bancarias#transitos'
      post 'transitos' => 'conciliaciones_bancarias#registrar_transito'
      get 'partidas/:partida_id/cargos_candidatos' => 'conciliaciones_bancarias#cargos_candidatos'
      post 'partidas/:partida_id/identificar_cargo' => 'conciliaciones_bancarias#identificar_cargo'
      post 'partidas/:partida_id/match' => 'conciliaciones_bancarias#match', as: :match_partida
      post 'partidas/:partida_id/unmatch' => 'conciliaciones_bancarias#unmatch', as: :unmatch_partida
      post 'close' => 'conciliaciones_bancarias#close'
      post 'cancel' => 'conciliaciones_bancarias#cancel'
    end
  end

  mount ActionCable.server => "/cable"

  get "up" => "health#show"
  get "up/dgii" => "health#dgii"

  scope :dgii do
    resources :send_jobs, controller: 'dgii_send_jobs', only: [:index, :show] do
      member do
        get :find_xml
      end
      collection do
        get :operations
        post :socket_ticket
        post :pause
        post :resume
      end
    end
  end

  scope :api do
    get "dashboard" => "dashboard#index", as: :api_dashboard
  end

  namespace :calendar do
    resources :events, only: [:index, :create, :update, :destroy]
    resources :event_types, only: [:index, :create, :update, :destroy]
    get "linkables/search" => "linkables#search"
  end

  resources :costos_fletes_historiales
  resources :provincias
  resources :municipios
  resources :incidencias
  resources :incidencia
  resources :detalles_produccion
  resources :detalle_conduces
  resources :detalle_recibos
  resources :tipo_recibos
  resources :movimientos_inventarios, only: [:index, :show, :create, :destroy]
  resources :historico_produccions
  resources :mantenimiento_formulas
  resources :formulas_productos_terminados
  resources :mantenimiento_articulos
  resources :detalle_facturas, only: [:index, :show]
  resources :detalles_facturas_notas, only: [:index, :show]
  resources :tipo_facturas
  resources :imagenes
  get "img/:file_name" => "imagenes#file", constraints: { file_name: /[^\/]+/ }, format: false
  resources :contenido_articulos
  resources :tipo_articulos, only: [:index, :show, :create, :update]
  resources :secuencia_facturas
  resources :acciones, only: [:index, :show]
  resources :config_articulos, only: [:show, :update]
  resources :grupos_de_cuentas, except: [:new, :edit]
  resources :nombre_bancos, only: [:index, :show]
  resources :configuraciones_entidades_cuentas, only: [:index, :show, :create, :update] do
    collection do
      get :opciones_alta
    end
  end
  resources :tipo_cuentas_bancarias, only: [:index, :show, :create, :update, :destroy]
  resources :configuracion_cuadres, only: [:show, :update]
  resources :plantillas_asientos_automaticos, only: [:index, :show, :create, :update] do
    member do
      post :publish
      post :archive
      post :new_version
      post :preview
    end
    collection do
      post :ensure_drafts
    end
  end
  get '/configuracion_cierre_anual' => 'configuraciones_cierres_anuales#show'
  put '/configuracion_cierre_anual' => 'configuraciones_cierres_anuales#update'
  get '/configuracion_inventario_costeo' => 'configuraciones_inventario_costeo#show'
  put '/configuracion_inventario_costeo' => 'configuraciones_inventario_costeo#update'
  post '/configuracion_inventario_costeo/simular_compra_retroactiva' => 'configuraciones_inventario_costeo#simular_compra_retroactiva'
  get '/configuracion_inventario_costeo/ultimo_costo' => 'politicas_ultimo_costo#show'
  post '/configuracion_inventario_costeo/ultimo_costo' => 'politicas_ultimo_costo#create'
  get '/configuracion_flujo_efectivo' => 'configuraciones_flujos_efectivos#show'
  post '/configuracion_flujo_efectivo' => 'configuraciones_flujos_efectivos#create'
  get '/configuracion_flujo_efectivo/diagnostico' => 'configuraciones_flujos_efectivos#diagnostico'
  get '/configuracion_moneda_extranjera' => 'configuraciones_monedas_extranjeras#show'
  post '/configuracion_moneda_extranjera' => 'configuraciones_monedas_extranjeras#create'
  get '/configuracion_liquidacion_transferencias' => 'configuraciones_liquidacion_transferencias#show'
  post '/configuracion_liquidacion_transferencias' => 'configuraciones_liquidacion_transferencias#create'
  get '/configuracion_liquidacion_depositos' => 'configuraciones_liquidaciones_depositos#show'
  post '/configuracion_liquidacion_depositos' => 'configuraciones_liquidaciones_depositos#create'
  get '/configuracion_cheques_recibidos' => 'configuraciones_cheques_recibidos#show'
  post '/configuracion_cheques_recibidos' => 'configuraciones_cheques_recibidos#create'
  get '/cheques_recibidos/:id/rechazo' => 'rechazos_cheques_recibidos#show'
  post '/cheques_recibidos/:id/rechazar' => 'rechazos_cheques_recibidos#create'
  get '/recibos_ingresos/:id/cheques_recibidos' => 'recibos_ingresos#cheques_recibidos'
  get '/recibos_ingresos/cheques_recibidos_capacidad' => 'recibos_ingresos#cheques_recibidos_capacidad'
  get '/diagnostico_conciliacion_inventario' => 'diagnosticos_inventario#conciliacion'
  get '/apertura_inventario' => 'aperturas_inventarios#show'
  post '/apertura_inventario' => 'aperturas_inventarios#create'
  put '/apertura_inventario/:id' => 'aperturas_inventarios#update'
  post '/apertura_inventario/:id/approve' => 'aperturas_inventarios#approve'
  get '/apertura_efectivo_divisa' => 'aperturas_efectivo_divisas#show'
  get '/apertura_efectivo_divisa/candidatos' => 'aperturas_efectivo_divisas#candidatos'
  post '/apertura_efectivo_divisa' => 'aperturas_efectivo_divisas#create'
  put '/apertura_efectivo_divisa/:id' => 'aperturas_efectivo_divisas#update'
  post '/apertura_efectivo_divisa/:id/approve' => 'aperturas_efectivo_divisas#approve'
  post '/apertura_efectivo_divisa/:id/discard' => 'aperturas_efectivo_divisas#discard'
  get '/aperturas_contables' => 'aperturas_contables#index'
  get '/aperturas_contables/candidatos' => 'aperturas_contables#candidatos'
  post '/aperturas_contables' => 'aperturas_contables#create'
  post '/aperturas_contables/importacion/previsualizar' => 'aperturas_contables#previsualizar_importacion'
  post '/aperturas_contables/importacion' => 'aperturas_contables#importar'
  get '/aperturas_contables/:id/archivo' => 'aperturas_contables#archivo_importado'
  post '/aperturas_contables/:id/approve' => 'aperturas_contables#approve'
  post '/aperturas_contables/:id/discard' => 'aperturas_contables#discard'
  get '/ajustes_existencia_iniciales' => 'ajustes_existencia_iniciales#index'
  post '/ajustes_existencia_iniciales' => 'ajustes_existencia_iniciales#create'
  put '/ajustes_existencia_iniciales/:id' => 'ajustes_existencia_iniciales#update'
  delete '/ajustes_existencia_iniciales/:id' => 'ajustes_existencia_iniciales#destroy'
  post '/ajustes_existencia_iniciales/:id/approve' => 'ajustes_existencia_iniciales#approve'
  post '/ajustes_existencia_iniciales/:id/reverse' => 'ajustes_existencia_iniciales#reverse'
  resources :recepciones_compras, only: %i[index create] do
    get :catalogos, on: :collection
    post :reverse, on: :member
    post :reverse_factura, on: :collection
  end

  resources :ajustes_inventario, only: %i[index create] do
    member do
      post :approve
      post :reverse
    end
  end



  resources :roles do
    collection do
      get "filtro/:arg"        => "roles#getRolesFiltrados"
    end
  end

  get "reportes/custom/:tipo_reporte" => "reportes#getReportes"

  resources :cuadre_cajas do
    collection do
      post "custom"            => "cuadre_cajas#create"
      get "check_today_cuadre" => "cuadre_cajas#checkTodayCuadre"
      get "check_datetime_cuadre" => "cuadre_cajas#checkDateTimeCuadre"
      get "system_income_preview" => "cuadre_cajas#systemIncomePreview"
      post "prepare"           => "cuadre_cajas#prepare"
      post "estado_caja"       => "cuadre_cajas#estado_caja"
      get "validar_reapertura_caja" => "cuadre_cajas#validar_reapertura_caja"
    end
    member do
      post "submit"            => "cuadre_cajas#submit"
      post "approve"           => "cuadre_cajas#approve"
      post "reject"            => "cuadre_cajas#reject"
      post "reopen"            => "cuadre_cajas#reopen"
      post "notes"             => "cuadre_cajas#update_notes"
    end
  end

  resources :documentos_de_identidad do
    collection do
      get "persona"            => "application#getPersonasOfDocumento"
    end
  end

  resources :users do
    collection do
      get "filtro/:arg"        => "users#getUsuariosFiltrados"
    end
  end

  resources :costo_fletes do
    collection do
      get "filtro/:arg"        => "costo_fletes#index"
    end
  end

  resources :producciones do
    member do
      post :revertir
    end
    collection do
      get "capacidades" => "producciones#capacidades"
      get "filtro/:arg"        => "producciones#getProduccionesFiltradas"
    end
  end

  resources :vehiculos do
    collection do
      get "filtro/:arg"        => "vehiculos#getVehiculosFiltrados"
    end
  end

  resources :marcas do
    collection do
      get "filtro/:arg"        => "marcas#getMarcasFiltradas"
    end
  end

  resources :modelos do
    collection do
      get "por_marca/:marca"                           => "modelos#getModelosPorMarca"
      get "filtro/:arg"                                => "modelos#getModelosFiltrados"
    end
  end

  resources :articulos do
    collection do
      get "check_excede/:id"                           => "articulos#checkIfExcede" #
      get "filtro/:arg"                                => "articulos#getArticulosFiltrados" #
      get "historico/:date/:articulo_id"               => "mantenimiento_articulos#getOneArticuloByDate" #

      scope "custom" do
        get "stock"                               => "articulos#getStock"
        get "get_actual_price_detalles"           => "articulos#getActualPriceDetalles"
      end
    end
  end

  resources :recibos_ingresos do
    collection do
      get "filtro/:arg"                                => "recibos_ingresos#getRecibosFiltrados"
      post :preview_asiento
      get "revertir/:tipo/:id"                         => "recibos_ingresos#revertirRecibos"
      post "revertir/:tipo/:id"                        => "recibos_ingresos#revertirRecibos"
    end
    member do
      post "revertir"                                  => "recibos_ingresos#revertirRecibos"
    end
  end

  resources :ajustes_cobros_contables, only: %i[index create] do
    collection do
      get :documentos
    end
    member do
      post :revertir
    end
  end

  resources :retenciones_aplicadas_contables, only: %i[index create] do
    collection do
      get :documentos
    end
    member do
      post :revertir
    end
  end

  resources :anticipos_contables, only: %i[index show create] do
    collection do
      get :terceros
    end
    member do
      get :documentos
      post :aplicar
      post :devolver
      post :revertir
    end
  end

  resources :liquidaciones_tarjetas, only: %i[index create] do
    collection do
      get :origenes
    end
    member do
      post :revertir
    end
  end

  resources :pago_facturas, except: [:new, :edit] do
		collection do
			get "filtro/:arg"                                => "pago_facturas#getPagosFiltrados"
      get "revertir/:tipo/:id"                         => "pago_facturas#revertirPagos"
      get "fx/estado"                                  => "pago_facturas#estado_fx"
      post "fx"                                        => "pago_facturas#create_fx"
      get "estado_local_mixto"                         => "pago_facturas#estado_local_mixto"
      post "local_mixto"                               => "pago_facturas#create_local_mixto"
		end
		member do
			post "revertir_fx"                              => "pago_facturas#revertir_fx"
      post "revertir_apertura"                        => "pago_facturas#revertir_apertura"
      post "revertir_contable"                        => "pago_facturas#revertir_contable"
		end
	end

  resources :cabecera_conduces do
    collection do
      get "filtro/:arg"                                => "cabecera_conduces#getConducesFiltrados"
      get "custom/disponibles_para_facturar"           => "cabecera_conduces#getDisponiblesParaFacturar"
    end
    member do
      post "revertir"                                  => "cabecera_conduces#revertirConduce"
    end
  end

  resources :suplidores do
    collection do
      get "filtro/:arg"                                => "suplidores#getSuplidoresFiltrados"

			scope "custom" do
				get "get_balances/:id"                         => "suplidores#getBalances"
			end
    end
  end

  resources :clientes do
    collection do
      get "filtro/:arg"                                => "clientes#getClientesFiltrados"

      scope "custom" do
        get "get_balances/:id"                         => "clientes#getBalances"
      end
    end
  end

  resources :facturas_aplicadas, only: [:index, :show] do
    collection do
      scope "custom" do
        get "get_cantidad_devuelto/:ids"          => "facturas_aplicadas#getCantidadDevuelto"
        get "despachos_disponibles/:detalle_factura_id" => "facturas_aplicadas#getDespachosDisponibles"
      end
    end
  end


  resources :notas do
    collection do
      post "anular_nota/:id"                           => "notas#cancelarNota"
      get "filtro/:arg"                                => "notas#getNotasFiltradas"
    end
  end

  resources :notas_credito_compras, only: [:index, :create] do
    member do
      post :disponer
      post :procesar
      post :revertir
    end
  end

  resources :cabecera_facturas do
    collection do
      # cabecera facturas
      patch "custom/update/:id"                                   => "cabecera_facturas#update"
      post "custom/delete"                                        => "cabecera_facturas#delete_documento_idempotente"
      get "custom/:ruta_complemento"                              => "cabecera_facturas#custom_route"
      get "cliente/:cliente_id/pagada/:pagada"                    => "cabecera_facturas#getFacturasByClienteIdAndEstado"
      get "cliente/:id"                                           => "cabecera_facturas#getFacturasByClienteId"
      post "anular_factura/:id"                                   => "cabecera_facturas#cancelarFactura"
      patch ":id/update/movimientos_viaje"                        => "cabecera_facturas#updateMovimientosViaje"
      patch ":id/convertir_viaje"                                 => "cabecera_facturas#convertir_a_viaje"
      patch ":id/desasignar_viaje"                                => "cabecera_facturas#desasignar_viaje"
      patch ":id/editar_fecha_viaje"                              => "cabecera_facturas#editar_fecha_viaje"
      patch ":id/transferir_viaje"                                => "cabecera_facturas#transferir_viaje"
      patch ":id/dgii/eNCF/replace"                               => "cabecera_facturas#remplace_encf"
    end
  end

  resources :secuencia_comprobantes do
    collection do
      get "filtro/:arg"                   => "secuencia_comprobantes#getSecuenciaComprobantesFiltrados"

      scope "custom" do
        get ":id/:estado"                 => "secuencia_comprobantes#getPaqueteRncByEstado"
      end
    end
  end

  resources :secuencia_documentos, only: [:index, :show, :update]


  # -------------------------------------------------------------------------------------------------------------------------------
  # Facturacion Electronica
  # -------------------------------------------------------------------------------------------------------------------------------
  scope :fe do
    post 'recepcion/api/ecf',           to: 'facturacion_electronica#recepcion'
    post 'aprobacioncomercial/api/ecf', to: 'facturacion_electronica#aprobacion_comercial'
  end

  scope :dgii do
    get 'login/prueba',                   to: 'facturacion_electronica#login_prueba'
    get 'service_status',                 to: 'dgii_service_statuses#index'
    get 'service_status/maintenance_windows', to: 'dgii_service_statuses#maintenance_windows'
    get 'service_status/environment',      to: 'dgii_service_statuses#environment'
    post 'service_status/socket_ticket',   to: 'dgii_service_statuses#socket_ticket'
  end

  resources :ecf_receptions, only: [:index, :show] do
    member do
      post 'approve_deny', to: 'ecf_receptions#approveDenyEcf'
    end
  end

  resources :commertial_approval_receptions, only: [:index, :show]

  # -------------------------------------------------------------------------------------------------------------------------------

  resources :permisos do
    collection do
      scope "custom" do
        get "parse_permisos_front"        => "permisos#parsePermisosFront"
      end
    end
  end

  resources :periodos_fiscales, except: [:new, :edit] do
    member do
      post "open_month" => "periodos_fiscales#openMonth"
      post "close_month" => "periodos_fiscales#closeMonth"
      post "reopen_month" => "periodos_fiscales#reopenMonth"
      post "close_year" => "periodos_fiscales#closeYear"
      post "reopen_year" => "periodos_fiscales#reopenYear"
      post "reverse_close" => "periodos_fiscales#reverseClose"
    end
    collection do
      scope "custom" do
        post "open_new_periodo" => "periodos_fiscales#openNewPeriodo"
        get "is_open_month" => "periodos_fiscales#isOpenMonth"
      end
    end
  end

  get "catalogo_de_cuentas" => "catalogo_de_cuentas#getCatalogoDeCuentas"
  get "catalogo_de_cuentas/default_structure" => "catalogo_de_cuentas#getDefaultStructure"
  post "catalogo_de_cuentas/create_default" => "catalogo_de_cuentas#createCatalogoDeCuentasDefault"

  resources :tasas_de_cambio, only: [:index, :show, :update] do
    collection do
      get "custom/get_history_changes" => "tasas_de_cambio#getHistoryChanges"
    end
  end

  resources :divisas, only: [:index, :show, :create, :update] do
    collection do
      patch ":id/deactivate_or_reactivate" => "divisas#deactivateOrReactivate"
      get "custom/get_principal"           => "divisas#getPrincipalDivisa"
    end
  end

  resources :cabezas_asientos_contables, except: [:new, :edit] do
    collection do
      get "filtro/:arg" => "cabezas_asientos_contables#getAsientosFiltrados"
    end
  end

  get "reportes_contables/libro_mayor" => "reportes_contables#libro_mayor"
  get "reportes_contables/balanza_comprobacion" => "reportes_contables#balanza_comprobacion"
  get "reportes_contables/estado_resultados" => "reportes_contables#estado_resultados"
  get "reportes_contables/balance_general" => "reportes_contables#balance_general"
  get "reportes_contables/estados_comparativos" => "estados_comparativos#show"
  get "reportes_contables/clasificaciones_patrimonio" => "estados_comparativos#clasificaciones"
  post "reportes_contables/clasificaciones_patrimonio" => "estados_comparativos#clasificar"
  get "reportes_contables/notas_estados_financieros" => "notas_estados_financieros#index"
  post "reportes_contables/notas_estados_financieros" => "notas_estados_financieros#create"
  get "reportes_contables/notas_estados_financieros/:id" => "notas_estados_financieros#show"
  get "reportes_contables/estado_flujo_efectivo/diagnostico" => "reportes_contables#estado_flujo_efectivo_diagnostico"
  get "reportes_contables/estado_flujo_efectivo/cobertura" => "reportes_contables#estado_flujo_efectivo_cobertura"
  get "reportes_contables/estado_flujo_efectivo" => "reportes_contables#estado_flujo_efectivo"
  get "reportes_contables/cuentas_cobrar_divisas" => "reportes_contables#cuentas_cobrar_divisas"
  resources :contabilizaciones_pendientes, only: [:index] do
    post :reprocesar, on: :member
  end
  resources :configuraciones_fiscales, only: [:index, :create]
  resources :configuraciones_reemplazo_fiscal_electronico, only: [:index, :create]
  resources :reemplazos_fiscales_electronicos, only: [:index] do
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_electronico, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_ventas_conduces_diferidos_electronicas, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_ventas_conduces_electronicas, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_ventas_fx_electronicas, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_ventas_contado_electronicas, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_notas_debito, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_reconocimiento_notas_debito_fx, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :configuraciones_conversiones_informativas, only: [:index, :create]
  resources :configuraciones_reconocimiento_notas_credito, only: [:index, :create] do
    get :pendientes, on: :collection
    post :reconsultar, on: :member
  end
  resources :evidencias_fiscales, only: [:index, :create]
  resources :retenciones_fiscales, only: [:index, :create] do
    post :revertir, on: :member
  end
  get 'conciliacion_fiscal' => 'conciliacion_fiscal#show'
  resources :declaraciones_fiscales, only: [:index, :show, :create] do
    get :exportar, on: :member
    post :registrar_presentacion, on: :member
    get :acuse, on: :member
    get :archivo_presentado, on: :member
  end
  resources :configuraciones_revaluacion_auxiliares_fx, only: [:index, :create]
  resources :revaluaciones_auxiliares_fx, only: [:index, :show, :create] do
    post :revertir, on: :member
  end
  get "clasificaciones_financieras_cuentas" => "clasificaciones_financieras_cuentas#index"
  put "clasificaciones_financieras_cuentas" => "clasificaciones_financieras_cuentas#update"

  resources :bancos, except: [:new, :edit] do
    collection do
      get "filtro/:arg" => "bancos#getBancosFiltrados"
    end
  end

  resources :depositos, only: [:index, :show, :create, :update] do
    collection do
      get "filtro/:arg" => "depositos#getDepositosFiltrados"
      delete "anular/:id" => "depositos#anularDeposito"
    end
    member do
      get :liquidacion
      post :atestacion_monetaria
      post :liquidar
      post 'liquidaciones/:liquidacion_id/revertir' => 'depositos#revertir_liquidacion', as: :revertir_liquidacion
    end
  end

  resources :transferencias, only: [:index, :show, :create, :update] do
    collection do
      get "filtro/:arg" => "transferencias#getTransferenciasFiltradas"
      delete "anular/:id" => "transferencias#anularTransferencia"
    end
    member do
      get :liquidaciones
      post :liquidar_salida
      post :liquidar_entrada
      post 'liquidaciones/:liquidacion_id/revertir' => 'transferencias#revertir_liquidacion', as: :revertir_liquidacion
    end
  end

  resources :cheques, except: [:new, :edit] do
    collection do
      get "filtro/:arg" => "cheques#getChequesFiltrados"
      delete "anular/:id" => "cheques#anularCheque"
    end
    member do
      get :liquidacion
      post :liquidar
      post 'liquidaciones/:liquidacion_id/revertir' => 'cheques#revertir_liquidacion', as: :revertir_liquidacion
    end
  end

  resources :cuentas_contables, only: [:index, :show, :create, :update] do
    collection do
      patch ":id/deactivate_or_reactivate" => "cuentas_contables#deactivateOrReactivate"
    end
  end

  mount_devise_token_auth_for "User", at: "auth", controllers: {
    sessions: "devise_token_auth/sessions",
    registrations: "devise_token_auth/registrations",
    token_validations: "devise_token_auth/token_validations",
  }

  post 'firebase/logos', to: 'firebase_logos#create'
  post 'firebase/logos/prelogin', to: 'firebase_logos#create_prelogin'
  post 'firebase/configuration', to: 'firebase_configuration#create'
  post 'firebase/configuration/prelogin', to: 'firebase_configuration#create_prelogin'
  post 'firebase/configuration/accounting_state', to: 'firebase_configuration#accounting_state'

  # For details on the DSL available within this file, see http://guides.rubyonrails.org/routing.html
end
