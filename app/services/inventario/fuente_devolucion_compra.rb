module Inventario
  # Verifica la entrada valorizada original, ya sea de la factura o de su recepción.
  class FuenteDevolucionCompra
    def self.valida?(detalle_factura, movimiento)
      return false unless detalle_factura && movimiento&.persisted? && movimiento.direccion == 'entrada' &&
        movimiento.articulo_id == detalle_factura.articulo_id && movimiento.reverso.blank? &&
        movimiento.cantidad_base.to_d == detalle_factura.cantidad_en_unidades.to_d

      asignacion = detalle_factura.asignacion_recepcion_compra
      if asignacion
        detalle = asignacion.recepcion_compra_detalle
        recepcion = detalle.recepcion_compra
        movimiento.tipo == 'recepcion_compra' && movimiento.origen_type == 'RecepcionCompra' &&
          movimiento.origen_id == recepcion.id && movimiento.origen_detalle_type == 'RecepcionCompraDetalle' &&
          movimiento.origen_detalle_id == detalle.id && detalle.articulo_id == detalle_factura.articulo_id &&
          asignacion.valor_funcional.to_d == movimiento.valor_funcional.to_d && recepcion.reversion.blank? &&
          !ReversionFacturaRecepcionCompra.exists?(cabecera_factura_id: detalle_factura.cabecera_factura_id) &&
          asignacion.linea_inventario_historica.present?
      else
        movimiento.tipo == 'compra' && movimiento.origen_type == 'CabeceraFactura' &&
          movimiento.origen_id == detalle_factura.cabecera_factura_id && movimiento.origen_detalle_type == 'DetalleFactura' &&
          movimiento.origen_detalle_id == detalle_factura.id
      end
    end
  end
end
