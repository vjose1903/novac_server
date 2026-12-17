class PagoFacturaSerializer < ActiveModel::Serializer



  def suplidor
    fast_serialize_parser(object.suplidor, {documentos_de_identidad: true, nombre: true, apellido: true, direccion: true, balance: true, telefono: true, nombre_completo: true})
  end

  def user
    fast_serialize_parser(object.user, {nombre: true, apellido: true})
  end

  def pago_factura_detalles
    fast_serialize_parser(object.pago_factura_detalles, {all: true})
  end

  def cheque
    cheque = object.cheque
    return nil unless cheque

    {
      id: cheque.id,
      secuencia: cheque.secuencia,
      cuenta_bancaria_id: cheque.cuenta_bancaria_id,
      fecha_equivalente: cheque.fecha_equivalente,
      monto: cheque.monto,
      estado_liquidacion: cheque.estado_liquidacion
    }
  end

  def aplicaciones_pago_factura_divisas
    object.aplicaciones_pago_factura_divisas.map do |aplicacion|
      {
        id: aplicacion.id,
        cabecera_factura_id: aplicacion.cabecera_factura_id,
        pago_factura_detalle_id: aplicacion.pago_factura_detalle_id,
        divisa_id: aplicacion.divisa_id,
        divisa_codigo_snapshot: aplicacion.divisa_codigo_snapshot,
        fecha_operacion: aplicacion.fecha_operacion,
        importe_aplicado_divisa: aplicacion.importe_aplicado_divisa,
        tasa_carrying_aplicada: aplicacion.tasa_carrying_aplicada,
        importe_funcional_liberado: aplicacion.importe_funcional_liberado,
        liquida_saldo_restante: aplicacion.liquida_saldo_restante
      }
    end
  end

  def tenders_pago_factura_divisas
    object.tenders_pago_factura_divisas.map do |tender|
      {
        id: tender.id,
        pago_factura_id: tender.pago_factura_id,
        metodo_de_pago_id: tender.metodo_de_pago_id,
        divisa_id: tender.divisa_id,
        divisa_codigo_snapshot: tender.divisa_codigo_snapshot,
        divisa_funcional_id: tender.divisa_funcional_id,
        divisa_funcional_codigo_snapshot: tender.divisa_funcional_codigo_snapshot,
        cuenta_bancaria_id: tender.cuenta_bancaria_id,
        cuenta_bancaria_numero_snapshot: tender.cuenta_bancaria_numero_snapshot,
        cuenta_bancaria_descripcion_snapshot: tender.cuenta_bancaria_descripcion_snapshot,
        banco_nombre_snapshot: tender.banco_nombre_snapshot,
        cuenta_contable_id: tender.cuenta_contable_id,
        cuenta_contable_codigo_snapshot: tender.cuenta_contable_codigo_snapshot,
        cuenta_contable_control_id_snapshot: tender.cuenta_contable_control_id_snapshot,
        cuenta_contable_control_codigo_snapshot: tender.cuenta_contable_control_codigo_snapshot,
        detalle_asiento_contable_id: tender.detalle_asiento_contable_id,
        configuracion_moneda_extranjera_id: tender.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: tender.configuracion_moneda_extranjera_version,
        fuente_tasa: tender.fuente_tasa,
        fecha_operacion: tender.fecha_operacion,
        fecha_tasa: tender.fecha_tasa,
        importe_divisa: tender.importe_divisa,
        tasa_aplicada: tender.tasa_aplicada,
        importe_funcional: tender.importe_funcional
      }
    end
  end

  def reversion_pago_factura_divisa
    reversion = object.reversion_pago_factura_divisa
    return nil unless reversion

    {
      id: reversion.id,
      fecha_efectiva: reversion.fecha_efectiva,
      motivo: reversion.motivo,
      cabeza_asiento_original_id: reversion.cabeza_asiento_original_id,
      cabeza_asiento_reverso_id: reversion.cabeza_asiento_reverso_id
    }
  end

  def reversion_pago_apertura
    reversion = object.reversion_pago_apertura
    reversion && { id: reversion.id, fecha_efectiva: reversion.fecha_efectiva, motivo: reversion.motivo }
  end
end

class PagoFacturaSerializer
  extend FastSerializer
  extend ActiveModelSerializerFastAdapter

  def self.default_fields
    [:id, :user_id, :suplidor_id, :total, :forma_pago, :tipo_factura_id, :fecha_equivalente, :estado, :numero, :suplidor, :user, :pago_factura_detalles, :cheque, :aplicaciones_pago_factura_divisas, :tenders_pago_factura_divisas, :reversion_pago_factura_divisa, :reversion_pago_apertura]
  end
end
