# Pruebas del backend

## Principios

- Los tests de cobros, anulaciones, secuencias y reportes usan **transacciones reales** (`use_transactional_tests = false`) porque
  prueban bloqueos y concurrencia. Crean sus propios datos sinteticos (`test/support/cobros_helper.rb`) y los limpian en `teardown`.
- No hay fixtures globales: `test/test_helper.rb` ya no carga `fixtures :all` (ver "Linea base").
- Firebase nunca se llama: la configuracion de mora se simula con `configurar_mora(...)` (proveedor inyectable de `MoraConfiguracion`) y
  `FIREBASE_EMPRESA_ID` se fija en el test.
- Ejecutar **en serie** y contra una base de datos exclusiva de pruebas, nunca la de desarrollo ni la de produccion.

## Como correr

Base de pruebas aislada (PostgreSQL) y variables de entorno propias; ejemplo con valores genericos:

```sh
RAILS_ENV=test DATABASE_URL=postgresql://<usuario>:<clave>@<host>:5432/<base_de_pruebas> bundle exec rails db:schema:load
RAILS_ENV=test DATABASE_URL=... bundle exec rails test                      # todo el suite
RAILS_ENV=test DATABASE_URL=... bundle exec rails test test/services        # servicios (cobros, anulaciones, secuencias, mora)
RAILS_ENV=test DATABASE_URL=... bundle exec rails test test/integration     # flujo financiero E2E por HTTP
```

El esquema de prueba se carga con `db:schema:load` (los tests no usan la base de desarrollo).

## Archivos principales

| Archivo | Cubre |
| --- | --- |
| `test/services/mora_calculator_test.rb` | calculo de mora (BigDecimal) y vectores comunes con el FE |
| `test/services/cobro_validacion_test.rb`, `mora_configuracion_test.rb` | validacion autoritativa del cobro y configuracion de mora |
| `test/services/secuencias_indice_unico_test.rb` | indice unico de `secuencia_facturas(tipo_factura_id)`: la BD rechaza repetidos (tipos 15/16/17), migracion up/down con duplicados sinteticos (aborta sin tocar datos) y sin ellos (aplica) |
| `test/services/convenciones_monetarias_test.rb` | caracterizacion de las convenciones monetarias vigentes (ver `docs/convenciones-monetarias.md`) |
| `test/services/balance_cliente_recibo_test.rb` | `balance_cliente` del recibo calculado por el servidor (capital, mora, varias facturas, valores manipulados, obsoleto, concurrencia, rollback) |
| `test/services/cobros_recibo_test.rb`, `anulacion_recibo_test.rb`, `anulacion_notas_test.rb` | cobro, anulacion (incluye concurrencia cobro/anulacion) y notas posteriores |
| `test/services/secuencias_test.rb` | `SecuenciaFactura.por_tipo` (menor id), `find_secuencias` de factura y nota (nula = 0) |
| `test/services/reporte_cxc_mora_test.rb`, `test/controllers/reportes_cxc_mora_controller_test.rb` | reporte CxC con mora |
| `test/integration/filtros_recibos_seguridad_test.rb`, `seguridad_cobro_test.rb` | filtros sin inyeccion SQL, campos definidos por el servidor, totales de reportes de recibos exactos y numericos (ver `docs/seguridad-cobros.md`) |
| `test/services/precision_monetaria_test.rb` | notas, balance de cliente y montos en BigDecimal (caracterizacion + decimales exactos) |
| `test/integration/cobros_mora_e2e_test.rb` | flujo completo por HTTP: cobro automatico, solo mora, capital, mora personalizada, anulacion con nota de credito posterior y reporte CxC (caso 191.03 / 49,541.03) |

El E2E no usa `POST /notas` porque ese endpoint depende de DGII/e-CF; la nota de credito se aplica con
`CabeceraFactura.agregar_nota_a_cabecera_factura`, la misma mecanica del flujo de notas.

## Linea base del suite completo

`rails test`: 400 runs, 196 errores, 0 fallos (con los tests de integracion incluidos). Los 196 errores son **todos** de los tests
de controlador generados por scaffold (39 clases `*ControllerTest`, p. ej. `ClientesControllerTest`, `RecibosIngresosControllerTest`):
llaman a accesores de fixtures (`clientes(:one)`) y, aun con fixtures, reciben 401/404 porque no se autentican. Nunca pasaron
con la autenticacion por token actual y se consideran **obsoletos**; no se borraron ni se debilitaron.

La causa de los 203 errores iniciales era `fixtures :all`: `telefonos.yml`, `entidades.yml`, `historico_produccions.yml` y
`tipo_recibos.yml` apuntan a tablas que ya no existen en `db/schema.rb`, y otros .yml (p. ej. `articulos.yml`: `costo`, `precio`,
`secuencia`) a columnas inexistentes. Cargar solo los fixtures validos dejaba filas en la base que contaminaban los tests con
transacciones reales (violaciones de FK), por eso no se cargan fixtures globales.

## Que no se prueba aqui

- DGII/e-CF reales y `POST /notas` completo.
- Firebase real (solo el proveedor simulado).
- Generacion de Excel/PDF: la hace el frontend (ver `docs/testing.md` del frontend).
