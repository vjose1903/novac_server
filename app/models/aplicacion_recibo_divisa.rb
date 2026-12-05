class AplicacionReciboDivisa < ApplicationRecord
  self.table_name = 'aplicaciones_recibo_divisas'

  belongs_to :detalle_recibo
  belongs_to :recibos_ingreso
  belongs_to :cabecera_factura
  belongs_to :cliente
  belongs_to :divisa
  belongs_to :partida_cuenta_cobrar_divisa
  has_many :distribuciones_tenders_aplicaciones_divisas,
    class_name: 'DistribucionTenderAplicacionDivisa', dependent: :restrict_with_error

  validates :divisa_codigo_snapshot, :fecha_operacion, :idempotency_key, presence: true
  validates :idempotency_key, uniqueness: true
  validates :detalle_recibo_id, uniqueness: true
  validates :partida_cuenta_cobrar_divisa_id, uniqueness: true
  validates :importe_aplicado_divisa, :tasa_carrying_aplicada, :importe_funcional_liberado,
    numericality: { greater_than: 0 }

  validate :origen_recibo_factura_cliente_y_moneda_coinciden
  validate :fecha_operacion_coincide_con_recibo_y_partida
  validate :importe_aplicado_coincide_con_detalle
  validate :partida_cxc_coincide
  validate :valor_funcional_liberado_coincide
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def origen_recibo_factura_cliente_y_moneda_coinciden
    return unless detalle_recibo && recibos_ingreso && cabecera_factura && cliente && divisa

    errors.add(:recibos_ingreso, 'debe ser el recibo de la aplicación.') unless detalle_recibo.recibos_ingreso_id == recibos_ingreso_id
    errors.add(:cabecera_factura, 'debe ser la factura del detalle del recibo.') unless detalle_recibo.cabecera_factura_id == cabecera_factura_id
    errors.add(:cliente, 'debe ser el cliente de la factura y del recibo.') unless
      cabecera_factura.cliente_id == cliente_id && recibos_ingreso.cliente_id == cliente_id
    errors.add(:divisa, 'debe coincidir con la divisa del snapshot de la factura.') unless
      cabecera_factura.divisa_id == divisa_id && cabecera_factura.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s
  end

  def importe_aplicado_coincide_con_detalle
    return unless detalle_recibo && importe_aplicado_divisa.present? && detalle_recibo.deposito.present?

    esperado = BigDecimal(detalle_recibo.deposito.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    registrado = BigDecimal(importe_aplicado_divisa.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_aplicado_divisa, 'debe coincidir con el depósito aplicado al detalle del recibo.') unless esperado == registrado
  rescue ArgumentError, TypeError
    errors.add(:importe_aplicado_divisa, 'no tiene un valor decimal válido.')
  end

  def fecha_operacion_coincide_con_recibo_y_partida
    return unless fecha_operacion && recibos_ingreso && partida_cuenta_cobrar_divisa

    fecha_recibo = recibos_ingreso.fecha_equivalente&.to_date
    errors.add(:fecha_operacion, 'debe coincidir con la fecha del recibo.') unless fecha_recibo == fecha_operacion.to_date
    errors.add(:fecha_operacion, 'debe coincidir con la fecha de la partida CxC vinculada.') unless
      partida_cuenta_cobrar_divisa.fecha_operacion&.to_date == fecha_operacion.to_date
  end

  def partida_cxc_coincide
    return unless partida_cuenta_cobrar_divisa && detalle_recibo && recibos_ingreso && cabecera_factura && cliente && divisa

    partida = partida_cuenta_cobrar_divisa
    coincidencias = {
      evento: 'cobro',
      lado: 'credito',
      cabecera_factura_id: cabecera_factura_id,
      cliente_id: cliente_id,
      divisa_id: divisa_id,
      origen_type: 'RecibosIngreso',
      origen_id: recibos_ingreso_id,
      origen_detalle_type: 'DetalleRecibo',
      origen_detalle_id: detalle_recibo_id
    }
    coincidencias.each do |campo, esperado|
      errors.add(:partida_cuenta_cobrar_divisa, "no coincide con el snapshot de aplicación (#{campo}).") unless partida.public_send(campo).to_s == esperado.to_s
    end
    errors.add(:partida_cuenta_cobrar_divisa, 'no coincide con el código de divisa del snapshot.') unless
      partida.divisa_codigo_snapshot.to_s == divisa_codigo_snapshot.to_s
    comparar_importe(partida.importe_divisa, importe_aplicado_divisa, :partida_cuenta_cobrar_divisa, 'importe')
    comparar_importe(partida.tasa_aplicada, tasa_carrying_aplicada, :tasa_carrying_aplicada, 'tasa carrying', 10)
    comparar_importe(partida.importe_funcional, importe_funcional_liberado, :importe_funcional_liberado, 'importe funcional')
  end

  def valor_funcional_liberado_coincide
    return if importe_aplicado_divisa.blank? || tasa_carrying_aplicada.blank? || importe_funcional_liberado.blank?

    if partida_cuenta_cobrar_divisa&.fuente_tasa == 'valor_en_libros'
      esperado = BigDecimal(partida_cuenta_cobrar_divisa.importe_funcional.to_s).round(6, BigDecimal::ROUND_HALF_UP)
      registrado = BigDecimal(importe_funcional_liberado.to_s).round(6, BigDecimal::ROUND_HALF_UP)
      errors.add(:importe_funcional_liberado, 'debe coincidir exactamente con el valor en libros liberado del subledger.') unless esperado == registrado
      return
    end

    calculado = (BigDecimal(importe_aplicado_divisa.to_s) * BigDecimal(tasa_carrying_aplicada.to_s)).round(6, BigDecimal::ROUND_HALF_UP)
    registrado = BigDecimal(importe_funcional_liberado.to_s).round(6, BigDecimal::ROUND_HALF_UP)
    errors.add(:importe_funcional_liberado, 'debe coincidir con el importe aplicado valorizado al carrying rate.') unless calculado == registrado
  rescue ArgumentError, TypeError
    errors.add(:importe_funcional_liberado, 'no tiene un valor decimal válido.')
  end

  def comparar_importe(actual, esperado, atributo, etiqueta, escala = 6)
    return if actual.blank? || esperado.blank?

    coincide = BigDecimal(actual.to_s).round(escala, BigDecimal::ROUND_HALF_UP) ==
      BigDecimal(esperado.to_s).round(escala, BigDecimal::ROUND_HALF_UP)
    errors.add(atributo, "no coincide con el #{etiqueta} de la partida CxC.") unless coincide
  rescue ArgumentError, TypeError
    errors.add(atributo, "no tiene un #{etiqueta} decimal válido.")
  end

  def rechazar_mutacion
    errors.add(:base, 'Los snapshots de aplicación FX son append-only; registre un evento compensatorio.')
    throw(:abort)
  end
end
