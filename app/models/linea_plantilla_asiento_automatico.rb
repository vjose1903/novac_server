class LineaPlantillaAsientoAutomatico < ApplicationRecord
  self.table_name = 'lineas_plantillas_asientos_automaticos'

  SELECTORES_VALIDOS = %w[cuenta_fija entidad_configurada cuenta_forma_pago cuenta_origen cuenta_bancaria cuenta_politica_fx].freeze
  LADOS_VALIDOS = %w[debito credito].freeze
  AMBITOS_VALIDOS = %w[documento detalle pago aplicacion].freeze
  FUENTES_IMPORTE_VALIDAS = %w[total itbis descuento_valor base_neta base_bruta valor_funcional valor_funcional_origen_fx wac_devolucion_compra diferencia_wac_debito diferencia_wac_credito valor_funcional_recibido valor_funcional_cxc_liberado valor_funcional_cxp_liberado valor_funcional_pagado ganancia_perdida_realizada ganancia_revaluacion_fx perdida_revaluacion_fx monto_pago deposito mora wac_producto_terminado wac_ingrediente].freeze
  ROLES_CONTABLES_POR_EVENTO = {
    'factura_compra' => { 'inventario' => 'inventario' },
    'factura_compra_contado_efectivo' => { 'inventario' => 'inventario' },
    'factura_compra_credito_extranjera' => { 'inventario' => 'inventario' },
    'factura_venta_credito' => { 'ventas' => 'ingreso_ventas', 'descuento_ventas' => 'descuento_ventas' },
    'factura_venta_contado' => { 'ventas' => 'ingreso_ventas', 'descuento_ventas' => 'descuento_ventas' },
    'factura_venta_costo_ventas' => { 'costo_ventas' => 'costo_ventas', 'inventario' => 'inventario' },
    'conduce_independiente_costo_diferido' => { 'mercancia_entregada_no_facturada' => 'mercancia_entregada_no_facturada', 'inventario' => 'inventario' },
    'factura_venta_costo_conduce_independiente' => { 'costo_ventas' => 'costo_ventas', 'mercancia_entregada_no_facturada' => 'mercancia_entregada_no_facturada' },
    'factura_venta_costo_conduce_independiente_directo' => { 'costo_ventas' => 'costo_ventas', 'inventario' => 'inventario' },
    'regularizacion_faltante_compra' => { 'costo_ventas_faltante' => 'costo_ventas', 'inventario_compra_fuente' => 'inventario' },
    'nota_credito_venta' => { 'ingreso_ventas' => 'ingreso_ventas', 'descuento_ventas' => 'descuento_ventas', 'itbis_ventas' => 'itbis_ventas', 'cuenta_por_cobrar' => 'cuenta_por_cobrar', 'costo_ventas' => 'costo_ventas', 'inventario' => 'inventario' },
    'nota_credito_compra_fx' => { 'inventario' => 'inventario', 'itbis_compras' => 'itbis_compras', 'descuento_compras' => 'descuento_compras', 'compras' => 'compras', 'cuenta_por_pagar_fx' => 'cuenta_por_pagar_fx', 'diferencia_wac_debito' => 'diferencia_wac_debito', 'diferencia_wac_credito' => 'diferencia_wac_credito' },
    'nota_credito_reversion_regularizacion_faltante' => { 'inventario' => 'inventario', 'costo_ventas' => 'costo_ventas' },
    'transferencia_salida' => { 'cuenta_transito' => 'cuenta_transito', 'banco_origen' => 'banco_origen' },
    'transferencia_entrada' => { 'banco_destino' => 'banco_destino', 'cuenta_transito' => 'cuenta_transito' },
    'liquidacion_suplidor_cheque' => { 'cheque_pendiente_liquidacion' => 'cheque_pendiente_liquidacion', 'banco_cheque_liquidacion' => 'banco_cheque_liquidacion' },
    'deposito_traslado_caja' => { 'banco_deposito' => 'banco_deposito', 'cuenta_contrapartida_deposito' => 'cuenta_contrapartida_deposito', 'ganancia_realizada' => 'ganancia_realizada', 'perdida_realizada' => 'perdida_realizada' },
    'deposito_cobro_vinculado' => { 'banco_deposito' => 'banco_deposito', 'cuenta_contrapartida_deposito' => 'cuenta_contrapartida_deposito', 'ganancia_realizada' => 'ganancia_realizada', 'perdida_realizada' => 'perdida_realizada' },
    'deposito_otro' => { 'banco_deposito' => 'banco_deposito', 'cuenta_contrapartida_deposito' => 'cuenta_contrapartida_deposito', 'ganancia_realizada' => 'ganancia_realizada', 'perdida_realizada' => 'perdida_realizada' },
    'deposito_fx_traslado_caja' => { 'banco_deposito' => 'banco_deposito', 'cuenta_contrapartida_deposito' => 'cuenta_contrapartida_deposito', 'ganancia_realizada' => 'ganancia_realizada', 'perdida_realizada' => 'perdida_realizada' },
    'deposito_fx_cobro_vinculado' => { 'banco_deposito' => 'banco_deposito', 'cuenta_contrapartida_deposito' => 'cuenta_contrapartida_deposito', 'ganancia_realizada' => 'ganancia_realizada', 'perdida_realizada' => 'perdida_realizada' },
    'deposito_fx_otro' => { 'banco_deposito' => 'banco_deposito', 'cuenta_contrapartida_deposito' => 'cuenta_contrapartida_deposito', 'ganancia_realizada' => 'ganancia_realizada', 'perdida_realizada' => 'perdida_realizada' },
    'revaluacion_bancaria_fx' => {
      'banco_ganancia_revaluacion_fx' => 'banco_ganancia_revaluacion_fx',
      'ganancia_no_realizada_fx' => 'ganancia_no_realizada_fx',
      'perdida_no_realizada_fx' => 'perdida_no_realizada_fx',
      'banco_perdida_revaluacion_fx' => 'banco_perdida_revaluacion_fx'
    }
  }.freeze

  belongs_to :plantilla_asiento_automatico, inverse_of: :lineas_plantillas_asientos_automaticos
  belongs_to :cuenta_contable, optional: true
  belongs_to :configuracion_entidad_cuenta, optional: true

  validates :orden, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :plantilla_asiento_automatico_id }
  validates :concepto, :importe_key, presence: true
  validates :lado, inclusion: { in: LADOS_VALIDOS }
  validates :selector_tipo, inclusion: { in: SELECTORES_VALIDOS }
  validates :ambito, inclusion: { in: AMBITOS_VALIDOS }
  validates :omitir_si_cero, inclusion: { in: [true, false] }
  validate :importe_key_permitido, on: :publicacion
  validate :selector_completo, on: :publicacion
  validate :plantilla_editable
  before_destroy :proteger_destruccion

  def rol_contable_semantico(evento_key = plantilla_asiento_automatico&.key)
    evento = evento_key.to_s
    if %w[produccion_conversion produccion_desperdicio].include?(evento) && ambito == 'documento' && importe_key == 'valor_funcional'
      return 'inventario' if selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'inventario'
      return 'contrapartida_ajuste' if selector_tipo == 'cuenta_fija'
    end
    if %w[inventario_ajuste_entrada inventario_ajuste_salida].include?(evento) &&
        ambito == 'documento' && importe_key == 'valor_funcional'
      return 'inventario' if selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'inventario'
      return 'contrapartida_ajuste' if selector_tipo == 'cuenta_fija'
    end
    if evento == 'revaluacion_bancaria_fx' && selector_tipo == 'cuenta_bancaria' && selector_key.to_s == 'banco_revaluacion_fx'
      return importe_key == 'ganancia_revaluacion_fx' ? 'banco_ganancia_revaluacion_fx' : 'banco_perdida_revaluacion_fx'
    end
    if evento == 'transferencia_inventario_produccion' && ambito == 'detalle' &&
       selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'inventario'
      return 'inventario_terminado' if lado == 'debito' && importe_key == 'wac_producto_terminado'
      return 'inventario_ingrediente' if lado == 'credito' && importe_key == 'wac_ingrediente'
    end
    if ambito == 'detalle' && selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo'
      rol = ROLES_CONTABLES_POR_EVENTO.fetch(evento, {}).fetch(selector_key.to_s, nil)
      return rol if rol
    end

    if evento == 'factura_venta_costo_ventas' && ambito == 'detalle' && selector_tipo == 'cuenta_fija' && importe_key == 'valor_funcional'
      return lado == 'debito' ? 'costo_ventas' : 'inventario' if %w[debito credito].include?(lado)
    end

    if evento == 'conduce_independiente_costo_diferido' && ambito == 'detalle' && importe_key == 'valor_funcional'
      return 'mercancia_entregada_no_facturada' if lado == 'debito' && selector_tipo == 'cuenta_fija'
      return 'inventario' if lado == 'credito' && selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'inventario'
    end

    if evento == 'factura_venta_costo_conduce_independiente' && ambito == 'documento' && importe_key == 'valor_funcional'
      return 'costo_ventas' if lado == 'debito' && selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'costo_ventas'
      return 'mercancia_entregada_no_facturada' if lado == 'credito' && selector_tipo == 'cuenta_origen' && selector_key == 'mercancia_entregada_no_facturada'
    end

    if evento == 'factura_venta_costo_conduce_independiente_directo' && ambito == 'documento' && importe_key == 'valor_funcional'
      return 'costo_ventas' if lado == 'debito' && selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'costo_ventas'
      return 'inventario' if lado == 'credito' && selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'inventario'
    end

    if evento == 'regularizacion_faltante_compra' && ambito == 'documento' && selector_tipo == 'cuenta_origen' && importe_key == 'valor_funcional'
      return 'costo_ventas' if lado == 'debito' && selector_key == 'costo_ventas_faltante'
      return 'inventario' if lado == 'credito' && selector_key == 'inventario_compra_fuente'
    end

    if %w[factura_venta_credito factura_venta_contado].include?(evento) && ambito == 'detalle' && selector_tipo == 'cuenta_fija'
      return 'descuento_ventas' if importe_key == 'descuento_valor' && lado == 'debito'
      return 'ingreso_ventas' if %w[base_neta base_bruta].include?(importe_key) && lado == 'credito'
    end

    if %w[factura_venta_credito factura_venta_contado].include?(evento) && ambito == 'documento' && importe_key == 'itbis'
      return 'itbis_ventas'
    end

    if evento == 'factura_venta_credito' && ambito == 'documento' && importe_key == 'total' &&
       selector_tipo == 'entidad_configurada' && selector_entidad == 'cliente' && selector_key == 'cobrar'
      return 'cuenta_por_cobrar'
    end

    if %w[factura_compra factura_compra_credito_extranjera].include?(evento) && ambito == 'documento' &&
       lado == 'credito' && importe_key == 'total' && selector_tipo == 'entidad_configurada' &&
       selector_entidad == 'suplidor' && selector_key == 'pagar'
      return 'cuenta_por_pagar'
    end

    if evento == 'recibo_ingreso' && ambito == 'aplicacion' &&
       selector_tipo == 'cuenta_origen' && selector_key == 'cuenta_por_cobrar'
      return 'cuenta_por_cobrar'
    end
    if evento == 'recibo_ingreso' && ambito == 'aplicacion' &&
       selector_tipo == 'cuenta_origen' && selector_key == 'cuenta_por_cobrar_fx' && importe_key == 'valor_funcional_cxc_liberado'
      return 'cuenta_por_cobrar_fx'
    end
    if evento == 'recibo_ingreso' && ambito == 'pago' && selector_tipo == 'cuenta_bancaria' &&
       selector_key == 'banco_recibo_fx' && importe_key == 'valor_funcional_recibido'
      return 'banco_recibo_fx'
    end
    if evento == 'recibo_ingreso' && ambito == 'documento' && selector_tipo == 'cuenta_politica_fx' &&
       importe_key == 'ganancia_perdida_realizada' && %w[ganancia_realizada perdida_realizada].include?(selector_key.to_s)
      return selector_key.to_s
    end
    if evento == 'pago_suplidor_fx' && ambito == 'aplicacion' && selector_tipo == 'cuenta_origen' &&
       selector_key == 'cuenta_por_pagar_fx' && importe_key == 'valor_funcional_cxp_liberado'
      return 'cuenta_por_pagar_fx'
    end
    if evento == 'pago_suplidor_fx' && ambito == 'pago' && selector_tipo == 'cuenta_bancaria' &&
       selector_key == 'banco_pago_suplidor_fx' && importe_key == 'valor_funcional_pagado'
      return 'banco_pago_suplidor_fx'
    end
    if evento == 'pago_suplidor_fx' && ambito == 'documento' && selector_tipo == 'cuenta_politica_fx' &&
       importe_key == 'ganancia_perdida_realizada' && %w[ganancia_realizada perdida_realizada].include?(selector_key.to_s)
      return selector_key.to_s
    end
    if evento == 'revaluacion_bancaria_fx' && ambito == 'documento' && importe_key == 'ganancia_revaluacion_fx'
      return 'banco_ganancia_revaluacion_fx' if lado == 'debito' && selector_tipo == 'cuenta_bancaria' && selector_key == 'banco_revaluacion_fx'
      return 'ganancia_no_realizada_fx' if lado == 'credito' && selector_tipo == 'cuenta_politica_fx' && selector_key == 'ganancia_no_realizada_fx'
    end
    if evento == 'revaluacion_bancaria_fx' && ambito == 'documento' && importe_key == 'perdida_revaluacion_fx'
      return 'perdida_no_realizada_fx' if lado == 'debito' && selector_tipo == 'cuenta_politica_fx' && selector_key == 'perdida_no_realizada_fx'
      return 'banco_perdida_revaluacion_fx' if lado == 'credito' && selector_tipo == 'cuenta_bancaria' && selector_key == 'banco_revaluacion_fx'
    end
    if evento == 'pago_suplidor_cheque' && ambito == 'aplicacion' &&
       selector_tipo == 'cuenta_origen' && selector_key == 'cuenta_por_pagar'
      return 'cuenta_por_pagar'
    end
    if evento == 'pago_suplidor_cheque' && ambito == 'pago' && importe_key == 'monto_pago'
      return 'pago_suplidor_cheque'
    end
    if evento == 'liquidacion_suplidor_cheque' && ambito == 'documento' && importe_key == 'total'
      return selector_key.to_s if %w[cheque_pendiente_liquidacion banco_cheque_liquidacion].include?(selector_key.to_s)
    end

    if evento == 'nota_credito_venta' && ambito == 'detalle' && selector_tipo == 'cuenta_origen'
      return ROLES_CONTABLES_POR_EVENTO.fetch(evento, {}).fetch(selector_key.to_s, nil)
    end
    if evento == 'nota_credito_compra_fx' && selector_tipo == 'cuenta_origen'
      return ROLES_CONTABLES_POR_EVENTO.fetch(evento, {}).fetch(selector_key.to_s, nil)
    end
    if evento == 'nota_credito_compra_fx' && selector_tipo == 'cuenta_fija' &&
       %w[diferencia_wac_debito diferencia_wac_credito].include?(selector_key.to_s)
      return selector_key.to_s
    end
    if evento == 'nota_credito_reversion_regularizacion_faltante' && ambito == 'documento' &&
       selector_tipo == 'cuenta_origen' && importe_key == 'valor_funcional'
      return selector_key.to_s if %w[inventario costo_ventas].include?(selector_key.to_s)
    end
    if %w[transferencia_salida transferencia_entrada].include?(evento) && ambito == 'documento' && importe_key == 'total'
      return selector_key.to_s if %w[cuenta_transito banco_origen banco_destino].include?(selector_key.to_s)
    end
    if %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(evento) && ambito == 'documento' && %w[total valor_funcional_origen_fx].include?(importe_key)
      return selector_key.to_s if %w[banco_deposito cuenta_contrapartida_deposito].include?(selector_key.to_s)
    end
    if %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(evento) && ambito == 'documento'
      return selector_key.to_s if selector_tipo == 'cuenta_politica_fx' && importe_key == 'ganancia_perdida_realizada' && %w[ganancia_realizada perdida_realizada].include?(selector_key.to_s)
      return 'cuenta_contrapartida_deposito' if importe_key == 'valor_funcional_origen_fx' && selector_key.to_s == 'cuenta_contrapartida_deposito'
    end

    nil
  end

  def error_rol_contable_semantico
    rol = rol_contable_semantico
    return nil unless rol

    lado_esperado = if %w[produccion_conversion produccion_desperdicio].include?(plantilla_asiento_automatico&.key)
      inventario_entrada = plantilla_asiento_automatico.key == 'produccion_conversion'
      rol == 'inventario' ? (inventario_entrada ? 'debito' : 'credito') : (inventario_entrada ? 'credito' : 'debito')
    elsif %w[inventario_ajuste_entrada inventario_ajuste_salida].include?(plantilla_asiento_automatico&.key)
      inventario_entrada = plantilla_asiento_automatico.key == 'inventario_ajuste_entrada'
      rol == 'inventario' ? (inventario_entrada ? 'debito' : 'credito') : (inventario_entrada ? 'credito' : 'debito')
    elsif plantilla_asiento_automatico&.key == 'transferencia_inventario_produccion'
      { 'inventario_terminado' => 'debito', 'inventario_ingrediente' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'nota_credito_venta'
      {
        'ingreso_ventas' => 'debito',
        'descuento_ventas' => 'credito',
        'itbis_ventas' => 'debito',
        'cuenta_por_cobrar' => 'credito',
        'costo_ventas' => 'credito',
        'inventario' => 'debito'
      }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'nota_credito_compra_fx'
      { 'cuenta_por_pagar_fx' => 'debito', 'inventario' => 'credito', 'itbis_compras' => 'credito', 'descuento_compras' => 'debito', 'compras' => 'credito', 'diferencia_wac_debito' => 'debito', 'diferencia_wac_credito' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'nota_credito_reversion_regularizacion_faltante'
      { 'inventario' => 'debito', 'costo_ventas' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'transferencia_salida'
      { 'cuenta_transito' => 'debito', 'banco_origen' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'transferencia_entrada'
      { 'banco_destino' => 'debito', 'cuenta_transito' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'liquidacion_suplidor_cheque'
      { 'cheque_pendiente_liquidacion' => 'debito', 'banco_cheque_liquidacion' => 'credito' }.fetch(rol)
    elsif %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(plantilla_asiento_automatico&.key)
      { 'banco_deposito' => 'debito', 'cuenta_contrapartida_deposito' => 'credito' }.fetch(rol)
    elsif %w[factura_compra factura_compra_contado_efectivo factura_compra_credito_extranjera].include?(plantilla_asiento_automatico&.key) && rol == 'inventario'
      'debito'
    elsif rol == 'cuenta_por_pagar' && %w[factura_compra factura_compra_credito_extranjera].include?(plantilla_asiento_automatico&.key)
      'credito'
    elsif rol == 'cuenta_por_cobrar' && plantilla_asiento_automatico&.key == 'recibo_ingreso'
      'credito'
    elsif rol == 'cuenta_por_cobrar_fx' && plantilla_asiento_automatico&.key == 'recibo_ingreso'
      'credito'
    elsif rol == 'banco_recibo_fx' && plantilla_asiento_automatico&.key == 'recibo_ingreso'
      'debito'
    elsif rol == 'ganancia_realizada' && (%w[recibo_ingreso deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(plantilla_asiento_automatico&.key))
      'credito'
    elsif rol == 'perdida_realizada' && (%w[recibo_ingreso deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(plantilla_asiento_automatico&.key))
      'debito'
    elsif rol == 'cuenta_por_pagar_fx' && plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
      'debito'
    elsif rol == 'banco_pago_suplidor_fx' && plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
      'credito'
    elsif rol == 'ganancia_realizada' && plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
      'credito'
    elsif rol == 'perdida_realizada' && plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
      'debito'
    elsif rol == 'cuenta_por_pagar' && plantilla_asiento_automatico&.key == 'pago_suplidor_cheque'
      'debito'
    elsif rol == 'pago_suplidor_cheque' && plantilla_asiento_automatico&.key == 'pago_suplidor_cheque'
      'credito'
    elsif plantilla_asiento_automatico&.key == 'conduce_independiente_costo_diferido'
      { 'mercancia_entregada_no_facturada' => 'debito', 'inventario' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'factura_venta_costo_conduce_independiente'
      { 'costo_ventas' => 'debito', 'mercancia_entregada_no_facturada' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'factura_venta_costo_conduce_independiente_directo'
      { 'costo_ventas' => 'debito', 'inventario' => 'credito' }.fetch(rol)
    elsif plantilla_asiento_automatico&.key == 'regularizacion_faltante_compra'
      { 'costo_ventas' => 'debito', 'inventario' => 'credito' }.fetch(rol)
    else
      {
        'ingreso_ventas' => 'credito',
        'descuento_ventas' => 'debito',
        'itbis_ventas' => 'credito',
        'costo_ventas' => 'debito',
        'inventario' => 'credito',
        'cuenta_por_cobrar' => 'debito'
      }.fetch(rol)
    end
    return nil if lado == lado_esperado

    "La línea #{orden} debe ser #{lado_esperado} para el rol contable #{rol}."
  end

  private

  def importe_key_permitido
    return if FUENTES_IMPORTE_VALIDAS.include?(importe_key)

    errors.add(:importe_key, 'no es una fuente de importe permitida.')
  end

  def selector_completo
    if %w[factura_compra factura_compra_contado_efectivo factura_compra_credito_extranjera].include?(plantilla_asiento_automatico&.key) &&
        selector_tipo == 'entidad_configurada' && selector_entidad == 'articulo' && selector_key == 'inventario'
      errors.add(:ambito, 'debe ser detalle para evidenciar el débito de inventario de cada compra.') unless ambito == 'detalle'
      errors.add(:lado, 'debe ser débito para evidenciar el inventario adquirido.') unless lado == 'debito'
      errors.add(:importe_key, 'debe ser valor_funcional del movimiento WAC de compra.') unless importe_key == 'valor_funcional'
      errors.add(:omitir_si_cero, 'debe estar activo para omitir servicios y líneas sin entrada WAC.') unless omitir_si_cero == true
    end
    if %w[factura_compra factura_compra_credito_extranjera].include?(plantilla_asiento_automatico&.key) &&
       selector_tipo == 'entidad_configurada' && selector_entidad == 'suplidor' && selector_key == 'pagar'
      errors.add(:ambito, 'debe ser documento para conservar la cuenta por pagar de la factura.') unless ambito == 'documento'
      errors.add(:lado, 'debe ser crédito para reconocer la obligación con el suplidor.') unless lado == 'credito'
      errors.add(:importe_key, 'debe ser total para conservar el saldo histórico de la obligación.') unless importe_key == 'total'
      errors.add(:omitir_si_cero, 'debe permanecer desactivado para conservar la obligación completa.') unless omitir_si_cero == false
    end
    if ambito == 'detalle' && selector_tipo == 'entidad_configurada' && selector_entidad != 'articulo'
      errors.add(:selector_entidad, 'debe ser artículo para líneas por detalle.')
    end
    permite_banco_tender_fx = plantilla_asiento_automatico&.key == 'recibo_ingreso' &&
      selector_tipo == 'cuenta_bancaria' && selector_key == 'banco_recibo_fx' && importe_key == 'valor_funcional_recibido'
    permite_banco_pago_suplidor_fx = plantilla_asiento_automatico&.key == 'pago_suplidor_fx' &&
      selector_tipo == 'cuenta_bancaria' && selector_key == 'banco_pago_suplidor_fx' && importe_key == 'valor_funcional_pagado'
    if ambito == 'pago' && selector_tipo != 'cuenta_forma_pago' && plantilla_asiento_automatico&.key != 'pago_suplidor_cheque' && !permite_banco_tender_fx && !permite_banco_pago_suplidor_fx
      errors.add(:selector_tipo, 'debe mapear una forma de pago cuando el ámbito es pago.')
    end
    if ambito == 'pago' && plantilla_asiento_automatico&.key == 'pago_suplidor_cheque' && !%w[cuenta_bancaria cuenta_fija].include?(selector_tipo)
      errors.add(:selector_tipo, 'debe elegir explícitamente el banco del cheque o una cuenta fija de cheques pendientes.')
    end
    if plantilla_asiento_automatico&.key == 'liquidacion_suplidor_cheque'
      unless ambito == 'documento' && importe_key == 'total' && omitir_si_cero == false
        errors.add(:base, 'La liquidación de cheque requiere líneas documento por total, obligatorias.')
      end
      if selector_key == 'cheque_pendiente_liquidacion'
        errors.add(:selector_tipo, 'debe resolver la cuenta transitoria histórica del pago.') unless selector_tipo == 'cuenta_origen'
      elsif selector_key == 'banco_cheque_liquidacion'
        errors.add(:selector_tipo, 'debe resolver la cuenta bancaria del cheque.') unless selector_tipo == 'cuenta_bancaria'
      else
        errors.add(:selector_key, 'debe ser cheque_pendiente_liquidacion o banco_cheque_liquidacion.')
      end
    end
    if ambito != 'pago' && selector_tipo == 'cuenta_forma_pago'
      errors.add(:selector_tipo, 'solo se puede usar con el ámbito pago.')
    end
    if ambito == 'pago' && importe_key != 'monto_pago' &&
        !(plantilla_asiento_automatico&.key == 'recibo_ingreso' && selector_tipo == 'cuenta_bancaria' && selector_key == 'banco_recibo_fx' && importe_key == 'valor_funcional_recibido') &&
        !permite_banco_pago_suplidor_fx
      errors.add(:importe_key, 'debe ser monto_pago para líneas por forma de pago.')
    end
    if ambito != 'pago' && importe_key == 'monto_pago'
      errors.add(:importe_key, 'solo se puede usar con el ámbito pago.')
    end
    if ambito == 'pago' && plantilla_asiento_automatico&.key != 'pago_suplidor_cheque' && !permite_banco_pago_suplidor_fx && omitir_si_cero != true
      errors.add(:omitir_si_cero, 'debe estar activo para líneas por forma de pago que no aparezcan en la factura.')
    end
    if ambito == 'pago' && permite_banco_pago_suplidor_fx && omitir_si_cero != false
      errors.add(:omitir_si_cero, 'debe permanecer desactivado para exigir el importe funcional pagado.')
    end
    if importe_key == 'valor_funcional_pagado' && !permite_banco_pago_suplidor_fx
      errors.add(:base, 'El importe funcional pagado solo aplica al banco de un pago FX a suplidor.')
    end
    if ambito == 'aplicacion' && !%w[recibo_ingreso pago_suplidor_cheque pago_suplidor_fx].include?(plantilla_asiento_automatico&.key)
      errors.add(:ambito, 'solo se puede usar con recibos o pagos de suplidor admitidos.')
    end
    if ambito == 'aplicacion' && !%w[deposito mora valor_funcional_cxc_liberado valor_funcional_cxp_liberado].include?(importe_key)
      errors.add(:importe_key, 'debe ser una fuente válida para la aplicación del evento.')
    end
    if importe_key == 'valor_funcional_cxp_liberado' &&
       !(ambito == 'aplicacion' && plantilla_asiento_automatico&.key == 'pago_suplidor_fx')
      errors.add(:importe_key, 'solo se puede usar para liberar la CxP histórica en un pago FX a suplidor.')
    end
    if ambito != 'aplicacion' && %w[deposito mora].include?(importe_key)
      errors.add(:importe_key, 'solo se puede usar con el ámbito de aplicación de recibos.')
    end
    if ambito == 'aplicacion' && importe_key == 'deposito'
      es_pago_suplidor = plantilla_asiento_automatico&.key == 'pago_suplidor_cheque'
      errors.add(:selector_tipo, 'debe resolver la cuenta histórica de origen.') unless selector_tipo == 'cuenta_origen'
      rol_esperado = es_pago_suplidor ? 'cuenta_por_pagar' : 'cuenta_por_cobrar'
      errors.add(:selector_key, "debe ser #{rol_esperado} para resolver la deuda original.") unless selector_key == rol_esperado
      lado_esperado = es_pago_suplidor ? 'debito' : 'credito'
      errors.add(:lado, "debe #{es_pago_suplidor ? 'debitar' : 'acreditar'} la cuenta histórica de la factura.") unless lado == lado_esperado
      errors.add(:omitir_si_cero, 'debe omitirse cuando la aplicación no liquida CxC.') unless omitir_si_cero == true
      errors.add(:cuenta_contable, 'no aplica para la cuenta histórica de origen.') if cuenta_contable_id.present?
      errors.add(:configuracion_entidad_cuenta, 'no aplica para la cuenta histórica de origen.') if configuracion_entidad_cuenta_id.present?
    end
    if ambito == 'aplicacion' && importe_key == 'mora'
      errors.add(:selector_tipo, 'debe seleccionar una cuenta fija para mora.') unless selector_tipo == 'cuenta_fija'
      errors.add(:lado, 'debe acreditar el ingreso de mora.') unless lado == 'credito'
      errors.add(:omitir_si_cero, 'debe omitirse cuando el recibo no cobra mora.') unless omitir_si_cero == true
    end
    if ambito == 'aplicacion' && importe_key == 'valor_funcional_cxc_liberado'
      errors.add(:selector_tipo, 'debe resolver la cuenta histórica de origen.') unless selector_tipo == 'cuenta_origen'
      errors.add(:selector_key, 'debe identificar cuenta_por_cobrar_fx.') unless selector_key == 'cuenta_por_cobrar_fx'
      errors.add(:lado, 'debe acreditar la CxC histórica.') unless lado == 'credito'
      errors.add(:omitir_si_cero, 'debe omitirse si no existe una aplicación FX.') unless omitir_si_cero == true
    end
    if ambito == 'aplicacion' && importe_key == 'valor_funcional_cxp_liberado'
      errors.add(:plantilla_asiento_automatico, 'solo admite CxP FX en pagos a suplidor extranjeros.') unless plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
      errors.add(:selector_tipo, 'debe resolver la cuenta por pagar histórica de la compra extranjera.') unless selector_tipo == 'cuenta_origen'
      errors.add(:selector_key, 'debe identificar cuenta_por_pagar_fx.') unless selector_key == 'cuenta_por_pagar_fx'
      errors.add(:lado, 'debe debitar el valor en libros de CxP.') unless lado == 'debito'
      errors.add(:omitir_si_cero, 'debe omitirse si no existe una aplicación FX.') unless omitir_si_cero == true
      errors.add(:cuenta_contable, 'no aplica para la cuenta por pagar histórica.') if cuenta_contable_id.present?
      errors.add(:configuracion_entidad_cuenta, 'no aplica para una cuenta histórica de origen.') if configuracion_entidad_cuenta_id.present?
    end
    if (selector_tipo == 'cuenta_origen' ||
        (plantilla_asiento_automatico&.key == 'nota_credito_compra_fx' && selector_tipo == 'cuenta_fija' &&
          %w[diferencia_wac_debito diferencia_wac_credito].include?(selector_key))) && ambito != 'aplicacion'
      permitido_nota = plantilla_asiento_automatico&.key == 'nota_credito_venta' && ambito == 'detalle' &&
        %w[ingreso_ventas descuento_ventas itbis_ventas cuenta_por_cobrar costo_ventas inventario].include?(selector_key)
      permitido_nota_compra = plantilla_asiento_automatico&.key == 'nota_credito_compra_fx' &&
        (((ambito == 'detalle' && %w[inventario itbis_compras descuento_compras compras].include?(selector_key)) ||
          (ambito == 'documento' && selector_key == 'cuenta_por_pagar_fx')) && selector_tipo == 'cuenta_origen' ||
          (ambito == 'documento' && %w[diferencia_wac_debito diferencia_wac_credito].include?(selector_key) && selector_tipo == 'cuenta_fija'))
      permitido_reclasificacion = plantilla_asiento_automatico&.key == 'factura_venta_costo_conduce_independiente' && ambito == 'documento' && selector_key == 'mercancia_entregada_no_facturada'
      permitido_regularizacion = plantilla_asiento_automatico&.key == 'regularizacion_faltante_compra' && ambito == 'documento' &&
        %w[costo_ventas_faltante inventario_compra_fuente].include?(selector_key)
      permitido_deposito_cobro_vinculado_fx = plantilla_asiento_automatico&.key == 'deposito_fx_cobro_vinculado' &&
        ambito == 'documento' && lado == 'credito' && importe_key == 'valor_funcional_origen_fx' &&
        selector_key == 'cuenta_contrapartida_deposito' && rol_contable_semantico == 'cuenta_contrapartida_deposito' &&
        omitir_si_cero == false && cuenta_contable_id.nil? && configuracion_entidad_cuenta_id.nil?
      permitido_deposito_cobro_vinculado = plantilla_asiento_automatico&.key == 'deposito_cobro_vinculado' &&
        ambito == 'documento' && lado == 'credito' && importe_key == 'total' &&
        selector_key == 'cuenta_contrapartida_deposito' && rol_contable_semantico == 'cuenta_contrapartida_deposito' &&
        omitir_si_cero == false && cuenta_contable_id.nil? && configuracion_entidad_cuenta_id.nil?
      permitido_reversa_regularizacion = plantilla_asiento_automatico&.key == 'nota_credito_reversion_regularizacion_faltante' &&
        ambito == 'documento' && %w[inventario costo_ventas].include?(selector_key)
      permitido_pago_fx = plantilla_asiento_automatico&.key == 'pago_suplidor_fx' && ambito == 'aplicacion' && selector_key == 'cuenta_por_pagar_fx'
      errors.add(:selector_tipo, 'solo se puede usar en aplicaciones de recibos o pagos FX, notas de crédito, reclasificaciones, regularizaciones o contrapartidas históricas de depósitos vinculados.') unless permitido_nota || permitido_nota_compra || permitido_reclasificacion || permitido_regularizacion || permitido_reversa_regularizacion || permitido_pago_fx || permitido_deposito_cobro_vinculado_fx || permitido_deposito_cobro_vinculado
      if permitido_regularizacion
        errors.add(:selector_key, 'debe identificar COGS histórico del faltante o inventario histórico de la compra.') unless
          %w[costo_ventas_faltante inventario_compra_fuente].include?(selector_key)
        errors.add(:importe_key, 'debe ser valor_funcional para usar la cuenta histórica del tramo.') unless importe_key == 'valor_funcional'
        errors.add(:cuenta_contable, 'no se puede enviar una cuenta fija para un snapshot histórico.') if cuenta_contable_id.present?
        errors.add(:configuracion_entidad_cuenta, 'no aplica para una cuenta histórica de origen.') if configuracion_entidad_cuenta_id.present?
        errors.add(:omitir_si_cero, 'debe permanecer desactivado para exigir las dos líneas del posting.') unless omitir_si_cero == false
      end
      if permitido_reversa_regularizacion
        errors.add(:importe_key, 'debe ser valor_funcional para usar los snapshots históricos de la reversa parcial.') unless importe_key == 'valor_funcional'
        errors.add(:cuenta_contable, 'no se puede enviar una cuenta fija para un snapshot histórico.') if cuenta_contable_id.present?
        errors.add(:configuracion_entidad_cuenta, 'no aplica para una cuenta histórica de origen.') if configuracion_entidad_cuenta_id.present?
        errors.add(:omitir_si_cero, 'debe permanecer desactivado para exigir las dos líneas del posting.') unless omitir_si_cero == false
      end
    end
    if ambito == 'detalle' && plantilla_asiento_automatico&.key == 'nota_credito_venta' && selector_tipo != 'cuenta_origen'
      errors.add(:selector_tipo, 'debe seleccionar la cuenta histórica de la factura para notas de crédito.')
    end
    if plantilla_asiento_automatico&.key == 'nota_credito_venta' && importe_key != 'valor_funcional'
      errors.add(:importe_key, 'debe ser valor_funcional para invertir el importe histórico de la factura.')
    end
    if plantilla_asiento_automatico&.key == 'nota_credito_compra_fx'
      es_diferencia_wac = %w[diferencia_wac_debito diferencia_wac_credito].include?(selector_key.to_s)
      errors.add(:selector_tipo, 'debe resolver una cuenta histórica, salvo el rol fijo explícito de diferencia WAC.') unless
        es_diferencia_wac ? selector_tipo == 'cuenta_fija' : selector_tipo == 'cuenta_origen'
      errors.add(:importe_key, 'debe usar un importe funcional respaldado por el detalle o el WAC de la NC.') unless
        es_diferencia_wac || %w[valor_funcional wac_devolucion_compra total itbis descuento_valor].include?(importe_key)
      errors.add(:importe_key, 'debe usar el valor WAC de devolución para el rol inventario.') if
        selector_key == 'inventario' && ambito == 'detalle' && importe_key != 'wac_devolucion_compra'
      errors.add(:importe_key, 'solo aplica al rol inventario de detalle de NC de compra FX.') if
        importe_key == 'wac_devolucion_compra' && !(ambito == 'detalle' && selector_key == 'inventario')
      if %w[diferencia_wac_debito diferencia_wac_credito].include?(selector_key.to_s)
        errors.add(:selector_tipo, 'debe usar una cuenta fija elegida por el contador para la diferencia WAC.') unless selector_tipo == 'cuenta_fija'
        errors.add(:importe_key, 'no coincide con el lado de la diferencia WAC.') unless importe_key == selector_key
        errors.add(:ambito, 'debe ser documento para el total de diferencia WAC.') unless ambito == 'documento'
        errors.add(:omitir_si_cero, 'debe omitirse cuando el diferencial WAC sea cero.') unless omitir_si_cero
        errors.add(:cuenta_contable, 'debe ser una cuenta auxiliar elegida para la diferencia WAC.') unless cuenta_contable&.estado? && !cuenta_contable.is_control
      end
      errors.add(:omitir_si_cero, 'solo se permite omitir componentes históricos opcionales.') if
        selector_key == 'cuenta_por_pagar_fx' && omitir_si_cero
    end

    case selector_tipo
    when 'cuenta_fija'
      errors.add(:cuenta_contable, 'debe ser una cuenta activa y auxiliar.') unless cuenta_contable&.estado && !cuenta_contable.is_control
      if plantilla_asiento_automatico&.key == 'conduce_independiente_costo_diferido'
        control = cuenta_contable&.cuenta_control
        elegible = cuenta_contable&.estado? && cuenta_contable.is_control == false &&
          control&.estado? && control.is_control && cuenta_contable.grupo_cuenta&.estado? &&
          cuenta_contable.grupo_cuenta.grupo.to_i == 1 && control.grupo_cuenta_id == cuenta_contable.grupo_cuenta_id
        errors.add(:cuenta_contable, 'debe ser una auxiliar activa elegida por la empresa dentro del grupo 1 (activo), con control activo.') unless elegible
      end
      errors.add(:configuracion_entidad_cuenta, 'no aplica para cuentas fijas.') if configuracion_entidad_cuenta_id.present?
    when 'entidad_configurada'
      errors.add(:selector_entidad, 'es obligatorio para una cuenta configurada por entidad.') if selector_entidad.blank?
      errors.add(:selector_key, 'es obligatorio para una cuenta configurada por entidad.') if selector_key.blank?
      errors.add(:configuracion_entidad_cuenta, 'debe corresponder a la entidad y clave seleccionadas.') unless
        configuracion_entidad_cuenta&.entidad == selector_entidad && configuracion_entidad_cuenta&.key == selector_key
      errors.add(:cuenta_contable, 'no aplica para cuentas configuradas por entidad.') if cuenta_contable_id.present?
    when 'cuenta_forma_pago'
      errors.add(:selector_key, 'debe indicar una forma de pago válida.') unless MetodoDePago::FORMAS_PERMITIDAS.include?(selector_key)
      errors.add(:cuenta_contable, 'debe ser una cuenta auxiliar activa con cuenta control.') unless cuenta_contable&.estado && !cuenta_contable.is_control && cuenta_contable.cuenta_control_id.present?
      errors.add(:configuracion_entidad_cuenta, 'no aplica para cuentas de formas de pago.') if configuracion_entidad_cuenta_id.present?
    when 'cuenta_origen'
      errors.add(:selector_key, 'debe identificar el rol contable de la cuenta original.') if selector_key.blank?
      errors.add(:cuenta_contable, 'no aplica para cuentas tomadas del documento origen.') if cuenta_contable_id.present?
      errors.add(:configuracion_entidad_cuenta, 'no aplica para cuentas tomadas del documento origen.') if configuracion_entidad_cuenta_id.present?
    when 'cuenta_bancaria'
      evento = plantilla_asiento_automatico&.key
      clave_permitida = (evento == 'transferencia_salida' && selector_key == 'banco_origen') ||
        (evento == 'transferencia_entrada' && selector_key == 'banco_destino') ||
        (%w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(evento) && selector_key == 'banco_deposito') ||
        (evento == 'liquidacion_suplidor_cheque' && selector_key == 'banco_cheque_liquidacion') ||
        (evento == 'pago_suplidor_cheque' && selector_key == 'banco_cheque') ||
        (evento == 'recibo_ingreso' && selector_key == 'banco_recibo_fx') ||
        (evento == 'pago_suplidor_fx' && selector_key == 'banco_pago_suplidor_fx') ||
        (evento == 'revaluacion_bancaria_fx' && selector_key == 'banco_revaluacion_fx')
      errors.add(:selector_key, 'debe corresponder al banco del documento origen.') unless clave_permitida
      ambitos_validos_banco = %w[pago_suplidor_cheque recibo_ingreso pago_suplidor_fx].include?(evento) ? %w[pago] : %w[documento]
      importe_esperado = if evento == 'recibo_ingreso' then 'valor_funcional_recibido'
      elsif evento == 'pago_suplidor_cheque' then 'monto_pago'
      elsif evento == 'pago_suplidor_fx' then 'valor_funcional_pagado'
      else 'total'
      end
      if evento == 'revaluacion_bancaria_fx'
        errors.add(:ambito, 'debe ser documento para revaluaciones bancarias.') unless ambito == 'documento'
        errors.add(:importe_key, 'debe ser ganancia_revaluacion_fx o perdida_revaluacion_fx.') unless %w[ganancia_revaluacion_fx perdida_revaluacion_fx].include?(importe_key)
      else
        errors.add(:ambito, 'debe ser documento/pago para liquidaciones bancarias.') unless ambitos_validos_banco.include?(ambito)
        errors.add(:importe_key, "debe ser #{importe_esperado} para liquidaciones bancarias.") unless importe_key == importe_esperado
      end
      errors.add(:cuenta_contable, 'no aplica para cuentas bancarias resueltas desde la transferencia.') if cuenta_contable_id.present?
      errors.add(:configuracion_entidad_cuenta, 'no aplica para cuentas bancarias resueltas desde la transferencia.') if configuracion_entidad_cuenta_id.present?
    when 'cuenta_politica_fx'
      permitido = (%w[recibo_ingreso pago_suplidor_fx deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(plantilla_asiento_automatico&.key)) && ambito == 'documento' &&
        %w[ganancia_realizada perdida_realizada].include?(selector_key.to_s) && importe_key == 'ganancia_perdida_realizada'
      permitido ||= plantilla_asiento_automatico&.key == 'revaluacion_bancaria_fx' && ambito == 'documento' &&
        ((selector_key == 'ganancia_no_realizada_fx' && importe_key == 'ganancia_revaluacion_fx') ||
          (selector_key == 'perdida_no_realizada_fx' && importe_key == 'perdida_revaluacion_fx'))
      errors.add(:selector_key, 'debe identificar ganancia_realizada o perdida_realizada del snapshot de política.') unless permitido
      errors.add(:lado, 'debe ser crédito para ganancia y débito para pérdida.') if
        (selector_key == 'ganancia_realizada' && lado != 'credito') || (selector_key == 'perdida_realizada' && lado != 'debito')
      errors.add(:omitir_si_cero, 'debe omitirse cuando no corresponda ganancia o pérdida.') unless omitir_si_cero == true
      errors.add(:lado, 'debe ser crédito para ganancia y débito para pérdida no realizada.') if
        (selector_key == 'ganancia_no_realizada_fx' && lado != 'credito') || (selector_key == 'perdida_no_realizada_fx' && lado != 'debito')
      errors.add(:cuenta_contable, 'se resuelve desde la política FX inmutable.') if cuenta_contable_id.present?
      errors.add(:configuracion_entidad_cuenta, 'no aplica para la política FX.') if configuracion_entidad_cuenta_id.present?
    end
  end

  def plantilla_editable
    if plantilla_asiento_automatico&.publicada_at_in_database.present? && (new_record? || has_changes_to_save?)
      errors.add(:base, 'No se pueden cambiar líneas de una plantilla publicada; cree una nueva versión.')
    end
  end

  def proteger_destruccion
    return unless plantilla_asiento_automatico&.publicada_at_in_database.present?
    errors.add(:base, 'No se pueden eliminar líneas de una plantilla publicada.')
    throw :abort
  end
end
