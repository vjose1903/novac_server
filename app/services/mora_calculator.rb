require 'bigdecimal'
require 'bigdecimal/util'
require 'json'

# Cálculo autoritativo de mora (paridad con novac-system/.../utils/mora-calculo.ts; ambos consumen los mismos
# vectores: test/fixtures/files/mora_vectores.json).
#
# Reglas:
#  - mora = balance * pct/100 * días_retraso / días_del_mes_de_la_fecha_de_cálculo (pct mensual).
#  - fecha_base = max(vencimiento, fecha del último abono a capital POSTERIOR al vencimiento).
#  - Los pagos solo-mora no reinician la base: se restan en dinero (mínimo 0) los posteriores al último abono a
#    capital que ocurrieron desde la fecha base.
#  - Sin mora: vencimiento nulo/inválido, balance <= 0, pct <= 0, usa_mora=false, fecha_cálculo <= fecha_base.
#  - Redondeo half-up a 2 decimales solo al final. Todo con BigDecimal.
#
# Valores no finitos (NaN/Infinity) o no numéricos se tratan como 0; fecha_calculo explícita inválida => sin mora.
#
# Desempate de pagos con la misma fecha: por id del RECIBO (igual que el FE, cuyo serializer expone el id del recibo en
# cada pago); pagos_desde_detalles ya lo toma de recibos_ingreso_id.
#
# Los pagos se pasan como hashes/objetos con fecha_equivalente, deposito, mora e id (desempate determinista).
# Para registros persistidos usar MoraCalculator.pagos_desde_detalles(detalle_recibos).
class MoraCalculator
  Result = Struct.new(:mora, :fecha_base, :dias_retraso, :dias_mes, :mora_generada, :abonos_a_mora, keyword_init: true) do
    def con_mora?
      mora.positive?
    end
  end

  DIV_PRECISION = 30

  def self.call(**args)
    new(**args).call
  end

  # Convierte detalle_recibos persistidos (con su recibo) al formato de pagos del calculador; el id de desempate es el del recibo.
  def self.pagos_desde_detalles(detalles)
    detalles.map do |detalle|
      { id: detalle.recibos_ingreso_id, fecha_equivalente: detalle.recibos_ingreso&.fecha_equivalente, deposito: detalle.deposito, mora: detalle.mora }
    end
  end

  def initialize(balance:, fecha_vencimiento:, porcentaje:, pagos: nil, usa_mora: true, fecha_calculo: nil)
    @balance = to_decimal(balance)
    @vencimiento = to_date(fecha_vencimiento)
    @porcentaje = to_decimal(porcentaje)
    @pagos = normalizar_pagos(pagos)
    @usa_mora = usa_mora != false
    # Ausente => hoy; presente pero inválida => resultado controlado sin mora (no se cae a "hoy").
    @fecha_calculo = fecha_calculo.nil? ? Date.current : to_date(fecha_calculo)
  end

  def call
    dias_mes = @fecha_calculo ? Date.new(@fecha_calculo.year, @fecha_calculo.month, -1).day : 0
    base = fecha_base
    cero = BigDecimal('0')
    resultado = Result.new(mora: cero, fecha_base: base, dias_retraso: 0, dias_mes: dias_mes, mora_generada: cero, abonos_a_mora: cero)
    return resultado if base.nil? || @fecha_calculo.nil?

    abonos = abonos_a_mora(base)
    resultado.abonos_a_mora = redondear(abonos)
    dias = (@fecha_calculo - base).to_i
    resultado.dias_retraso = [dias, 0].max
    return resultado if !@usa_mora || dias <= 0 || @balance <= 0 || @porcentaje <= 0

    generada = (@balance * @porcentaje * dias).div(BigDecimal(100 * dias_mes), DIV_PRECISION)
    resultado.mora_generada = redondear(generada)
    resultado.mora = redondear([generada - abonos, cero].max)
    resultado
  end

  private

  def fecha_base
    return nil if @vencimiento.nil?

    ultimo_capital = @pagos.select { |pago| pago[:deposito].positive? && pago[:dia] > @vencimiento }.last
    ultimo_capital ? ultimo_capital[:dia] : @vencimiento
  end

  def abonos_a_mora(base)
    indice_capital = @pagos.rindex { |pago| pago[:deposito].positive? } || -1
    @pagos[(indice_capital + 1)..].select { |pago| pago[:dia] >= base && pago[:mora].positive? }
                                  .sum(BigDecimal('0')) { |pago| pago[:mora] }
  end

  # Orden determinista por (fecha, id, posición original); no muta la entrada.
  def normalizar_pagos(pagos)
    lista = Array(pagos).each_with_index.filter_map do |pago, orden|
      dia = to_date(valor(pago, :fecha_equivalente))
      next if dia.nil?

      id = valor(pago, :id).to_s =~ /\A\d+\z/ ? valor(pago, :id).to_i : 0
      { dia: dia, id: id, orden: orden, deposito: to_decimal(valor(pago, :deposito)), mora: to_decimal(valor(pago, :mora)) }
    end
    lista.sort_by { |pago| [pago[:dia], pago[:id], pago[:orden]] }
  end

  def valor(pago, clave)
    return nil if pago.nil?
    return pago[clave] || pago[clave.to_s] if pago.respond_to?(:key?) || pago.is_a?(Hash)

    pago.respond_to?(clave) ? pago.public_send(clave) : nil
  end

  def to_decimal(value)
    return BigDecimal('0') if value.nil? || value.to_s.strip.empty?

    decimal = value.is_a?(BigDecimal) ? value : BigDecimal(value.to_s.delete(',').strip)
    decimal.finite? ? decimal : BigDecimal('0')
  rescue ArgumentError, TypeError
    BigDecimal('0')
  end

  # Fecha calendario: strings por sus primeros 10 caracteres (como las emite el servidor); Date/Time en la zona de la app.
  def to_date(value)
    case value
    when nil then nil
    when Date, DateTime then value.is_a?(DateTime) ? value.in_time_zone.to_date : value
    when Time, ActiveSupport::TimeWithZone then value.in_time_zone.to_date
    when String
      match = /\A(\d{4})-(\d{2})-(\d{2})(?:\z|[T\s])/.match(value.strip)
      return nil unless match

      anio = match[1].to_i
      return nil if anio < 1900

      Date.valid_date?(anio, match[2].to_i, match[3].to_i) ? Date.new(anio, match[2].to_i, match[3].to_i) : nil
    end
  end

  def redondear(valor)
    valor.round(2, BigDecimal::ROUND_HALF_UP)
  end
end
