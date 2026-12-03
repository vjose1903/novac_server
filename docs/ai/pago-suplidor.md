# Base contable para pagos a suplidores

## Cuenta histórica de CxP en compras a crédito

Las plantillas `factura_compra` (crédito en moneda funcional) y `factura_compra_credito_extranjera` (crédito con conversión histórica) deben conservar exactamente una línea de obligación con estos atributos:

- ámbito `documento`;
- lado `credito` e importe `total`;
- selector `entidad_configurada`, entidad `suplidor`, clave `pagar`;
- no omitir la línea ni seleccionar una cuenta fija.

El backend deriva el rol semántico `cuenta_por_pagar` desde esa configuración y la línea del asiento conserva suplidor, origen, cuenta auxiliar/control y si la cuenta es común. La cuenta resuelta debe ser una auxiliar real de crédito del grupo 2 con cuenta control activa. `factura_compra_contado_efectivo` no reconoce CxP y no requiere esta línea.

No se modifica una plantilla publicada. Para una empresa con versiones antiguas sin esta línea, se debe publicar una versión nueva antes de contabilizar compras a crédito; una compra no se debe contabilizar con una cuenta de suplidor no clasificable como CxP histórica.

## Límites de este contrato

Esta base no habilita todavía `PagoFactura`, cheques emitidos, pagos parciales contables, liquidaciones bancarias ni reversas. Tampoco crea un asiento nuevo o cambia el comportamiento de empresas sin contabilidad. El siguiente slice debe resolver la única línea histórica `cuenta_por_pagar` de cada factura origen, validar aplicación/saldo bajo locks y postear un único débito CxP por pago. La liquidación de un cheque puede mover únicamente la cuenta de fondos pendiente a banco; nunca debe volver a afectar CxP. Las divisas y tasas del pago no están cubiertas aquí.
