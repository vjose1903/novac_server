# Clasificacion de los 196 errores de scaffold (Fase 19B)

## Hechos medidos

- `rails test` en HEAD antes de esta fase: 479 runs, 1723 assertions, 0 fallos, **196 errores**. Todos son
  `NoMethodError: undefined method '<accesor de fixture>'` en 39 clases `*ControllerTest` generadas por scaffold
  (38 x 5 tests + `CuadreCajasControllerTest` x 6).
- Base `a008f729` (worktree temporal aislado, ya eliminado): 206 runs, 203 errores, todos `PG::UndefinedTable: relation "telefonos"
  does not exist` (por `fixtures :all`). Los scaffolds tampoco corrian en la base.
- Los archivos `.yml` de `test/fixtures` existen, pero no se cargan desde que se quito `fixtures :all` de `test/test_helper.rb`
  (apuntaban a tablas inexistentes, como `telefonos`, `entidades`, `tipo_recibos`, o a columnas inexistentes). Por eso los accesores
  `vehiculos(:one)` etc. no estan definidos. Ademas los scaffolds llaman sin sesion (la API responde 401) y esperan 201/204
  (la API real devuelve p. ej. 200 en `destroy`).

## Archivos de `test/controllers` (45)

- **Se eliminan 38** (190 tests): G1 (11) + G2 (1) + G3 (26), listados abajo.
- **Se conserva y se reescribe 1**: `cuadre_cajas_controller_test.rb` (unico scaffold personalizado, 3 commits humanos).
- **Se conservan 6 que no son scaffold**: solo `recibos_ingresos_cobro_controller_test.rb` (17 tests) y
  `reportes_cxc_mora_controller_test.rb` (2 tests) tienen pruebas; `acciones`, `facturacion_electronica`, `municipio` y `permiso` son
  stubs vacios sin tests (no se tocan ni se borran).

Resultado esperado tras el borrado: 45 - 38 = 7 archivos en `test/controllers`.

## Grupos

### G1 - la ruta existe pero el controlador no (11 archivos, 55 tests): eliminables
`contenido_articulos`, `costos_fletes_historiales`, `detalle_conduces`, `detalle_recibos`, `detalles_produccion`, `documentos_de_identidad`,
`formulas_productos_terminados`, `incidencias`, `mantenimiento_formulas`, `secuencia_facturas`, `miraklks`.
Evidencia: `config/routes.rb` declara `resources` para los 10 primeros pero la clase del controlador no existe (`NameError:
uninitialized constant ...Controller`; `Object.const_defined?` falso; GET -> 404). `miraklks` no tiene ni ruta, ni modelo, ni controlador, ni fixture.
Cobertura equivalente: no hay funcionalidad que cubrir. Unica ruta viva, `GET /documentos_de_identidad/persona`
(-> `application#getPersonasOfDocumento`), cubierta en `endpoints_acceso_test.rb` (401 sin sesion, 200 vacio sin coincidencia y 200 con la
persona real de un documento sintetico). Secuencias: `test/services/secuencias_indice_unico_test.rb`.

### G2 - tipo_recibos (1 archivo, 5 tests): eliminable
Controlador, modelo y ruta existen, pero la tabla `tipo_recibos` no esta en `db/schema.rb`: todo endpoint responde 500. Codigo muerto, sin
cobertura posible.

### G3 - recurso vigente, scaffold nunca valido (26 archivos, 130 tests): eliminables, reemplazados
`articulos`, `cabecera_conduces`, `cabecera_facturas`, `clientes`, `commertial_approval_receptions`, `config_articulos`, `costo_fletes`,
`detalle_facturas`, `detalles_facturas_notas`, `ecf_receptions`, `facturas_aplicadas`, `historico_produccions`, `imagenes`,
`mantenimiento_articulos`, `marcas`, `modelos`, `movimientos_inventarios`, `notas`, `producciones`, `provincias`, `recibos_ingresos`,
`secuencia_comprobantes`, `suplidores`, `tipo_articulos`, `tipo_facturas`, `vehiculos`.
Cobertura equivalente, `test/integration/endpoints_acceso_test.rb` (8 tests, 202 assertions, token real, sin fixtures):
- sin sesion: GET index de 26 recursos -> 401; show/POST/DELETE de los recursos con escritura -> 401 sin crear ni borrar nada
  (en `notas` y `cabecera_facturas` el DELETE sin sesion da 404 porque la ruta no existe);
- con sesion: index de 26 recursos -> 200 (25 listados + `cabecera_facturas`, que exige `tipo_factura.descripcion` poblada); id
  inexistente -> 404 en show y DELETE (`recibos_ingresos` -> 403 por permiso de borrado; `vehiculos` y `tipo_articulos` se excluyen del
  show/404 por las razones de abajo);
- `cabecera_facturas`: 401 sin sesion; index y show 200 con el tipo de factura serializado;
- `config_articulos` (SI tiene show y update): show 200, PATCH real (`porciento_ganancia` 10 -> 25) 200 y persistido, 401 sin sesion sin
  modificar, id inexistente 404 en show y PATCH sin crear filas;
- CRUD completo de `marcas`.
`recibos_ingresos` ademas esta cubierto por `permisos_recibos`, `seguridad_cobro` y `cobros_mora_e2e`.

### Conservado y reescrito - `cuadre_cajas_controller_test.rb` (rechazado para eliminar)
Reescrito en sitio como prueba de integracion (9 tests, 42 assertions): sesion por token, datos propios sin fixtures. Cubre 401 sin sesion,
index, create (200, +1 fila, estado `submitted`, 1 denominacion y 1 movimiento), prepare (200, sin crear fila), `system_income_preview`
(200 sin fila; 409 sin fecha), show (200 / 404), update de un cuadre `submitted` con datos del cierre -> 409 sin modificarlo, update
permitido (solo observaciones en `submitted`; datos completos tras `reopen`) y destroy (200, no 204; despues 404).
Control negativo: con `raise` en `CuadreCajasController#create` y `#systemIncomePreview` fallan 7 de los 9 tests; restaurado, pasan.
Control negativo del resto: `raise` en `ConfigArticulosController#show` y `CabeceraFacturasController#index` hace fallar 3 tests de
`endpoints_acceso_test.rb`; restaurados, pasan. Antes, anular `validateUserIsLogging!` hacia fallar 3 tests.

## Defectos reales confirmados (recomendaciones independientes, fuera de alcance; produccion NO modificada)

1. `GET /cabecera_facturas` (y show) responde 500 si `tipo_factura.descripcion` es NULL: `cabecera_factura_serializer.rb:59`
   llama `record.tipo_factura.descripcion.titleize`.
2. `POST /articulos` autenticado con cuerpo vacio -> 500.
3. `POST` autenticado con cuerpo vacio en `detalle_facturas` y `mantenimiento_articulos` -> `ForbiddenAttributesError`.
4. `vehiculos`: `GET /:id` inexistente -> 200 con `{"data":null}`; `POST` vacio -> 200 y crea una fila.
5. `marcas`: `POST` vacio -> 201 (crea una marca sin descripcion).
6. `PATCH` de un id inexistente -> 409 en `clientes` y `suplidores` (el resto responde 404).
7. Informativo: la ruta `resources` sin controlador de G1 y el controlador/modelo `tipo_recibos` sin tabla son codigo muerto.

Residuos de `tipo_recibos` (informativos): permiso `TipoRecibos` en `config/initializers/global/seedConstantes.rb:146`, `permisos.ts`
del frontend y `test/models/tipo_recibo_test.rb` (vacio).

## Resultados reales

- Repositorio hoy (scaffolds aun presentes): `rails test` = 490 runs, 1967 assertions, 0 failures, 190 errors (todos los de los 38 archivos).
- Simulacion del borrado en una copia fuera del repo (los 38 archivos quitados), 3 corridas seriales con BD aislada:
  `rails test` completo = **300 runs, 1967 assertions, 0 failures, 0 errors, 0 skips** las 3 veces (incluye el caso 191.03).

## Lista exacta a eliminar (38 archivos, `test/controllers/`)

G1: `contenido_articulos`, `costos_fletes_historiales`, `detalle_conduces`, `detalle_recibos`, `detalles_produccion`,
`documentos_de_identidad`, `formulas_productos_terminados`, `incidencias`, `mantenimiento_formulas`, `secuencia_facturas`,
`miraklks`; G2: `tipo_recibos`; G3: los 26 de arriba; todos con el sufijo `_controller_test.rb`.
