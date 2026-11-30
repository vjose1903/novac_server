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
      :origen_detalle_type, :origen_detalle_id, :entidad_type, :entidad_id
    ]
  end
end
