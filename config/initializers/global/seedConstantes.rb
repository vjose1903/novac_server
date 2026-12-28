G_usuarios =
[
  {
    'nombre': 'AGRODEMI',
    'usuario': 'adm01',
    'uid': 'adm01',
    'apellido': '01',
    'sexo': 'i',
    'telefono': '(809) 573-0060',
    'email': 'adm@gmail.com',
    'fecha_nacimiento': '2022-01-01',
    'role': 'V',
    'password': '1234567',
    'password_confirmation': '1234567',
    'estado': true,
  },
  {
    'nombre': 'Administrador',
    'usuario': 'ADMIN',
    'uid': 'ADMIN',
    'apellido': 'sistema',
    'sexo': 'f',
    'telefono': '(829) 292-8772',
    'email': 'admin@hotmail.com',
    'fecha_nacimiento': '2022-01-01',
    'role': 'A',
    'password': '1234567',
    'password_confirmation': '1234567',
    'estado': true,
  },
  {
    'nombre': 'Novac',
    'usuario': 'novac',
    'uid': 'novac',
    'apellido': 'system',
    'sexo': 'i',
    'telefono': '(000) 000-0000',
    'email': 'novacagrodemi@gmail.com',
    'fecha_nacimiento': '1998-03-19',
    'role': 'A',
    'password': '1234567',
    'password_confirmation': '1234567',
    'estado': true,
  },
]


G_clientes = [
  {
    'nombre': 'Cliente contado',
    'apellido': '.',
    'telefono': '(---) --------',
    'direccion': 'Autopista duarte KM 0 el Higuero',
    'sexo': 'i',
    'limite_credito': 0,
    'maximo_credito': 0,
    'vendedor_id':1
  },
]

G_documentos_de_identidad = [
  {
    'origen_type': 'User',
    'origen_entity': 'adm01',
    'descripcion': 'cedula',
    'documento': '047-0099635-0',
    'principal': true,
  },
  {
    'origen_type': 'User',
    'origen_entity': 'ADMIN',
    'descripcion': 'cedula',
    'documento': '047-0099635-0',
    'principal': true,
  },
  {
    'origen_type': 'User',
    'origen_entity': 'novac',
    'descripcion': 'cedula',
    'documento': '000-0000000-1',
    'principal': true,
  },
  {
    'origen_type': 'Cliente',
    'origen_entity': 'Cliente contado',
    'descripcion': 'cedula',
    'documento': ' ',
    'principal': true,
  },
]


G_tipos_articulo = [
  { 'descripcion': 'Materia prima',       'tipo': 'venta_normal', 'codigo': 'materia_prima' },
  { 'descripcion': 'Veterinaria',         'tipo': 'venta_normal', 'codigo': 'veterinaria' },
  { 'descripcion': 'Producto terminado',  'tipo': 'venta_normal', 'codigo': 'producto_terminado' },
  { 'descripcion': 'Nucleo',              'tipo': 'venta_normal', 'codigo': 'nucleo' },
  { 'descripcion': 'Otros',               'tipo': 'venta_normal', 'codigo': 'otros' },
]


CREATE_ACTION   = { nombre:'crear',       mostrar_front: true, descripcion: 'create',    metodo: 'create' }
READ_ALL_ACTION = { nombre:'ver todos',   mostrar_front: true, descripcion: 'read_all',  metodo: 'index'}
READ_ONE_ACTION = { nombre:'buscar uno',  mostrar_front: true, descripcion: 'read_one',  metodo: 'show'}
UPDATE_ACTION   = { nombre:'editar',      mostrar_front: true, descripcion: 'update',    metodo: 'update'}

ACCIONES_COMUNES = [ CREATE_ACTION, READ_ALL_ACTION, READ_ONE_ACTION, UPDATE_ACTION ]

ACCION_DESTROY = [{ nombre:'eliminar', mostrar_front: true, descripcion: 'destroy', metodo: 'destroy'}]


G_PERMISOS = [
  { nombre: 'recepciones de compra', mostrar_front: true, descripcion: 'recepciones_compra', controlador: 'RecepcionesCompras',
    acciones: [READ_ALL_ACTION, CREATE_ACTION, { nombre: 'reversar recepción de compra', mostrar_front: true, descripcion: 'reverse', metodo: 'reverse' }] },
  { nombre: 'articulos',                     mostrar_front: true,     descripcion: 'articulo',                          controlador: 'Articulos',                      acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'ver inventario',mostrar_front: true, descripcion: 'get_stock', metodo: 'getStock'}, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getArticulosFiltrados'}, {nombre:'verificar si excede',mostrar_front: true, descripcion: 'check_excede',metodo: 'checkIfExcede'}, {nombre:'ver formulas',mostrar_front: true, descripcion: 'read_formula',metodo: nil}, {nombre:'editar formular',mostrar_front: true, descripcion: 'update_formula', metodo: nil} ]},
  { nombre: 'conduces',                      mostrar_front: true,     descripcion: 'conduce',                           controlador: 'CabeceraConduces',               acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'despachos independientes para facturar', mostrar_front: false, descripcion: 'asignacion_conduce_factura', controlador: 'CabeceraConduces', acciones: [{ nombre: 'consultar disponibles', mostrar_front: false, descripcion: 'get_disponibles', metodo: 'getDisponiblesParaFacturar' }]},
  { nombre: 'facturas venta',                mostrar_front: true,     descripcion: 'factura_venta',                     controlador: 'CabeceraFacturas',               acciones: [*ACCIONES_COMUNES, {nombre:'buscar facturas por parametros',mostrar_front: true, descripcion: 'get_facturas_by_params', metodo: 'getFacturasByParams'}, {nombre:'comprobar serial',mostrar_front: true, descripcion: 'comprobar_serial', metodo: 'comprobarSerial'}, {nombre:'verificar si puede editar',mostrar_front: true, descripcion: 'verificate_can_update_id', metodo: 'verificateCanUpdateById'}, {nombre:'buscar viajes sin completar',mostrar_front: true, descripcion: 'get_viajes_sin_completar', metodo: 'getViajesSinCompletar'}, {nombre:'buscar facturas por cliente y estado',mostrar_front: true, descripcion: 'get_facturas_by_cliente_estado', metodo: 'getFacturasByClienteIdAndEstado'}, {nombre:'cancelar factura',mostrar_front: true, descripcion: 'cancelar_factura', metodo: 'cancelarFactura'}, {nombre:'seleccionar camion en facturacion',mostrar_front: true, descripcion: 'seleccionar_camion_en_facturacion', metodo: nil}]},
  { nombre: 'facturas compra',               mostrar_front: true,     descripcion: 'factura_compra',                    controlador: 'CabeceraFacturas',               acciones: [*ACCIONES_COMUNES, {nombre:'buscar facturas por parametros',mostrar_front: true, descripcion: 'get_facturas_by_params', metodo: 'getFacturasByParams'}, {nombre:'comprobar serial',mostrar_front: true, descripcion: 'comprobar_serial', metodo: 'comprobarSerial'}, {nombre:'verificar si puede editar',mostrar_front: true, descripcion: 'verificate_can_update_id', metodo: 'verificateCanUpdateById'}, {nombre:'buscar facturas por suplidor y estado',mostrar_front: true, descripcion: 'get_facturas_by_suplidor_estado', metodo: 'getFacturasBySuplidorIdAndEstado'}, {nombre:'cancelar factura',mostrar_front: true, descripcion: 'cancelar_factura', metodo: 'cancelarFactura'}]},
  { nombre: 'pre venta',                     mostrar_front: false,    descripcion: 'pre_venta',                         controlador: 'CabeceraFacturas',               acciones: [*ACCIONES_COMUNES, {nombre:'comprobar serial',mostrar_front: true, descripcion: 'comprobar_serial', metodo: 'comprobarSerial'}]},
  { nombre: 'cotizaciones',                  mostrar_front: true,     descripcion: 'cotizacion',                        controlador: 'CabeceraFacturas',               acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY]},
  { nombre: 'notas crédito',                 mostrar_front: true,     descripcion: 'nota_credito',                      controlador: 'Nota',                           acciones: [*ACCIONES_COMUNES, {nombre:'cancelar nota',mostrar_front: true, descripcion: 'cancelar_nota', metodo: 'cancelarNota'}, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getNotasFiltradas'}]},
  { nombre: 'notas crédito de compra',        mostrar_front: true,     descripcion: 'notas_credito_compras',               controlador: 'NotasCreditoCompras',             acciones: [CREATE_ACTION, READ_ALL_ACTION, { nombre: 'disponer captura', mostrar_front: true, descripcion: 'disponer', metodo: 'disponer' }, { nombre: 'contabilizar', mostrar_front: true, descripcion: 'procesar', metodo: 'procesar' }, { nombre: 'revertir', mostrar_front: true, descripcion: 'revertir', metodo: 'revertir' }]},
  { nombre: 'notas débito',                  mostrar_front: true,     descripcion: 'nota_debito',                       controlador: 'Nota',                           acciones: [*ACCIONES_COMUNES, {nombre:'cancelar nota',mostrar_front: true, descripcion: 'cancelar_nota', metodo: 'cancelarNota'}, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getNotasFiltradas'}]},
  { nombre: 'facturas en notas',             mostrar_front: true,     descripcion: 'facturas_aplicadas',                controlador: 'FacturaAplicada',                acciones: [{nombre:'buscar cantidad devuelto',mostrar_front: true, descripcion: 'get_cantidad_devuelto', metodo: 'getCantidadDevuelto'}]},
  { nombre: 'clientes',                      mostrar_front: true,     descripcion: 'cliente',                           controlador: 'Clientes',                       acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getClientesFiltrados'} ]},
  { nombre: 'costos fletes',                 mostrar_front: true,     descripcion: 'costo_flete',                       controlador: 'CostoFletes',                    acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'detalles factura',              mostrar_front: true,     descripcion: 'detalle_factura',                   controlador: 'DetalleFacturas',                acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'historicos producciones',       mostrar_front: true,     descripcion: 'historico_produccion',              controlador: 'HistoricoProduccions',           acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'imagenes',                      mostrar_front: true,     descripcion: 'imagen',                            controlador: 'Imagenes',                       acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'calendario',                     mostrar_front: true,     descripcion: 'calendario',                       controlador: 'Calendar::Events',               acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'ver tipos de evento', mostrar_front: true, descripcion: 'read_event_types', metodo: 'eventTypes'}, {nombre:'crear tipos de evento', mostrar_front: true, descripcion: 'create_event_type', metodo: 'createEventType'}, {nombre:'editar tipos de evento', mostrar_front: true, descripcion: 'update_event_type', metodo: 'updateEventType'}, {nombre:'desactivar tipos de evento', mostrar_front: true, descripcion: 'destroy_event_type', metodo: 'destroyEventType'}, {nombre:'buscar entidades relacionables', mostrar_front: true, descripcion: 'search_linkables', metodo: 'searchLinkables'} ]},
  { nombre: 'cuadres caja',                  mostrar_front: true,     descripcion: 'cuadre_caja',                       controlador: 'CuadreCajas',                    acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'verificar cuadre del dia',mostrar_front: true, descripcion: 'check_today_cuadre', metodo: 'checkTodayCuadre'}, {nombre:'preparar cuadre',mostrar_front: true, descripcion: 'prepare', metodo: 'prepare'}, {nombre:'previsualizar ingresos del sistema',mostrar_front: true, descripcion: 'system_income_preview', metodo: 'systemIncomePreview'}, {nombre:'enviar cuadre',mostrar_front: true, descripcion: 'submit', metodo: 'submit'}, {nombre:'aprobar cuadre',mostrar_front: true, descripcion: 'approve', metodo: 'approve'}, {nombre:'rechazar cuadre',mostrar_front: true, descripcion: 'reject', metodo: 'reject'}, {nombre:'reabrir cuadre',mostrar_front: true, descripcion: 'reopen', metodo: 'reopen'}, {nombre:'reabrir caja operativa',mostrar_front: true, descripcion: 'reopen_caja', metodo: 'estado_caja'}, {nombre:'configuracion cuadre',mostrar_front: true, descripcion: 'configuracion_cuadre', metodo: nil} ]},
  { nombre: 'mantenimientos articulos',      mostrar_front: true,     descripcion: 'mantenimiento_articulo',            controlador: 'MantenimientoArticulos',         acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar articulo por fecha',mostrar_front: true, descripcion: 'get_one_articulo_date', metodo: 'getOneArticuloByDate'} ]},
  { nombre: 'marcas',                        mostrar_front: true,     descripcion: 'marca',                             controlador: 'Marcas',                         acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getMarcasFiltradas'} ]},
  { nombre: 'modelos',                       mostrar_front: true,     descripcion: 'modelo',                            controlador: 'Modelos',                        acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'ver modelos por marca',mostrar_front: true, descripcion: 'get_modelos_by_marca', metodo: 'getModelosPorMarca'}, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getModelosFiltrados'} ]},
  { nombre: 'movimientos de inventarios',    mostrar_front: true,     descripcion: 'movimiento_inventario',             controlador: 'MovimientosInventarios',         acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'municipios',                    mostrar_front: true,     descripcion: 'municipio',                         controlador: 'Municipios',                     acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY]},
  { nombre: 'producciones',                  mostrar_front: true,     descripcion: 'produccion',                        controlador: 'Producciones',                   acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getProduccionesFiltradas'}, {nombre:'revertir producción', mostrar_front: true, descripcion: 'revertir', metodo: 'revertir'} ]},
  { nombre: 'provincias',                    mostrar_front: true,     descripcion: 'provincia',                         controlador: 'Provincias',                     acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'recibos ingreso',               mostrar_front: true,     descripcion: 'recibo_ingreso',                    controlador: 'RecibosIngresos',                acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getRecibosFiltrados'}, {nombre:'revertir recibo',mostrar_front: true, descripcion: 'revertir_recibo', metodo: 'revertirRecibos'} ]},
  { nombre: 'pago facturas compra',            mostrar_front: true,     descripcion: 'pagos_compras',                    controlador: 'PagoFactura',                   acciones: [*ACCIONES_COMUNES, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getPagosFiltrados'}, {nombre:'revertir pago', mostrar_front: true, descripcion: 'revertir_pago', metodo: 'revertirPagos'} ]},
  { nombre: 'reportes',                      mostrar_front: true,     descripcion: 'reporte',                           controlador: 'Reportes',                       acciones: [{nombre:'ver reportes', mostrar_front: true, descripcion: 'get_reportes', metodo: 'getReportes'} ]},
  { nombre: 'comprobantes fiscales',         mostrar_front: true,     descripcion: 'secuencia_comprobante',             controlador: 'SecuenciaComprobantes',          acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getSecuenciaComprobantesFiltrados'}, {nombre:'buscar comprobanrte por estado',mostrar_front: true, descripcion: 'get_paquete_rnc_estado', metodo: 'getPaqueteRncByEstado'} ]},
  { nombre: 'suplidores',                    mostrar_front: true,     descripcion: 'suplidor',                          controlador: 'Suplidores',                     acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar nombres de suplidores',mostrar_front: true, descripcion: 'get_nombres_suplidores', metodo: 'getNombresSuplidores'}, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getSuplidoresFiltrados'} ]},
  { nombre: 'tipos articulos',               mostrar_front: true,     descripcion: 'tipo_articulo',                     controlador: 'TipoArticulos',                  acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'sub tipos articulos',           mostrar_front: true,     descripcion: 'sub_tipo_articulo',                 controlador: 'SubTipoArticulos',               acciones: [*ACCIONES_COMUNES]},
  { nombre: 'tipos facturas',                mostrar_front: true,     descripcion: 'tipo_factura',                      controlador: 'TipoFacturas',                   acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'tipos recibos',                 mostrar_front: true,     descripcion: 'tipo_recibo',                       controlador: 'TipoRecibos',                    acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'empleados',                     mostrar_front: true,     descripcion: 'user',                              controlador: 'Users',                          acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getUsuariosFiltrados'} ]},
  { nombre: 'vehiculos',                     mostrar_front: true,     descripcion: 'vehiculo',                          controlador: 'Vehiculos',                      acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getVehiculosFiltrados'}  ]},
  { nombre: 'sesion de usuario',             mostrar_front: true,     descripcion: 'device',                            controlador: 'devise_token_auth/sessions',     acciones: [{nombre:'iniciar sesión', mostrar_front: true, descripcion: 'login', metodo: 'create'}]},
  { nombre: 'roles',                         mostrar_front: true,     descripcion: 'role',                              controlador: 'Roles',                          acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, {nombre:'buscar filtrados',mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getRolesFiltrados'}]},
  { nombre: 'periodo fiscal',                mostrar_front: true,     descripcion: 'periodo_fiscal',                    controlador: 'PeriodoFiscal',                 acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY, { nombre:'abrir nuevo periodo', mostrar_front: true, descripcion: 'open_new_periodo', metodo: 'openNewPeriodo' }, { nombre:'abrir mes', mostrar_front: true, descripcion:'open_month', metodo:'openMonth'}, { nombre:'cerrar mes', mostrar_front: true, descripcion:'close_month', metodo:'closeMonth'}, { nombre:'reabrir mes', mostrar_front: true, descripcion:'reopen_month', metodo:'reopenMonth'}, {nombre:'cerrar ejercicio', mostrar_front: true, descripcion:'close_year', metodo:'closeYear'}, {nombre:'reabrir ejercicio', mostrar_front: true, descripcion:'reopen_year', metodo:'reopenYear'}, {nombre:'reversar cierre anual', mostrar_front: true, descripcion:'reverse_close', metodo:'reverseClose'}]},
  { nombre: 'grupos de cuentas contables',   mostrar_front: true,     descripcion: 'grupo_cuenta',                     controlador: 'GrupoCuenta',                   acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'plantillas de asientos automáticos', mostrar_front: true, descripcion: 'asiento_automatico', controlador: 'PlantillasAsientosAutomaticos', acciones: [*ACCIONES_COMUNES, {nombre:'publicar', mostrar_front: true, descripcion:'publish', metodo:'publish'}, {nombre:'archivar', mostrar_front: true, descripcion:'archive', metodo:'archive'}, {nombre:'crear versión', mostrar_front: true, descripcion:'version', metodo:'new_version'}, {nombre:'previsualizar', mostrar_front: true, descripcion:'preview', metodo:'preview'}]},
  { nombre: 'configuración cierre anual', mostrar_front: true, descripcion: 'configuracion_cierre_anual', controlador: 'ConfiguracionesCierresAnuales', acciones: [READ_ONE_ACTION, UPDATE_ACTION]},
  { nombre: 'configuración de efectivo y equivalentes', mostrar_front: true, descripcion: 'configuracion_flujo_efectivo', controlador: 'ConfiguracionesFlujosEfectivos', acciones: [READ_ONE_ACTION, CREATE_ACTION]},
  { nombre: 'política de moneda extranjera', mostrar_front: true, descripcion: 'configuracion_moneda_extranjera', controlador: 'ConfiguracionesMonedasExtranjeras', acciones: [READ_ONE_ACTION, CREATE_ACTION]},
  { nombre: 'configuración de liquidaciones de transferencias', mostrar_front: true, descripcion: 'configuracion_liquidacion_transferencia', controlador: 'ConfiguracionesLiquidacionTransferencias', acciones: [READ_ONE_ACTION, CREATE_ACTION]},
  { nombre: 'configuración de liquidaciones de depósitos', mostrar_front: true, descripcion: 'configuracion_liquidacion_deposito', controlador: 'ConfiguracionesLiquidacionesDepositos', acciones: [READ_ONE_ACTION, CREATE_ACTION]},
  { nombre: 'configuración de cheques recibidos', mostrar_front: true, descripcion: 'configuracion_cheques_recibidos', controlador: 'ConfiguracionesChequesRecibidos', acciones: [READ_ONE_ACTION, CREATE_ACTION]},
  { nombre: 'rechazo de cheques recibidos', mostrar_front: true, descripcion: 'cheque_recibido', controlador: 'RechazosChequesRecibidos', acciones: [READ_ONE_ACTION, {nombre: 'Rechazar', mostrar_front: true, descripcion: 'rechazar', metodo: 'create'}]},
  { nombre: 'políticas de inventario y costeo', mostrar_front: true, descripcion: 'configuracion_inventario_costeo', controlador: 'ConfiguracionesInventarioCosteo', acciones: [READ_ONE_ACTION, UPDATE_ACTION]},
  { nombre: 'diagnóstico conciliación de inventario', mostrar_front: true, descripcion: 'diagnostico_conciliacion_inventario', controlador: 'DiagnosticosInventario', acciones: [{ nombre: 'consultar diagnóstico', mostrar_front: true, descripcion: 'read_all', metodo: 'conciliacion' }]},
  { nombre: 'apertura inventario', mostrar_front: true, descripcion: 'apertura_inventario', controlador: 'AperturasInventarios', acciones: [CREATE_ACTION, READ_ONE_ACTION, UPDATE_ACTION, { nombre: 'aprobar', mostrar_front: true, descripcion: 'approve', metodo: 'approve' }]},
  { nombre: 'apertura de efectivo en moneda extranjera', mostrar_front: true, descripcion: 'apertura_efectivo_divisa', controlador: 'AperturasEfectivoDivisas', acciones: [READ_ONE_ACTION, CREATE_ACTION, UPDATE_ACTION, { nombre: 'consultar líneas GL de apertura', mostrar_front: true, descripcion: 'read_candidates', metodo: 'candidatos' }, { nombre: 'aprobar posición inicial de efectivo FX', mostrar_front: true, descripcion: 'approve', metodo: 'approve' }, { nombre: 'descartar borrador de apertura FX', mostrar_front: true, descripcion: 'discard', metodo: 'discard' }]},
  { nombre: 'apertura contable', mostrar_front: true, descripcion: 'apertura_contable', controlador: 'AperturasContables', acciones: [READ_ALL_ACTION, CREATE_ACTION, { nombre: 'consultar asientos de apertura', mostrar_front: true, descripcion: 'read_candidates', metodo: 'candidatos' }, { nombre: 'aprobar apertura contable', mostrar_front: true, descripcion: 'approve', metodo: 'approve' }, { nombre: 'descartar apertura contable', mostrar_front: true, descripcion: 'discard', metodo: 'discard' }]},
  { nombre: 'ajuste inicial de inventario', mostrar_front: true, descripcion: 'ajuste_existencia_inicial', controlador: 'AjustesExistenciaIniciales', acciones: [CREATE_ACTION, READ_ONE_ACTION, UPDATE_ACTION, *ACCION_DESTROY, { nombre: 'aprobar', mostrar_front: true, descripcion: 'approve', metodo: 'approve' }, { nombre: 'revertir', mostrar_front: true, descripcion: 'reverse', metodo: 'reverse' }]},
  { nombre: 'ajustes de inventario', mostrar_front: true, descripcion: 'ajuste_inventario', controlador: 'AjustesInventario', acciones: [CREATE_ACTION, READ_ONE_ACTION, { nombre: 'aprobar', mostrar_front: true, descripcion: 'approve', metodo: 'approve' }, { nombre: 'revertir', mostrar_front: true, descripcion: 'reverse', metodo: 'reverse' }]},
  { nombre: 'cuentas contables',             mostrar_front: true,     descripcion: 'cuenta_contable',                  controlador: 'CuentaContable',                acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'cierre de cuentas contables',   mostrar_front: true,     descripcion: 'cierre_cuenta',                    controlador: 'CierreCuenta',                  acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'configuracion cuentas contables', mostrar_front: true,   descripcion: 'configuracion_entidad_cuenta',    controlador: 'ConfiguracionEntidadCuenta',     acciones: [CREATE_ACTION, READ_ALL_ACTION, READ_ONE_ACTION, UPDATE_ACTION]},
  { nombre: 'tipo de cuenta bancaria',       mostrar_front: true,     descripcion: 'tipo_cuenta_bancaria',             controlador: 'TipoCuentaBancaria',            acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'banco',                         mostrar_front: true,     descripcion: 'banco',                            controlador: 'Banco',                          acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'cuenta_bancaria',               mostrar_front: true,     descripcion: 'cuenta_bancaria',                  controlador: 'CuentaBancaria',                acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'asiento contable',              mostrar_front: true,     descripcion: 'cabeza_asiento_contable',          controlador: 'CabezaAsientoContable',         acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'reportes contables',            mostrar_front: true,     descripcion: 'reportes_contables',               controlador: 'ReportesContables',              acciones: [{nombre:'consultar libro mayor', mostrar_front: true, descripcion:'read_libro_mayor', metodo:'libro_mayor'}, {nombre:'consultar balanza de comprobación', mostrar_front: true, descripcion:'read_balanza_comprobacion', metodo:'balanza_comprobacion'}, {nombre:'consultar Estado de Resultados', mostrar_front: true, descripcion:'read_estado_resultados', metodo:'estado_resultados'}, {nombre:'consultar Balance General', mostrar_front: true, descripcion:'read_balance_general', metodo:'balance_general'}, {nombre:'diagnosticar preparación de flujo de efectivo', mostrar_front: true, descripcion:'read_estado_flujo_efectivo', metodo:'estado_flujo_efectivo_diagnostico'}, {nombre:'consultar CxC por divisa', mostrar_front: true, descripcion:'read_cuentas_cobrar_divisas', metodo:'cuentas_cobrar_divisas'}, {nombre:'consultar estados comparativos', mostrar_front: true, descripcion:'read_estados_comparativos', metodo:'show'}, {nombre:'consultar clasificación de patrimonio', mostrar_front: true, descripcion:'read_clasificacion_patrimonio', metodo:'clasificaciones'}, {nombre:'registrar clasificación de patrimonio', mostrar_front: true, descripcion:'create_clasificacion_patrimonio', metodo:'clasificar'}, {nombre:'consultar notas de estados financieros', mostrar_front: true, descripcion:'read_nota_estado_financiero', metodo:'index'}, {nombre:'registrar notas de estados financieros', mostrar_front: true, descripcion:'create_nota_estado_financiero', metodo:'create'}, {nombre:'consultar pendientes contables', mostrar_front: true, descripcion:'read_pendientes_contables', metodo:'index'}, {nombre:'reprocesar contabilización', mostrar_front: true, descripcion:'reprocess_contabilizacion', metodo:'reprocesar'}]},
  { nombre: 'conciliación bancaria', mostrar_front: true, descripcion: 'conciliacion_bancaria', controlador: 'ConciliacionesBancarias', acciones: [READ_ALL_ACTION, READ_ONE_ACTION, CREATE_ACTION, { nombre: 'consultar líneas GL conciliables', mostrar_front: true, descripcion: 'read_candidates', metodo: 'candidatos' }, { nombre: 'registrar partida de extracto', mostrar_front: true, descripcion: 'add_line', metodo: 'partidas' }, { nombre: 'identificar cargo bancario', mostrar_front: true, descripcion: 'identificar_cargo', metodo: 'identificar_cargo' }, { nombre: 'emparejar partida bancaria', mostrar_front: true, descripcion: 'match', metodo: 'match' }, { nombre: 'desvincular match bancario', mostrar_front: true, descripcion: 'unmatch', metodo: 'unmatch' }, { nombre: 'cerrar conciliación bancaria', mostrar_front: true, descripcion: 'close', metodo: 'close' }, { nombre: 'cancelar conciliación bancaria abierta', mostrar_front: true, descripcion: 'cancel', metodo: 'cancel' }]},
  { nombre: 'liquidaciones de tarjetas', mostrar_front: true, descripcion: 'liquidaciones_tarjetas', controlador: 'LiquidacionesTarjetas', acciones: [{ nombre: 'consultar liquidaciones', mostrar_front: true, descripcion: 'read', metodo: 'index' }, { nombre: 'registrar liquidación', mostrar_front: true, descripcion: 'create', metodo: 'create' }, { nombre: 'revertir liquidación', mostrar_front: true, descripcion: 'revertir', metodo: 'revertir' }]},
  { nombre: 'retenciones aplicadas contables', mostrar_front: true, descripcion: 'retenciones_aplicadas_contables', controlador: 'RetencionesAplicadasContables', acciones: [{ nombre: 'consultar retenciones aplicadas', mostrar_front: true, descripcion: 'read', metodo: 'index' }, { nombre: 'registrar retención aplicada', mostrar_front: true, descripcion: 'create', metodo: 'create' }, { nombre: 'revertir retención aplicada', mostrar_front: true, descripcion: 'reverse', metodo: 'revertir' }]},
  { nombre: 'anticipos contables', mostrar_front: true, descripcion: 'anticipos_contables', controlador: 'AnticiposContables', acciones: [{ nombre: 'consultar anticipos', mostrar_front: true, descripcion: 'read', metodo: 'index' }, { nombre: 'registrar anticipo', mostrar_front: true, descripcion: 'create', metodo: 'create' }, { nombre: 'aplicar anticipo', mostrar_front: true, descripcion: 'apply', metodo: 'aplicar' }, { nombre: 'devolver anticipo', mostrar_front: true, descripcion: 'refund', metodo: 'devolver' }, { nombre: 'revertir anticipo', mostrar_front: true, descripcion: 'reverse', metodo: 'revertir' }]},
  { nombre: 'clasificación financiera de cuentas', mostrar_front: true, descripcion: 'clasificacion_financiera_cuenta', controlador: 'ClasificacionesFinancierasCuentas', acciones: [{ nombre: 'consultar clasificaciones', mostrar_front: true, descripcion: 'read_all', metodo: 'index' }, { nombre: 'registrar clasificación', mostrar_front: true, descripcion: 'update', metodo: 'update' }]},
  { nombre: 'configuración fiscal', mostrar_front: true, descripcion: 'configuracion_fiscal', controlador: 'ConfiguracionesFiscales', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'reconocimiento de ventas electrónicas con conduces', mostrar_front: true, descripcion: 'configuracion_reconocimiento_ventas_conduces_electronicas', controlador: 'ConfiguracionesReconocimientoVentasConducesElectronicas', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'reconocimiento de ventas electrónicas en divisas', mostrar_front: true, descripcion: 'configuracion_reconocimiento_ventas_fx_electronicas', controlador: 'ConfiguracionesReconocimientoVentasFxElectronicas', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'reconocimiento de ventas electrónicas de contado', mostrar_front: true, descripcion: 'configuracion_reconocimiento_ventas_contado_electronicas', controlador: 'ConfiguracionesReconocimientoVentasContadoElectronicas', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'reconocimiento de documentos electrónicos', mostrar_front: true, descripcion: 'configuracion_reconocimiento_electronico', controlador: 'ConfiguracionesReconocimientoElectronico', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'reconocimiento de notas de crédito electrónicas', mostrar_front: true, descripcion: 'configuracion_reconocimiento_notas_credito', controlador: 'ConfiguracionesReconocimientoNotasCredito', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'evidencias fiscales', mostrar_front: true, descripcion: 'evidencia_fiscal', controlador: 'EvidenciasFiscales', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'retenciones fiscales', mostrar_front: true, descripcion: 'retencion_fiscal', controlador: 'RetencionesFiscales', acciones: [READ_ALL_ACTION, CREATE_ACTION, { nombre: 'revertir', mostrar_front: true, descripcion: 'reverse', metodo: 'revertir' }]},
  { nombre: 'conciliación fiscal', mostrar_front: true, descripcion: 'conciliacion_fiscal', controlador: 'ConciliacionFiscal', acciones: [READ_ONE_ACTION]},
  { nombre: 'declaraciones fiscales', mostrar_front: true, descripcion: 'declaracion_fiscal', controlador: 'DeclaracionesFiscales', acciones: [READ_ALL_ACTION, READ_ONE_ACTION, CREATE_ACTION, { nombre: 'exportar', mostrar_front: true, descripcion: 'export', metodo: 'exportar' }, { nombre: 'registrar presentación externa', mostrar_front: true, descripcion: 'presentar', metodo: 'registrar_presentacion' }, { nombre: 'consultar acuse externo', mostrar_front: true, descripcion: 'acuse', metodo: 'acuse' }]},
  { nombre: 'configuración de revaluación de auxiliares FX', mostrar_front: true, descripcion: 'configuracion_revaluacion_auxiliar_fx', controlador: 'ConfiguracionesRevaluacionAuxiliaresFx', acciones: [READ_ALL_ACTION, CREATE_ACTION]},
  { nombre: 'revaluación de auxiliares FX', mostrar_front: true, descripcion: 'revaluacion_auxiliar_fx', controlador: 'RevaluacionesAuxiliaresFx', acciones: [READ_ALL_ACTION, READ_ONE_ACTION, CREATE_ACTION, { nombre: 'revertir', mostrar_front: true, descripcion: 'update', metodo: 'revertir' }]},
  { nombre: 'categoria de entidad contable', mostrar_front: true,     descripcion: 'categoria_entidad_contable',       controlador: 'CategoriaEntidadContable',      acciones: [*ACCIONES_COMUNES ]},
  { nombre: 'entidad cuenta contable',        mostrar_front: true,     descripcion: 'entidad_cuenta_contable',          controlador: 'EntidadCuentaContable',          acciones: [*ACCIONES_COMUNES ]},
  { nombre: 'deposito',                      mostrar_front: true,     descripcion: 'deposito',                         controlador: 'Deposito',                       acciones: [*ACCIONES_COMUNES, { nombre:'anular deposito', mostrar_front: true, descripcion: 'anular_deposito', metodo: 'anularDeposito'}, { nombre:'consultar liquidación contable', mostrar_front: true, descripcion:'read_one', metodo:'liquidacion'}, { nombre:'liquidar depósito', mostrar_front: true, descripcion:'liquidar', metodo:'liquidar'}, { nombre:'revertir liquidación del depósito', mostrar_front: true, descripcion:'revertir_liquidacion', metodo:'revertir_liquidacion'} ]},
  { nombre: 'transferencia',                 mostrar_front: true,     descripcion: 'transferencia',                    controlador: 'Transferencia',                  acciones: [*ACCIONES_COMUNES, { nombre:'anular transferencia', mostrar_front: true, descripcion: 'anular_transferencia', metodo: 'anularTransferencia'}, { nombre:'liquidar salida', mostrar_front:true, descripcion:'liquidar_salida', metodo:'liquidar_salida'}, { nombre:'liquidar entrada', mostrar_front:true, descripcion:'liquidar_entrada', metodo:'liquidar_entrada'}, { nombre:'revertir liquidación', mostrar_front:true, descripcion:'revertir_liquidacion', metodo:'revertir_liquidacion'} ]},
  { nombre: 'cheque',                        mostrar_front: true,     descripcion: 'cheque',                           controlador: 'Cheque',                         acciones: [*ACCIONES_COMUNES, { nombre:'anular cheque', mostrar_front: true, descripcion: 'anular_cheque', metodo: 'anularCheque'}, { nombre: 'buscar filtrados', mostrar_front: true, descripcion: 'get_filtrados', metodo: 'getChequesFiltrados' }, { nombre: 'consultar liquidación contable', mostrar_front: true, descripcion: 'read_one', metodo: 'liquidacion'}, { nombre: 'liquidar cheque', mostrar_front: true, descripcion: 'liquidar', metodo: 'liquidar'}, { nombre: 'revertir liquidación de cheque', mostrar_front: true, descripcion: 'revertir_liquidacion', metodo: 'revertir_liquidacion'} ]},
  { nombre: 'divisa',                        mostrar_front: true,     descripcion: 'divisa',                            controlador: 'Divisa',                         acciones: [*ACCIONES_COMUNES, *ACCION_DESTROY ]},
  { nombre: 'tasa de cambio',                mostrar_front: true,     descripcion: 'tasa_cambio',                       controlador: 'TasaCambio',                     acciones: [ {nombre:'ver todos', mostrar_front: true, descripcion: 'read_all', metodo: 'index'}, {nombre:'buscar uno', mostrar_front: true, descripcion: 'read_one', metodo: 'show'}, {nombre:'editar', mostrar_front: true, descripcion: 'update', metodo: 'update'}, {nombre:'obtener historicos de tasas de cambio', mostrar_front: true, descripcion: 'get_history_changes', metodo: 'getHistoryChanges'} ]},
  { nombre: 'Recepcion Ecf',                 mostrar_front: true,     descripcion: 'ecf_reception',                     controlador: 'EcfReception',                   acciones: [READ_ALL_ACTION, READ_ONE_ACTION, { nombre: 'Responder recibo de factura', mostrar_front: true, descripcion: 'response_receive', metodo: 'approveDenyEcf'}]},
  { nombre: 'cola de envíos DGII',           mostrar_front: true,     descripcion: 'dgii_send_jobs',                    controlador: 'DgiiSendJobs',                   acciones: [READ_ALL_ACTION, READ_ONE_ACTION, { nombre: 'administrar worker DGII', mostrar_front: true, descripcion: 'manage_worker', metodo: nil}]},
  { nombre: 'Aprobaciónes comerciales',      mostrar_front: true,     descripcion: 'commertial_approval_reception',     controlador: 'CommertialApprovalReception',    acciones: [READ_ALL_ACTION, READ_ONE_ACTION]}
]

# ejemplo de permisos_acciones
# {permiso_descripcion:'algo', acciones:['descripcion', 'descripcion2']}
G_ROLES_CUSTOM = [
  {  nombre: 'Chofer', key: 'chofer', descripcion: 'Persona encargada de realizar los viajes de pedidos a los clientes.', ruta_defecto:'/', estado: true, permisos_acciones: []},
  {  nombre: "Vendedor", key:'vendedor', descripcion: "Persona encargada de captar clientes para la empresa.", ruta_defecto:"/", estado: true, permisos_acciones: []}
]

G_CONFIG_ARTICULOS = [
	{ porciento_ganancia: 15}
]

G_DIVISA_DEFAULT = [
  { nombre: 'Peso Dominicano',      simbolo: 'RD$', code: 'DOP', is_principal: true,  estado: true, current_tasa: 1,  predeterminado: true, imagenes: [{ file_name: 'peso_dominicano', base_64: G_IMG_PESO }] },
  { nombre: 'Dolar Estadounidense', simbolo: 'US$', code: 'USD', is_principal: false, estado: true, current_tasa: 56, predeterminado: true, imagenes: [{ file_name: 'dolar_estadounidense', base_64: G_IMG_DOLAR }] },
]


G_CONFIG_CUADRES = { target_fondo: 12000, auto_apply_difference: true }

G_HAS_CONTABILIDAD = true
