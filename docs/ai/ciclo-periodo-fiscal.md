# Ciclo fiscal

El ciclo actual representa ejercicios de enero a diciembre. La creación y el rollover comparten el lock de transición fiscal. No admiten rangos superpuestos ni ejercicios parciales. Preparar el siguiente ejercicio crea un borrador con meses pendientes; repetir la solicitud devuelve ese borrador. Abrir enero requiere que no exista otro ejercicio abierto.

Los meses se cierran en orden. Solo puede reabrirse el último mes cerrado cuando no hay otro abierto. La secuencia admite meses cerrados, un mes abierto opcional y meses pendientes. Una secuencia heredada inválida bloquea nuevas transiciones. Cada cambio conserva actor, fecha, motivo y estados anterior y nuevo.

El cierre anual exige los doce meses cerrados y aplica la configuración y las cuentas históricas capturadas por el cierre. La reversa en el período original o el ajuste en el siguiente período abierto dependen de la política capturada. Los asientos compensatorios conservan el vínculo a cada línea original; el ejercicio histórico permanece cerrado cuando se usa el período siguiente.

Los estados se calculan con asientos activos y validados, fechas de corte y clasificaciones financieras vigentes. El cierre y su reversa no duplican el resultado del ejercicio. Una reinterpretación histórica explícita de clasificación puede cambiar la presentación de un informe consultado de nuevo; la clasificación anterior y el actor quedan auditados. Preparar un período no genera tasas de cambio ni determina tipos históricos.
