# Faltantes al último costo: decisiones pendientes

`permitir_con_ultimo_costo` permanece bloqueado en la API de configuración y no autoriza salidas. El circuito operativo existente cubre únicamente `permitir_costo_provisional_cero`. No se usa `costo_principal` ni se permite un saldo WAC negativo.

Antes de habilitar otro tratamiento, el contador debe aprobar explícitamente:

- Qué entrada histórica verificable determina el último costo, su fecha y moneda funcional; qué hacer si no existe una fuente válida.
- Qué cuenta auxiliar transitoria y qué cuenta histórica de COGS reciben el importe provisional, mediante una plantilla publicada y vigente sin cuentas predeterminadas.
- Cómo reconocer la diferencia entre el provisional y el costo WAC real al regularizar, incluyendo diferencias positivas, negativas y nulas.
- Cómo compensar cantidades e importes en notas previas a la regularización, notas posteriores, anulaciones y reaperturas; cómo tratar los saldos pendientes al cierre.

La implementación debe conservar las fuentes y versiones aprobadas, conciliar el saldo transitorio y COGS con el mayor por documento, y demostrar idempotencia y reversas exactas. No se debe habilitar la opción hasta completar y validar el ciclo integrado en QA aislada.
