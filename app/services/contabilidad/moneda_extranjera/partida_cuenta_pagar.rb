require 'bigdecimal'

module Contabilidad
  module MonedaExtranjera
    class PartidaCuentaPagar
      class Error < StandardError; end

      def registrar_factura!(factura:)
        validar_factura!(factura)
        detalle_gl = detalle_gl_cxp!(factura)
        clave = "factura_cxp_fx:#{factura.id}:factura:1"
        existente = PartidaCuentaPagarDivisa.find_by(idempotency_key: clave)
        return validar_reintento!(existente, factura, detalle_gl) if existente

        partida = PartidaCuentaPagarDivisa.create!(
          cabecera_factura: factura,
          suplidor: factura.suplidor,
          divisa: factura.divisa,
          tasa_cambio: factura.tasa_cambio,
          detalle_asiento_contable: detalle_gl,
          evento: 'factura',
          lado: 'credito',
          fuente_tasa: 'tasa_cambio_por_fecha',
          divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
          idempotency_key: clave,
          revision: 1,
          fecha_operacion: factura.fecha_equivalente.to_date,
          fecha_tasa: factura.tasa_fecha_aplicada,
          importe_divisa: decimal(factura.total_factura, 6),
          tasa_aplicada: decimal(factura.tasa_aplicada, 10),
          importe_funcional: decimal(detalle_gl.valor_credito, 6)
        )
        partida
      rescue ActiveRecord::RecordNotUnique
        existente = PartidaCuentaPagarDivisa.find_by(idempotency_key: clave)
        return validar_reintento!(existente, factura, detalle_gl) if existente

        raise Error, 'La partida inicial de CxP FX entró en conflicto con otra escritura.'
      rescue ActiveRecord::RecordInvalid => error
        raise Error, error.record.errors.full_messages.join(' ')
    end

    private

    def validar_factura!(factura)
      raise Error, 'La partida inicial CxP FX solo admite compras extranjeras a crédito.' unless
        factura&.tipo.to_s.casecmp('compra').zero? && factura.condicion.to_s.casecmp('crédito').zero? &&
          factura.suplidor_id.present? && factura.divisa_id.present? && factura.tasa_cambio_id.present? &&
          factura.divisa&.is_principal == false

      raise Error, 'La compra extranjera no conserva divisa, código, fecha o tasa histórica válidos.' unless
        factura.divisa_codigo_snapshot.present? && factura.fecha_equivalente.present? &&
          factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente.to_date &&
          decimal(factura.tasa_aplicada, 10).positive? && decimal(factura.total_factura, 6).positive?

    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, 'La compra extranjera no conserva una tasa o importe válido.'
    end

    def detalle_gl_cxp!(factura)
      detalles = DetalleAsientoContable.joins(cabeza_asiento_contable: :contabilizacion_automatica)
        .where(contabilizaciones_automaticas: {
          evento_key: 'factura_compra_credito_extranjera', origen_type: 'CabeceraFactura',
          origen_id: factura.id, estado: 'procesada'
        })
        .where(rol_contable: 'cuenta_por_pagar', tercero_type: 'Suplidor', tercero_id: factura.suplidor_id)
        .where(origen_type: 'CabeceraFactura', origen_id: factura.id)
        .limit(2).to_a
      raise Error, 'La compra extranjera debe tener exactamente una línea GL procesada de CxP vinculada al suplidor.' unless detalles.one?

      detalle = detalles.first
      credito = decimal(detalle.valor_credito, 6)
      debito = decimal(detalle.valor_debito || 0, 6)
      esperado = (decimal(factura.total_factura, 6) * decimal(factura.tasa_aplicada, 10)).round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'La línea GL de CxP debe ser un crédito igual al total funcional convertido de la compra.' unless
        credito.positive? && debito.zero? && credito == esperado
      raise Error, 'La línea GL de CxP no conserva una cuenta auxiliar activa.' unless detalle.cuenta_contable_auxiliar&.estado

      detalle
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, 'La línea GL de CxP de la compra extranjera contiene importes inválidos.'
    end

    def validar_reintento!(partida, factura, detalle_gl)
      raise Error, 'La clave idempotente existe sin una partida CxP FX legible.' unless partida

      esperado = {
        cabecera_factura_id: factura.id,
        suplidor_id: factura.suplidor_id,
        divisa_id: factura.divisa_id,
        tasa_cambio_id: factura.tasa_cambio_id,
        detalle_asiento_contable_id: detalle_gl.id,
        evento: 'factura',
        lado: 'credito',
        fuente_tasa: 'tasa_cambio_por_fecha',
        divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
        idempotency_key: "factura_cxp_fx:#{factura.id}:factura:1",
        revision: 1,
        fecha_operacion: factura.fecha_equivalente.to_date,
        fecha_tasa: factura.tasa_fecha_aplicada.to_date
      }
      identidad_coincide = esperado.all? do |campo, valor|
        actual = partida.public_send(campo)
        %i[fecha_operacion fecha_tasa].include?(campo) ? actual&.to_date == valor : actual.to_s == valor.to_s
      end
      importes_coinciden = {
        importe_divisa: factura.total_factura,
        tasa_aplicada: factura.tasa_aplicada,
        importe_funcional: detalle_gl.valor_credito
      }.all? do |campo, valor|
        escala = campo == :tasa_aplicada ? 10 : 6
        decimal(partida.public_send(campo), escala) == decimal(valor, escala)
      end
      raise Error, 'La clave idempotente de CxP FX ya existe con datos distintos.' unless identidad_coincide && importes_coinciden

      partida
    end

    def decimal(value, scale)
      raise ArgumentError if value.blank?

      BigDecimal(value.to_s).round(scale, BigDecimal::ROUND_HALF_UP)
    end
  end
end
end
