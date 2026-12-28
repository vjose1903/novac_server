# Faltantes al último costo: decisiones pendientes

`permitir_con_ultimo_costo` permanece bloqueado en la API de configuración y no autoriza salidas. El circuito operativo existente cubre únicamente `permitir_costo_provisional_cero`. No se usa `costo_principal` ni se permite un saldo WAC negativo.

Antes de habilitar otro tratamiento, el contador debe aprobar explícitamente:

- Qué entrada histórica verificable determina el último costo, su fecha y moneda funcional; qué hacer si no existe una fuente válida.
- Qué cuenta auxiliar transitoria y qué cuenta histórica de COGS reciben el importe provisional, mediante una plantilla publicada y vigente sin cuentas predeterminadas.
- Cómo reconocer la diferencia entre el provisional y el costo WAC real al regularizar, incluyendo diferencias positivas, negativas y nulas.
- Cómo compensar cantidades e importes en notas previas a la regularización, notas posteriores, anulaciones y reaperturas; cómo tratar los saldos pendientes al cierre.

La implementación debe conservar las fuentes y versiones aprobadas, conciliar el saldo transitorio y COGS con el mayor por documento, y demostrar idempotencia y reversas exactas. No se debe habilitar la opción hasta completar y validar el ciclo integrado en QA aislada.

## Captura de decisiones

`GET /configuracion_inventario_costeo/ultimo_costo` devuelve la última versión publicada (actual), historial descendente, opciones y cuentas auxiliares elegibles. Requiere el permiso de lectura de configuración de inventario. `POST` en la misma ruta requiere permiso de actualización y `politica_ultimo_costo` con expected_version (0 sin versiones), vigente_desde, motivo, fuente, sin_fuente, cuenta_transitoria_id, cuenta_costo_ventas_id, diferencias, reversas y cierre. Cada publicación es inmutable, exige una fecha posterior a la anterior y registra el actor. Las cuentas se verifican al publicar; cualquier motor futuro deberá revalidarlas al operar.

La captura no habilita salidas: capacidad_operativa permanece false y la política operativa de inventario negativo sigue bloqueada para último costo. La selección describe el tratamiento propuesto; falta implementar y validar la fuente histórica efectiva, la contabilización provisional y sus diferencias, y las compensaciones y cierres. No sustituye una plantilla publicada ni constituye autorización para usar cuentas en un asiento.
