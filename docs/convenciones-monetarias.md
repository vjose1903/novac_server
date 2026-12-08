# Convenciones monetarias vigentes (consolidacion, no rediseno)

Este documento describe EXACTAMENTE como se redondea hoy cada importe. No define cual convencion es la correcta ni propone unificarlas:
la decision de negocio vigente es **no unificar** (truncado en el balance del cliente, half-up en factura/mora/importes), mantener la
tolerancia de RD$1 y no ajustar centavos. Las pruebas de caracterizacion fijan estos comportamientos; cambiar uno debe hacer fallar un test.

Pruebas: BE `test/services/convenciones_monetarias_test.rb` (+ `mora_calculator_test.rb`, `precision_monetaria_test.rb`,
`anulacion_recibo_test.rb`); FE `src/app/admin/recibos/recibo-ingresos/utils/convenciones-monetarias.spec.ts` (+ `mora-calculo.spec.ts`,
vectores comunes `mora-vectores.json`, `recibos-reportes-reales.spec.ts`, `cxc-mora-reportes-reales.spec.ts`). Valores de referencia:
0.001, 0.005, 0.009, 0.010, 0.495, 0.995, 1.005, 10.125, 100.999 y, para la tolerancia, 0.00, 0.01, 0.50, 0.99, 1.00, 1.01.

## Donde y como se aplica

| Dato | Donde | Regla | Clasificacion |
| --- | --- | --- | --- |
| Balance del cliente (`clientes.balance`, `recibos_ingresos.balance_cliente`) | `Cliente.nuevo_balance_cliente` (BigDecimal) | **truncate(2)** (0.005 -> 0.00; 0.995 -> 0.99; 10.125 -> 10.12) | Convencion existente |
| Balance de la factura por cobro | `CabeceraFactura.payFactura` | `(balance - deposito).round(2)` (half-up por defecto de BigDecimal) y regla de tolerancia (ver abajo). **Introducido en las etapas 1-3** (aritmetica decimal exacta); en la base `a008f729` guardaba el resultado sin redondeo (ruido Float). Se confirma/preserva el criterio de 2 decimales. Balance legado de mas de 2 decimales: 499.995 - 0 pasa de 499.995 a 500.0 | Convencion vigente desde etapas 1-3 (no existia tal cual en la base) |
| Balance de la factura por notas credito/debito | `CabeceraFactura.aplicar_monto_a_balance` | **half-up** a 2 decimales (0.005 -> 0.01; 1.005 -> 1.01). **Introducido en las etapas 1-3**; la base operaba con Float sin redondeo/ruido binario o con `truncate(2)` sobre Float. Con importes de 2 decimales coincide salvo ruido binario; con mas de 2 decimales cambia (nota 0.005 -> 0.01) | Convencion vigente desde etapas 1-3 |
| Validacion del deposito (`CabeceraFactura.calculateNextBalanceFactura`) | llamada por `DetalleRecibo` | base: `truncate(2)` sobre Float; HEAD: BigDecimal, `monto_decimal` (half-up a 2) y **rechaza** deposito > balance con mensaje controlado | Convencion vigente desde etapas 1-3 |
| Importes del cobro (`deposito`, `mora`) | `DetalleRecibo.monto_decimal`; `CobroValidator` | half-up a 2; el validador **rechaza** (`cobro_invalido`) importes y balances esperados con mas de 2 decimales, no los redondea ni trunca | Convencion existente |
| Mora | `MoraCalculator` (BigDecimal, division a 30 digitos) | half-up a 2 decimales solo al final; FE `mora-calculo.ts` (Big) igual, mismos vectores | Convencion existente (paridad FE/BE) |
| Totales del recibo (`bruto`, `mora`, `total`) | `CobroValidator` (BigDecimal) / FE `sumarCobro` (Big) | suma exacta de importes de 2 decimales; `total = bruto + mora` | Convencion existente |
| Anulacion | `RecibosIngreso.revertirReciboDetalle` | `(balance + capital + residuo_perdonado).round(2)` half-up; al cliente solo se le devuelve el capital (con el truncado del cliente) | Convencion existente |
| Reportes de recibos y CxC | `Reportes::Recibos`, `reporte_cxc` | BigDecimal exacto, half-up a 2 solo al final; el JSON sigue enviando numeros | Convencion existente |
| Formato visual FE | `fun.roundNumberToDecimal` -> `redondearNum`: `Math.round((n + EPSILON) * 100) / 100` y `toFixed(2)` | half-up; coincide con el half-up del BE en los 9 valores de referencia. `Number.toFixed` nativo daria 0.49/0.99/1.00 para 0.495/0.995/1.005 | Representacion visual / precision binaria |
| Conversion FE <-> BE | FE `Big`; envia `mora_aplicable` y `balance_esperado` como texto de 2 decimales y `deposito`/`mora` como numero; BE los lee con `BigDecimal(valor.to_s)`; columnas `float` (JSON numerico) | sin deriva binaria dentro de la logica (Big/BigDecimal); el `float` de la columna solo se usa para almacenar/serializar valores de 2 decimales | Precision binaria (controlada) |

## Divergencia entre convenciones (clasificada, no corregida)

Truncado (cliente) y half-up (factura) **coinciden** cuando todo tiene como maximo 2 decimales. Difieren solo con mas de 2 decimales
(en los valores de referencia: 0.005, 0.009, 0.495, 0.995, 1.005, 10.125, 100.999). Como el cobro rechaza importes con mas de 2
decimales, solo puede aparecer en balances antiguos almacenados con mas decimales o en notas con montos de mas de 2 decimales. Es una
**convencion existente** (decision de negocio pendiente de unificar, fuera de alcance); no se detecto ningun caso que use otra
convencion por error.

## Diferencias frente a la base por correccion de ruido binario

Documentadas para trazabilidad; son consecuencia de sustituir Float por aritmetica decimal exacta (etapas 1-3), no una nueva regla:

- `clientes.balance` perdia 1 centavo en ~12.5% de las operaciones sinteticas con Float (ej. 0.22 - 0.05 daba 0.16; el exacto es 0.17).
- En 73 de 602,836 combinaciones de borde sinteticas, la base perdonaba restos que eran exactamente 1.00; HEAD los conserva
  (coherente con la regla `< 1`).
- Por lo anterior los numeros historicos de la base no son reproducibles bit a bit con el codigo actual.
- **No hay migracion ni reajuste de historicos**: la decision es que solo cambia el comportamiento futuro.

## Tolerancia de RD$1

- BE: tras un cobro, si el balance resultante de la factura es `< 1` (0.00 a 0.99) queda en 0 y la factura se marca pagada
  (`payFactura`); `1.00` y `1.01` se conservan. El residuo se perdona **solo en la factura**: el balance del cliente descuenta solo el
  capital realmente aplicado. Al anular, `residuo_perdonado` devuelve capital + residuo y la factura vuelve exactamente al balance previo.
- FE: `calcularRestante` (estimado visual del pendiente del cliente) trata un resto `<= 1` como 0, es decir 1.00 se muestra como 0.00
  mientras el BE conserva 1.00 en la factura. Es una **tolerancia aceptada** y solo visual (el FE ya no envia `balance_cliente`). No se
  cambio ni se unifico.

## Pruebas existentes de reportes (no se repiten con los 9 valores)

Los reportes CxC y de recibos ya tienen pruebas propias: `test/services/reporte_cxc_mora_test.rb` (paridad por factura con
`MoraCalculator`, totales como suma de filas), `test/services/precision_monetaria_test.rb` (totales de recibos con BigDecimal),
`test/integration/filtros_recibos_seguridad_test.rb` (totales de reportes) y los specs FE de PDF/Excel. No se duplican con los 9 valores
de referencia porque el reporte CxC usa `MoraCalculator` (cubierto con esos valores aqui) y solo suma sus resultados de 2 decimales.

Pruebas con balances legados de mas de 2 decimales (`convenciones_monetarias_test.rb`): `payFactura` (499.995 -> 500.0, 500.005 - 0.01
-> 500.0) y anulacion (899.995 + 100 -> 1000.0, no 999.99) fijan `round(2)` half-up; cambiar a `truncate` falla ambos.

## Que cubre y que no la verificacion de Excel/PDF

Los specs de reportes reales (`recibos-reportes-reales.spec.ts`, `cxc-mora-reportes-reales.spec.ts`) generan PDF (pdfmake, texto del
layout) y Excel (exceljs) con totales decimales y comprueban los valores entregados; no se ejecuta la impresion ni Electron.
