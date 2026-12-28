# Faltantes al último costo

`permitir_con_ultimo_costo` permanece bloqueado en la API de configuración y no autoriza salidas. El circuito operativo existente cubre únicamente `permitir_costo_provisional_cero`. No se usa `costo_principal` ni se permite un saldo WAC negativo.

Antes de habilitar otro tratamiento, el contador debe aprobar explícitamente:

- Qué entrada histórica verificable determina el último costo, su fecha y moneda funcional; qué hacer si no existe una fuente válida.
- Qué cuenta auxiliar transitoria y qué cuenta histórica de COGS reciben el importe provisional, mediante una plantilla publicada y vigente sin cuentas predeterminadas.
- Cómo reconocer la diferencia entre el provisional y el costo WAC real al regularizar, incluyendo diferencias positivas, negativas y nulas.
- Cómo compensar cantidades e importes en notas previas a la regularización, notas posteriores, anulaciones y reaperturas; cómo tratar los saldos pendientes al cierre.

La implementación debe conservar las fuentes y versiones aprobadas, conciliar el saldo transitorio y COGS con el mayor por documento, y demostrar idempotencia y reversas exactas. No se debe habilitar la opción hasta completar y validar el ciclo integrado en QA aislada.

## Captura de decisiones

`GET /configuracion_inventario_costeo/ultimo_costo` devuelve la última versión publicada (actual), historial descendente, opciones y cuentas auxiliares elegibles. Requiere el permiso de lectura de configuración de inventario. `POST` en la misma ruta requiere permiso de actualización y `politica_ultimo_costo` con expected_version (0 sin versiones), vigente_desde, motivo, fuente, sin_fuente, cuenta_transitoria_id, cuenta_costo_ventas_id, diferencias, reversas y cierre. Cada publicación es inmutable, exige una fecha posterior a la anterior y registra el actor. Las cuentas se verifican al publicar; cualquier motor futuro deberá revalidarlas al operar.

El motor permanece cerrado para producción. La captura no habilita salidas; la opción operativa exige habilitación del motor y una política publicada vigente. No se usa costo principal ni se crea un saldo WAC negativo.

## Ciclo integrado bajo gate

Solo se admite venta normal local a crédito, sin pagos ni conduces. La fuente es la última entrada WAC válida anterior al corte, con apertura aprobada o asiento de compra o ajuste procesado; una recepción sin factura no basta. Sin fuente verificable se bloquea. Las cuentas auxiliares de pasivo transitorio y COGS se validan contra la versión publicada; COGS debe coincidir con la cuenta histórica del artículo.

La salida registra débito COGS y crédito al pasivo por el faltante. La compra registra el costo real mediante el regularizador existente y compensa el provisional debitando el pasivo y acreditando COGS. El efecto neto en COGS es la diferencia entre real y provisional. Las notas del tramo no entregado compensan el provisional; sus anulaciones y las de compras compensan los importes históricos. Cada operación conserva evidencia inmutable de fuente, política, asiento, actor y vínculos. El cierre coteja cantidades e importes y bloquea si quedan faltantes.

El gate de prueba `NOVAC_TEST_ULTIMO_COSTO=1` solo funciona en Rails test y requiere también habilitar el circuito de faltantes en el entorno aislado. No se activa automáticamente al publicar una política.
