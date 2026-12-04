class DetalleAsientoContableSerializer < ActiveModel::Serializer

  # El contrato existente expone importes JSON numéricos; convertir aquí mantiene
  # ese formato y deja BigDecimal como representación interna autoritativa.
  def valor_debito
    object.valor_debito&.to_f
  end

  def valor_credito
    object.valor_credito&.to_f
  end

  def cuenta_contable_auxiliar
    fast_serialize_parser(object.cuenta_contable_auxiliar, { id: true, descripcion: true, codigo: true })
  end

  def cuenta_contable_control
    fast_serialize_parser(object.cuenta_contable_control, { id: true, descripcion: true, codigo: true })
  end

  def regla_flujo_efectivo_id
    regla_flujo_efectivo&.id
  end

  def regla_flujo_efectivo
    evento = object.ultimo_evento_clasificacion_manual_efe
    return nil unless evento&.clasificacion_activa?

    regla = evento.regla_flujo_efectivo
    {
      id: regla.id,
      selector_tipo: regla.selector_tipo,
      actividad: regla.actividad,
      rubro: regla.rubro,
      orden: regla.orden,
      configuracion_flujo_efectivo_id: regla.configuracion_flujo_efectivo_id,
      configuracion_version: regla.configuracion_flujo_efectivo.version
    }
  end

  def evidencia_moneda
    evidencia = object.evidencia_moneda_detalle_asiento
    return nil unless evidencia

    {
      divisa_id: evidencia.divisa_id,
      divisa_codigo_snapshot: evidencia.divisa_codigo_snapshot,
      importe_divisa: evidencia.importe_divisa,
      tasa_aplicada: evidencia.tasa_aplicada,
      fecha_tasa: evidencia.fecha_tasa,
      fuente_tasa: evidencia.fuente_tasa,
      es_moneda_funcional_snapshot: evidencia.es_moneda_funcional_snapshot
    }
  end
end

class DetalleAsientoContableSerializer
  extend FastSerializer
  extend ActiveModelSerializerFastAdapter

  def self.default_fields
    [
      :id, :valor_credito, :valor_debito,
      :cuenta_contable_auxiliar, :cuenta_contable_auxiliar_id,
      :cuenta_contable_control, :cuenta_contable_control_id,
      :cuenta_comun, :forma_pago, :rol_contable, :tercero_type, :tercero_id, :origen_type, :origen_id,
      :origen_detalle_type, :origen_detalle_id, :entidad_type, :entidad_id,
      :regla_flujo_efectivo_id, :regla_flujo_efectivo, :evidencia_moneda
    ]
  end
end
