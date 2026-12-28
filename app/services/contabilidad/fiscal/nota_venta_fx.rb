require 'bigdecimal'

module Contabilidad
  module Fiscal
    # Contrato congelado para E34. Los importes fiscales principales son DOP;
    # OtraMoneda conserva los importes del documento y la tasa de su factura.
    class NotaVentaFx
      class Error < StandardError; end

      def validar!(nota)
        aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, :detalles_facturas_notas).to_a
        debito = nota.tipo_factura_id.to_i == TiposNotasId.debito_electronica.to_i
        unless (nota.tipo_factura_id.to_i == TiposNotasId.credito_electronica.to_i || debito) && aplicaciones.one? &&
            aplicaciones.first.detalles_facturas_notas.size == 1
          raise Error, 'La nota fiscal FX requiere una factura y una línea de crédito electrónica.'
        end

        factura = aplicaciones.first.cabecera_factura
        detalle = aplicaciones.first.detalles_facturas_notas.first
        origen = detalle.detalle_factura
        codigo = factura&.divisa_codigo_snapshot.to_s.upcase
        unless factura && origen&.cabecera_factura_id == factura.id && detalle.articulo_id == origen.articulo_id &&
            factura.divisa_funcional_codigo_snapshot.to_s.upcase == 'DOP' && codigo.match?(/\A[A-Z]{3}\z/) && codigo != 'DOP' &&
            factura.tasa_fecha_aplicada.present? && factura.fecha_equivalente.present? &&
            factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente&.to_date
          raise Error, 'La nota fiscal FX requiere moneda DOP funcional y una factura con tasa histórica verificable.'
        end

        tasa = decimal!(factura.tasa_aplicada, 'tasa')
        if debito
          config = ReservaNotaCreditoElectronicaLocal.find_by(nota_id: nota.id)&.configuracion_reconocimiento_nota_credito ||
            ConfiguracionReconocimientoNotaCredito.vigente(nota.fecha_equivalente.to_date, alcance: 'debito_fx')
          unless config&.alcance == 'debito_fx' && config.representacion_fiscal == 'una_unidad_ajuste' &&
              config.tasa == 'historica_factura' && config.evidencia_autorizacion_fiscal.present? &&
              detalle.cantidad_en_unidades.present? && detalle.cantidad_en_unidades.to_d.zero?
            raise Error, 'La representación fiscal del débito FX requiere autorización y cantidad física cero.'
          end
        end
        cantidad = debito ? BigDecimal('1') : decimal!(detalle.cantidad, 'cantidad')
        total = decimal!(detalle.total, 'total')
        itbis = decimal!(detalle.itbis_real || detalle.itbis || 0, 'ITBIS')
        descuento = decimal!(detalle.descuento_real || detalle.descuento || 0, 'descuento')
        unless tasa.positive? && tasa <= BigDecimal('999.9999') && tasa == tasa.round(4) &&
            cantidad.positive? && cantidad == cantidad.round(2) && total.positive? && itbis >= 0 && descuento >= 0 &&
            [total, itbis, descuento].all? { |v| v == v.round(2) } &&
            nota.total.to_d.abs == total && aplicaciones.first.total.to_d.abs == total && nota.itbis.to_d.abs == itbis
          raise Error, 'Los importes, cantidad o tasa de la nota FX no son representables en el comprobante fiscal.'
        end

        base = total - itbis + descuento
        precio = (base / cantidad).round(4, BigDecimal::ROUND_HALF_UP)
        precio_dop = (precio * tasa).round(4, BigDecimal::ROUND_HALF_UP)
        descuento_dop = dinero(descuento * tasa)
        base_dop = dinero(precio_dop * cantidad - descuento_dop)
        itbis_dop = dinero(itbis * tasa)
        total_dop = base_dop + itbis_dop
        gravado = origen.calcular_itbis_snapshot
        raise Error, 'La línea de factura no conserva su tratamiento histórico de ITBIS.' if gravado.nil?
        impuesto_esperado = gravado ? dinero(base_dop * BigDecimal('0.18')) : BigDecimal('0')
        impuesto_divisa_esperado = gravado ? dinero((total - itbis) * BigDecimal('0.18')) : BigDecimal('0')
        unless base.positive? && dinero(precio * cantidad - descuento) == total - itbis && base_dop.positive? &&
            itbis == impuesto_divisa_esperado &&
            itbis_dop == impuesto_esperado && total_dop == dinero(total * tasa) &&
            (gravado || itbis.zero?)
          raise Error, 'El redondeo o ITBIS de la nota FX no concilia con los importes fiscales en DOP.'
        end

        {
          version: 1, codigo: codigo, tasa: tasa.to_s('F'), fecha_tasa: factura.tasa_fecha_aplicada.to_date.iso8601,
          cantidad: cantidad.to_s('F'), gravado: !!gravado,
          precio_divisa: precio.round(4, BigDecimal::ROUND_HALF_UP).to_s('F'),
          descuento_divisa: descuento.to_s('F'), base_divisa: (total - itbis).to_s('F'),
          itbis_divisa: itbis.to_s('F'), total_divisa: total.to_s('F'),
          precio_dop: precio_dop.to_s('F'), descuento_dop: descuento_dop.to_s('F'),
          base_dop: base_dop.to_s('F'), itbis_dop: itbis_dop.to_s('F'), total_dop: total_dop.to_s('F')
        }
      end

      private

      def decimal!(valor, nombre)
        numero = BigDecimal(valor.to_s)
        raise Error, "El #{nombre} fiscal no es válido." unless numero.finite?
        numero
      rescue ArgumentError, TypeError
        raise Error, "El #{nombre} fiscal no es válido."
      end

      def dinero(valor)
        valor.round(2, BigDecimal::ROUND_HALF_UP)
      end
    end
  end
end
