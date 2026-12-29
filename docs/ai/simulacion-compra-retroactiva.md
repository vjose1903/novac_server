# Simulación de compra retroactiva

`POST /configuracion_inventario_costeo/simular_compra_retroactiva` requiere permiso `configuracion_inventario_costeo/read_one`. Enviar `simulacion` con `articulo_id`, `fecha_efectiva` ISO, `cantidad_base` y `costo_unitario_funcional`. Los importes se devuelven como cadenas decimales.

La entrada hipotética se ubica al final del día indicado. Se reconstruye el promedio móvil desde una apertura y se cotejan los valores originales y el saldo actual bajo el lock del ledger. Se devuelven los tramos posteriores, su diferencia y una huella de historia. La consulta no registra compras, movimientos ni asientos. Solo admite aperturas, compras y ventas simples; rechaza faltantes y otras cadenas.

El ajuste compensatorio y el reproceso siguen bloqueados. Para contabilizar se necesitan una compra identificada, evidencia de las cuentas y asientos históricos por tramo, tratamiento de diferencias y autorización explícita de fecha y contrapartida en período abierto. La simulación no acredita esas condiciones ni autoriza registrar una compra retroactiva. Producción, devoluciones, regularizaciones y reversas requieren propagación específica.
