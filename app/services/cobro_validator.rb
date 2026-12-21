require 'bigdecimal'

# Validación autoritativa de un recibo de ingreso, evaluada DENTRO de la transacción y bajo los locks del cobro
# (cliente -> facturas por id -> secuencia), antes de escribir nada. Ver docs/cobros-contrato.md.
#
# Devuelve un Response: status 200 si todo es válido; si no, 409 con msg y data = { codigo:, facturas: [...] }.
class CobroValidator
  TIPO_RECIBO       = 17
  CODIGO_CONTRATO   = 'contrato_desactualizado'.freeze
  CODIGO_VALIDACION = 'cobro_invalido'.freeze
  CODIGO_MORA       = 'mora_discrepancia'.freeze
  CODIGO_BALANCE    = 'balance_cambiado'.freeze
  CODIGO_FECHA      = 'fecha_calculo_discrepancia'.freeze

  # Porcentajes mensuales que ofrece el selector de mora del FE (la opción 'personalizada' va por modo_mora).
  PORCENTAJES_PERMITIDOS = [BigDecimal('0'), BigDecimal('1'), BigDecimal('1.5'), BigDecimal('2')].freeze
  MODOS_MORA             = %w[automatica personalizada].freeze

  # Tope de importes: evita desbordes numéricos (las columnas son float y los totales se redondean a 2 decimales).
  MAX_MONTO = BigDecimal('999999999999.99')

  # `legado: true`: cliente anterior al contrato en una empresa sin mora (ya verificado por MoraConfiguracion): sin campos de
  # mora/fecha de cálculo; se valida existencia, pertenencia, disponibilidad, balance suficiente y totales (mora = 0).
  def self.call(params, legado: false)
    new(params, legado: legado).call
  end

  # Normalización previa a cualquier lock o escritura: estructura del cuerpo e identificadores enteros estrictos.
  # Los ids normalizados se escriben de vuelta en params para que todo el flujo use el mismo entero.
  # Devuelve nil si es válido o un Response 409 `cobro_invalido`.
  def self.preparar(params)
    error = lambda do |mensaje|
      Response.new.tap do |res|
        res.add_msg(mensaje)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        res.set_data({ codigo: CODIGO_VALIDACION, facturas: [] })
      end
    end

    detalles = params[:detalle_recibos]
    return error.call('detalle_recibos debe ser un arreglo de facturas.') unless detalles.is_a?(Array) && !detalles.empty?
    return error.call('Cada detalle del recibo debe ser un objeto.') unless detalles.all? { |d| d.respond_to?(:key?) && !d.is_a?(String) }
    return error.call('No se permite modificar un recibo existente: anule el recibo y cree uno nuevo.') if params[:id].present? || detalles.any? { |d| d[:id].present? }
    return error.call('La fecha del recibo la define el servidor: no envíe fecha_equivalente.') if params[:fecha_equivalente].present? || params['fecha_equivalente'].present?
    fecha_esperada = params[:fecha_esperada_fx] || params['fecha_esperada_fx']
    if fecha_esperada.present?
      begin
        Date.iso8601(fecha_esperada.to_s)
      rescue Date::Error
        return error.call('La fecha esperada del recibo FX no es válida.')
      end
    end

    # Campos que define el servidor: un recibo se crea siempre activo y del tipo recibo (17). Con estado=false el cobro movía balances
    # pero el recibo quedaba fuera de reportes y no se podía anular.
    return error.call('El recibo se crea siempre activo: no envíe estado distinto de true.') unless params[:estado].nil? || params[:estado] == true || params[:estado].to_s == 'true'
    return error.call("tipo_factura_id debe ser #{TIPO_RECIBO} (recibo de ingreso).") unless params[:tipo_factura_id].nil? || params[:tipo_factura_id].to_s == TIPO_RECIBO.to_s

    cliente_id = entero_estricto(params[:cliente_id])
    return error.call('cliente_id debe ser un entero válido.') if cliente_id.nil?

    ids = detalles.map { |d| entero_estricto(d[:cabecera_factura_id]) }
    return error.call('cabecera_factura_id debe ser un entero positivo en cada detalle.') if ids.any?(&:nil?)
    return error.call('No se puede cobrar la misma factura más de una vez en un recibo.') if ids.uniq.size != ids.size

    params[:cliente_id] = cliente_id
    params[:estado] = true
    params[:tipo_factura_id] = TIPO_RECIBO
    detalles.each_with_index { |d, i| d[:cabecera_factura_id] = ids[i] }
    nil
  end

  # Entero positivo: Integer o texto de solo dígitos sin ceros a la izquierda ni espacios. Todo lo demás (12.0, "12 ", "012", "12abc") es nil.
  def self.entero_estricto(valor)
    entero = valor.is_a?(Integer) ? valor : (valor.is_a?(String) && valor =~ /\A[1-9]\d*\z/ ? valor.to_i : nil)
    entero&.positive? ? entero : nil
  end

  def initialize(params, legado: false)
    @legado     = legado
    @params     = params
    @mensajes   = []
    @facturas   = []
    @codigo     = nil
  end

  def call
    detalles = Array(@params[:detalle_recibos]).select { |d| d.respond_to?(:key?) || d.is_a?(Hash) }
    return fallo(CODIGO_VALIDACION, 'El recibo debe tener al menos una factura.') if detalles.empty?
    return call_legado(detalles) if @legado

    unless fecha_calculo_valida?
      Rails.logger.warn('Cobro rechazado: la solicitud no trae fecha_calculo valida (contrato desactualizado).')
      return fallo(CODIGO_CONTRATO, 'La solicitud usa un contrato de cobro desactualizado. Actualice la aplicación.')
    end
    faltantes = detalles.each_with_index.flat_map { |d, i| campos_contrato_faltantes(d, i) }
    if faltantes.any?
      Rails.logger.warn("Cobro rechazado: contrato desactualizado (#{faltantes.join(', ')}).")
      return fallo(CODIGO_CONTRATO, 'La solicitud usa un contrato de cobro desactualizado. Actualice la aplicación.')
    end

    unless @fecha_calculo == Date.current
      return fallo(CODIGO_FECHA, "La fecha de cálculo de la mora (#{@fecha_calculo}) no coincide con la fecha del servidor (#{Date.current}). Verifique la fecha y la zona horaria del equipo, revise los montos y confirme nuevamente.", fecha_servidor: Date.current.iso8601)
    end

    # Los ids ya fueron normalizados a enteros únicos en CobroValidator.preparar.
    ids = detalles.map { |d| d[:cabecera_factura_id] }
    return fallo(CODIGO_VALIDACION, 'No se puede cobrar la misma factura más de una vez en un recibo.') if ids.uniq.size != ids.size

    facturas = CabeceraFactura.where(id: ids).index_by(&:id)
    cliente_id = @params[:cliente_id]

    items = detalles.map { |d| validar_detalle(d, facturas, cliente_id) }
    return resultado_error if @mensajes.any?

    validar_cabecera(items)
    return resultado_error if @mensajes.any?

    validar_mora_y_balance(items)
    return resultado_error if @mensajes.any?

    Response.new
  end

  private

  def call_legado(detalles)
    facturas = CabeceraFactura.where(id: detalles.map { |d| d[:cabecera_factura_id] }).index_by(&:id)
    items = detalles.map { |d| validar_detalle(d, facturas, @params[:cliente_id]) }
    return resultado_error if @mensajes.any?

    validar_cabecera(items)
    items.each do |i|
      balance = BigDecimal((i[:factura].balance || 0).to_s).round(2)
      @mensajes << "#{i[:etiqueta]}: el depósito (#{fmt(i[:deposito])}) es mayor que el balance pendiente (#{fmt(balance)})." if i[:deposito] > balance
    end
    return resultado_error if @mensajes.any?

    normalizar_mora_cero(detalles)
    Response.new
  end

  # Cliente anterior: sin mora el valor persistido es siempre 0 (nunca NULL ni -0).
  def normalizar_mora_cero(detalles)
    @params[:mora] = 0
    detalles.each { |d| d[:mora] = 0 }
  end

  def fecha_calculo_valida?
    @fecha_calculo = parse_fecha(@params[:fecha_calculo])
    !@fecha_calculo.nil?
  end

  def parse_fecha(valor)
    match = /\A(\d{4})-(\d{2})-(\d{2})\z/.match(valor.to_s)
    return nil unless match && Date.valid_date?(match[1].to_i, match[2].to_i, match[3].to_i)

    Date.new(match[1].to_i, match[2].to_i, match[3].to_i)
  end

  def campos_contrato_faltantes(detalle, indice)
    faltan = []
    faltan << 'modo_mora' unless MODOS_MORA.include?(detalle[:modo_mora].to_s)
    faltan << 'mora_aplicable' if blank?(detalle[:mora_aplicable])
    faltan << 'balance_esperado' if blank?(detalle[:balance_esperado])
    faltan << 'porcentaje_mora' if detalle[:modo_mora].to_s == 'automatica' && blank?(detalle[:porcentaje_mora])
    faltan.map { |campo| "detalle #{indice + 1}.#{campo}" }
  end

  def blank?(valor)
    valor.nil? || valor.to_s.strip.empty?
  end

  def monto(valor, etiqueta)
    decimal = DetalleRecibo.monto_decimal(valor)
    if decimal.nil?
      @mensajes << "#{etiqueta} debe ser un número válido."
      return nil
    end
    if decimal.negative?
      @mensajes << "#{etiqueta} no puede ser negativo."
      return nil
    end
    if decimal > MAX_MONTO
      @mensajes << "#{etiqueta} excede el máximo permitido."
      return nil
    end
    # Rechaza más de 2 decimales en lugar de redondear en silencio.
    original = BigDecimal(valor.to_s.delete(',').strip) rescue nil
    if original && original != decimal
      @mensajes << "#{etiqueta} no puede tener más de 2 decimales."
      return nil
    end
    decimal
  end

  def validar_detalle(detalle, facturas, cliente_id)
    factura = facturas[detalle[:cabecera_factura_id]]
    etiqueta = "Factura #{detalle[:cabecera_factura_id]}"

    if factura.nil?
      @mensajes << "#{etiqueta} no existe."
    else
      numero = factura.numero_comprobante.presence || factura.id
      etiqueta = "Factura #{numero}"
      @mensajes << "#{etiqueta} no pertenece al cliente del recibo." if factura.cliente_id != cliente_id
      @mensajes << "#{etiqueta} no es una factura de venta o pre-venta." unless %w[venta pre_venta].include?(factura.tipo)
      @mensajes << "#{etiqueta} ya no está disponible para recibir pagos." if !factura.estado || factura.pagada || !factura.disponible_para_recibo?
    end

    {
      factura: factura, detalle: detalle, etiqueta: etiqueta,
      deposito: monto(detalle[:deposito], "#{etiqueta}: el depósito"),
      mora: monto(@legado && blank?(detalle[:mora]) ? 0 : detalle[:mora], "#{etiqueta}: la mora"),
      mora_aplicable: @legado ? nil : monto(detalle[:mora_aplicable], "#{etiqueta}: la mora aplicable"),
      balance_esperado: @legado ? nil : monto(detalle[:balance_esperado], "#{etiqueta}: el balance esperado")
    }
  end

  def validar_cabecera(items)
    bruto = monto(@params[:bruto], 'El bruto del recibo')
    mora  = monto(@legado && blank?(@params[:mora]) ? 0 : @params[:mora], 'La mora del recibo')
    total = monto(@params[:total], 'El total del recibo')
    monto(@params[:devuelta] || 0, 'La devuelta del recibo')
    return if @mensajes.any?

    suma_deposito = items.sum(BigDecimal('0')) { |i| i[:deposito] }
    suma_mora     = items.sum(BigDecimal('0')) { |i| i[:mora] }
    @mensajes << "El bruto del recibo (#{fmt(bruto)}) no coincide con la suma de los depósitos (#{fmt(suma_deposito)})." if bruto != suma_deposito
    @mensajes << "La mora del recibo (#{fmt(mora)}) no coincide con la suma de las moras (#{fmt(suma_mora)})." if mora != suma_mora
    @mensajes << "El total del recibo (#{fmt(total)}) debe ser bruto + mora (#{fmt(suma_deposito + suma_mora)})." if total != suma_deposito + suma_mora
  end

  def validar_mora_y_balance(items)
    discrepancias = []
    balances      = []

    items.each do |i|
      factura = i[:factura]
      balance = BigDecimal((factura.balance || 0).to_s).round(2)
      info    = { cabecera_factura_id: factura.id, balance_servidor: fmt(balance), fecha_calculo: @fecha_calculo.iso8601 }

      if i[:balance_esperado] != balance
        balances << info.merge(balance_esperado: fmt(i[:balance_esperado]))
        next
      end

      @mensajes << "#{i[:etiqueta]}: el depósito (#{fmt(i[:deposito])}) es mayor que el balance pendiente (#{fmt(balance)})." if i[:deposito] > balance

      porcentaje = nil
      if i[:detalle][:modo_mora].to_s == 'automatica'
        porcentaje = DetalleRecibo.monto_decimal(i[:detalle][:porcentaje_mora])
        unless porcentaje && PORCENTAJES_PERMITIDOS.include?(porcentaje)
          @mensajes << "#{i[:etiqueta]}: el porcentaje de mora no es válido (permitidos: 0, 1, 1.5 y 2)."
          next
        end
        mora_servidor = calcular_mora(factura, balance, porcentaje)
        if mora_servidor != i[:mora_aplicable]
          discrepancias << info.merge(mora_servidor: fmt(mora_servidor), mora_enviada: fmt(i[:mora_aplicable]), porcentaje: porcentaje.to_s('F'))
          next
        end
      end

      validar_distribucion(i)
    end

    if balances.any?
      @facturas = balances
      @codigo   = CODIGO_BALANCE
      @mensajes << 'El balance de una o más facturas cambió. Revise los montos y confirme nuevamente.'
    elsif discrepancias.any?
      @facturas = discrepancias
      @codigo   = CODIGO_MORA
      @mensajes << 'La mora calculada por el servidor difiere de la enviada. Revise los montos y confirme nuevamente.'
    end
  end

  # Primero mora y luego capital: con capital la mora recibida es toda la mora aplicable; sin capital, parcial pero positiva.
  def validar_distribucion(i)
    if i[:deposito].positive?
      @mensajes << "#{i[:etiqueta]}: con depósito a capital se debe recibir toda la mora aplicable (#{fmt(i[:mora_aplicable])})." if i[:mora] != i[:mora_aplicable]
    else
      @mensajes << "#{i[:etiqueta]}: el pago debe incluir mora mayor a 0 cuando no hay depósito." unless i[:mora].positive?
      @mensajes << "#{i[:etiqueta]}: la mora recibida no puede superar la mora aplicable (#{fmt(i[:mora_aplicable])})." if i[:mora] > i[:mora_aplicable]
    end
  end

  def calcular_mora(factura, balance, porcentaje)
    pagos = DetalleRecibo.where(cabecera_factura_id: factura.id).includes(:recibos_ingreso).order(:id)
    MoraCalculator.call(
      balance: balance, fecha_vencimiento: factura.fecha_vencimiento, porcentaje: porcentaje,
      pagos: MoraCalculator.pagos_desde_detalles(pagos), fecha_calculo: @fecha_calculo
    ).mora
  end

  def fmt(valor)
    format('%.2f', valor || 0)
  end

  def fallo(codigo, mensaje, extra = {})
    @codigo = codigo
    @mensajes << mensaje
    @extra = extra
    resultado_error
  end

  def resultado_error
    res = Response.new
    res.add_msgs(@mensajes.uniq)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res.set_data({ codigo: @codigo || CODIGO_VALIDACION, facturas: @facturas }.merge(@extra || {}))
    res
  end
end
