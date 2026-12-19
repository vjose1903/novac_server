import Big from 'big.js';
import { indicadorFacturacionE } from '@core/constants/factura.const';
import { EcfXmlJson } from '@core/types/xml/xml_json';

export interface NotaVentaFxFiscal {
  version: number;
  codigo: string;
  tasa: string;
  fecha_tasa: string;
  cantidad: string;
  gravado: boolean;
  precio_divisa: string;
  descuento_divisa: string;
  base_divisa: string;
  itbis_divisa: string;
  total_divisa: string;
  precio_dop: string;
  descuento_dop: string;
  base_dop: string;
  itbis_dop: string;
  total_dop: string;
}

// E34: the fiscal totals and items are DOP; the other currency is informational.
export function aplicarNotaVentaFx(ecf: EcfXmlJson, fx: NotaVentaFxFiscal): void {
  const num = (value: string): Big => {
    if (typeof value !== 'string' || !/^\d+(\.\d+)?$/.test(value)) throw new Error('Importe fiscal FX inválido.');
    return Big(value);
  };
  const money = (value: Big) => value.round(2, Big.roundHalfUp);
  const rate = num(fx.tasa), cantidad = num(fx.cantidad);
  const precioFx = num(fx.precio_divisa), descuentoFx = num(fx.descuento_divisa);
  const baseFx = num(fx.base_divisa), itbisFx = num(fx.itbis_divisa), totalFx = num(fx.total_divisa);
  const precio = num(fx.precio_dop), descuento = num(fx.descuento_dop);
  const base = num(fx.base_dop), itbis = num(fx.itbis_dop), total = num(fx.total_dop);
  const items = ecf.ECF.DetallesItems.Item;
  if (fx.version !== 1 || !/^[A-Z]{3}$/.test(fx.codigo) || fx.codigo === 'DOP' || typeof fx.gravado !== 'boolean' ||
      !rate.gt(0) || rate.gt('999.9999') || !rate.eq(rate.round(4)) || !cantidad.gt(0) || !cantidad.eq(cantidad.round(2)) ||
      items.length !== 1 || !money(precioFx.times(cantidad).minus(descuentoFx)).eq(baseFx) ||
      !baseFx.plus(itbisFx).eq(totalFx) || !precio.eq(precioFx.times(rate).round(4, Big.roundHalfUp)) ||
      !itbisFx.eq(fx.gravado ? money(baseFx.times('0.18')) : 0) ||
      !descuento.eq(money(descuentoFx.times(rate))) || !base.eq(money(precio.times(cantidad).minus(descuento))) ||
      !itbis.eq(money(itbisFx.times(rate))) || !total.eq(base.plus(itbis)) || !total.eq(money(totalFx.times(rate))) ||
      !itbis.eq(fx.gravado ? money(base.times('0.18')) : 0)) {
    throw new Error('El comprobante fiscal FX no concilia con su snapshot.');
  }
  const item = items[0];
  item.CantidadItem = cantidad.toFixed(2);
  item.IndicadorFacturacion = fx.gravado ? indicadorFacturacionE.itbis_18 : indicadorFacturacionE.excento;
  item.PrecioUnitarioItem = precio.toFixed(4);
  // El esquema XML exige OtraMonedaDetalle antes de MontoItem.
  delete (item as Partial<typeof item>).MontoItem;
  if (descuento.gt(0)) {
    item.DescuentoMonto = descuento.toFixed(2);
    item.TablaSubDescuento = { SubDescuento: [{ TipoSubDescuento: '$', MontoSubDescuento: descuento.toFixed(2) }] };
  } else {
    delete item.DescuentoMonto;
    delete item.TablaSubDescuento;
  }
  item.OtraMonedaDetalle = { PrecioOtraMoneda: precioFx.toFixed(4),
    ...(descuentoFx.gt(0) ? { DescuentoOtraMoneda: descuentoFx.toFixed(2) } : {}), MontoItemOtraMoneda: baseFx.toFixed(2) };
  item.MontoItem = base.toFixed(2);
  ecf.ECF.Encabezado.Totales = fx.gravado ? {
    MontoGravadoTotal: Number(base), MontoGravadoI1: Number(base), ITBIS1: 18,
    TotalITBIS: Number(itbis), TotalITBIS1: Number(itbis), MontoTotal: Number(total),
  } : { MontoExento: Number(base), MontoTotal: Number(total) };
  ecf.ECF.Encabezado.OtraMoneda = {
    TipoMoneda: fx.codigo, TipoCambio: Number(rate), MontoTotalOtraMoneda: Number(totalFx),
    ...(fx.gravado ? { MontoGravadoTotalOtraMoneda: Number(baseFx), MontoGravado1OtraMoneda: Number(baseFx),
      TotalITBISOtraMoneda: Number(itbisFx), TotalITBIS1OtraMoneda: Number(itbisFx) } : { MontoExentoOtraMoneda: Number(baseFx) }),
  };
}
