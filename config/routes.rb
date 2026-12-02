Rails.application.routes.draw do

  mount ActionCable.server => "/cable"

  get "up" => "health#show"
  get "up/dgii" => "health#dgii"

  scope :dgii do
    resources :send_jobs, controller: 'dgii_send_jobs', only: [:index, :show] do
      member do
        get :find_xml
        post :reconcile
        post :retry
        post :force_retry
        post :finish_initial_wait
        post :confirm_not_received
      end
      collection do
        get :operations
        post :socket_ticket
        post :pause
        post :resume
        post :resume_transmissions
        post :bulk_retry
        post :bulk_force_retry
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
  resources :movimientos_inventarios
  resources :historico_produccions
  resources :mantenimiento_formulas
  resources :formulas_productos_terminados
  resources :mantenimiento_articulos
  resources :detalle_facturas
  resources :tipo_facturas
  resources :imagenes
  get "img/:file_name" => "imagenes#file", constraints: { file_name: /[^\/]+/ }, format: false
  resources :contenido_articulos
  resources :tipo_articulos
  resources :secuencia_facturas
  resources :acciones
  resources :detalles_facturas_notas
  resources :config_articulos
  resources :configuracion_cuadres, only: [:show, :update]



  resources :roles do
    collection do
      get "filtro/:arg"        => "roles#getRolesFiltrados"
    end
  end

  resources :reportes do
    collection do
      get "custom/:tipo_reporte" => "reportes#getReportes"
    end
  end

  resources :cuadre_cajas do
    collection do
      post "custom"            => "cuadre_cajas#create"
      get "check_today_cuadre" => "cuadre_cajas#checkTodayCuadre"
      get "check_datetime_cuadre" => "cuadre_cajas#checkDateTimeCuadre"
      get "system_income_preview" => "cuadre_cajas#systemIncomePreview"
      post "prepare"           => "cuadre_cajas#prepare"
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
    collection do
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
      get "custom/stock"                               => "articulos#getStock"
      get "custom/get_actual_price_detalles"           => "articulos#getActualPriceDetalles"
    end
  end

  resources :recibos_ingresos do
    collection do
      get "filtro/:arg"                                => "recibos_ingresos#getRecibosFiltrados"
      get "revertir/:tipo/:id"                         => "recibos_ingresos#revertirRecibos"
    end
  end

  resources :cabecera_conduces do
    collection do
      get "filtro/:arg"                                => "cabecera_conduces#getConducesFiltrados"
      get "revertir/:tipo/:id"                         => "cabecera_conduces#revertirConduce"
    end
  end

  resources :suplidores do
    collection do
      get "filtro/:arg"                                => "suplidores#getSuplidoresFiltrados"
    end
  end

  resources :clientes do
    collection do
      get "filtro/:arg"                                => "clientes#getClientesFiltrados"
      get "custom/get_balances/:id"                    => "clientes#getBalances"
    end
  end

  resources :facturas_aplicadas do
    collection do
      get "custom/get_cantidad_devuelto/:ids"          => "facturas_aplicadas#getCantidadDevuelto"
    end
  end


  resources :notas do
    collection do
      post "anular_nota/:id"                           => "notas#cancelarNota"
      get "filtro/:arg"                                => "notas#getNotasFiltradas"
    end
  end

  resources :cabecera_facturas do
    collection do
      # cabecera facturas
      get "cliente/:cliente_id/pagada/:pagada"                    => "cabecera_facturas#getFacturasByClienteIdAndEstado"
      get "cliente/:id"                                           => "cabecera_facturas#getFacturasByClienteId"
      post "anular_factura/:id"                                   => "cabecera_facturas#cancelarFactura"
      patch "custom/update/:id"                                   => "cabecera_facturas#update"
      get "custom/:ruta_complemento"                              => "cabecera_facturas#custom_route"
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
      get "custom/:id/:estado"  => "secuencia_comprobantes#getPaqueteRncByEstado"
      get "filtro/:arg"         => "secuencia_comprobantes#getSecuenciaComprobantesFiltrados"
    end
  end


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

  get "ruta/test"              => "application#testFunction"

  resources :permisos do
    collection do
      get "custom/parse_permisos_front"  => "permisos#parsePermisosFront"
    end
  end

  resources :tasas_de_cambio do
    collection do
      get "custom/get_history_changes" => "tasas_de_cambio#getHistoryChanges"
    end
  end

  resources :divisas do
    collection do
      patch ":id/deactivate_or_reactivate" => "divisas#deactivateOrReactivate"
      get "custom/get_principal"           => "divisas#getPrincipalDivisa"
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

  # For details on the DSL available within this file, see http://guides.rubyonrails.org/routing.html
end
