# Faltantes al cierre

`Inventario::ControlCierreFaltantes#verificar!` calcula las posiciones no entregadas a la fecha de corte usando el faltante original, las regularizaciones verificadas y las notas de crédito del tramo pendiente. Una anulación posterior no cambia el saldo de un corte anterior. Las notas de tramos ya cubiertos o regularizados no vuelven a reducir el faltante pendiente.

La política capturada en cada faltante determina si el saldo bloquea el cierre o se arrastra. El verificador no modifica saldos ni activa las operaciones de costo provisional. Una reversa física de faltante carece hoy de verificador de evidencia física, WAC y contable: su presencia al corte bloquea la revisión hasta completar ese contrato.

El llamador debe abrir una transacción y adquirir el lock del ledger antes de los locks fiscales. `verificar!` toma el lock del ledger y exige una transacción. El cierre debe conservar ambos locks hasta finalizar la transición.
