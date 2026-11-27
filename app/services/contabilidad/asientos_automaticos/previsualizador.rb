require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Previsualizador
      TIPOS_VENTA = %w[
        factura_sin_comprobante factura_de_credito_fiscal factura_de_consumo venta_contado venta_credito
      ].freeze
      TIPOS_COMPRA = %w[
        compra comprobante_compras registro_unico_ingreso gastos_menores regimenes_especiales
        gubernamental comprobante_de_exportaciones comprobante_pagos_al_exterior
      ].freeze

      def initialize(generador: Generador.new)
        @generador = generador
      end

      def previsualizar(plantilla:, factura:)
        evento_key = evento_key_para!(factura)
        unless plantilla.key == evento_key
          raise ReglaIncompletaError, ["La plantilla #{plantilla.key} no corresponde al evento #{evento_key} de la factura."]
        end

        fecha = factura.fecha_equivalente&.to_date
        raise ReglaIncompletaError, ['La factura no tiene una fecha equivalente persistida válida.'] unless fecha
        factor_conversion = factor_conversion_para!(factura, evento_key, fecha)

        tercero = evento_key == 'factura_venta' ? factura.cliente : factura.suplidor
        unless tercero&.persisted?
          raise ReglaIncompletaError, [evento_key == 'factura_venta' ? 'La factura de venta debe tener un cliente persistido.' : 'La factura de compra debe tener un suplidor persistido.']
        end

        detalles = factura.detalle_facturas.includes(:articulo).to_a
        validar_importes_persistidos!(factura, detalles)
        detalles_por_id = detalles.index_by { |detalle| detalle.id.to_s }
        periodo = estado_periodo(fecha)
        propuesta = @generador.proponer(
          plantilla: plantilla,
          fecha: fecha,
          evento_key: evento_key,
          origen_type: 'CabeceraFactura',
          origen_id: factura.id,
          revision: 1,
          conversion_factor: factor_conversion,
          importes: {
            total: factura.total_factura,
            itbis: factura.itbis,
            descuento_valor: factura.descuento
          },
          contexto: { tercero: tercero, entidad: tercero, detalles: detalles },
          previsualizacion: true
        )

        bloqueos = []
        unless plantilla.estado && plantilla.publicada_at.present?
          bloqueos << 'La plantilla está en borrador o inactiva; debe publicarse antes de contabilizar.'
        end
        bloqueos << periodo[:mensaje] unless periodo[:abierto]
        bloqueo = bloqueos.any? ? bloqueos.join(' ') : nil
        {
          plantilla: {
            id: plantilla.id,
            key: plantilla.key,
            version: plantilla.version,
            estado: plantilla.estado,
            publicada_at: plantilla.publicada_at
          },
          documento: {
            id: factura.id,
            tipo: factura.tipo,
            tipo_factura: factura.tipo_factura.key,
            fecha_equivalente: fecha,
            total: decimal(factura.total_factura),
            itbis: decimal(factura.itbis),
            descuento: decimal(factura.descuento),
            tercero: { type: tercero.class.base_class.name, id: tercero.id, nombre: nombre_tercero(tercero) }
          },
          conversion: {
            moneda_funcional_factor: decimal(factor_conversion),
            divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
            tasa_cambio_id: factura.tasa_cambio_id,
            tasa_fecha_aplicada: factura.tasa_fecha_aplicada
          },
          periodo: periodo.except(:mensaje),
          puede_contabilizar: bloqueo.nil?,
          bloqueo: bloqueo,
          lineas: propuesta[:lineas].map { |linea| serializar_linea(linea, detalles_por_id) },
          total_debito: decimal(propuesta[:total_debito]),
          total_credito: decimal(propuesta[:total_credito])
        }
      end

      def evento_key_para!(factura)
        unless factura.is_a?(CabeceraFactura) && factura.persisted? && factura.id.present?
          raise ReglaIncompletaError, ['La previsualización requiere una factura persistida.']
        end
        unless factura.estado && !factura.is_nota
          raise ReglaIncompletaError, ['Solo se pueden previsualizar facturas activas que no sean notas.']
        end
        tipo = factura.tipo.to_s.downcase
        tipo_key = factura.tipo_factura&.key.to_s
        if tipo == 'venta' && TIPOS_VENTA.include?(tipo_key)
          'factura_venta'
        elsif tipo == 'compra' && TIPOS_COMPRA.include?(tipo_key)
          if factura.condicion.to_s.casecmp('Crédito').zero?
            return factura.divisa&.is_principal == true ? 'factura_compra' : 'factura_compra_credito_extranjera'
          end
          return 'factura_compra_contado_efectivo' if compra_contado_efectivo?(factura)

          raise ReglaIncompletaError, ['La previsualización de compras solo está disponible para crédito local, crédito extranjero o contado local pagado íntegramente en efectivo.']
        else
          raise ReglaIncompletaError, ['El documento no corresponde a una factura de venta o compra contabilizable. Cotizaciones, pre-facturas, notas y devoluciones requieren su propio flujo.']
        end
      end

      def compra_contado_efectivo?(factura)
        factura.condicion.to_s.casecmp('Contado').zero? &&
          factura.divisa&.is_principal == true &&
          MetodoDePago.contado_en_efectivo_completo?(factura.metodos_de_pago.reload, factura.total_factura)
      end

      def factor_conversion_para!(factura, evento_key, fecha)
        return BigDecimal('1') unless evento_key.start_with?('factura_compra')

        divisa = factura.divisa
        raise ReglaIncompletaError, ['La compra no conserva una divisa histórica activa.'] unless divisa&.estado

        if evento_key == 'factura_compra_credito_extranjera'
          unless factura.condicion.to_s.casecmp('Crédito').zero? && !divisa.is_principal
            raise ReglaIncompletaError, ['La regla extranjera solo aplica a compras a crédito en una divisa no principal.']
          end

          tasa = decimal_tasa!(factura.tasa_aplicada)
          unless factura.tasa_cambio_id.present? && factura.tasa_fecha_aplicada&.to_date == fecha && factura.divisa_codigo_snapshot.present?
            raise ReglaIncompletaError, ['La compra extranjera no conserva su divisa, fecha y tasa histórica completas.']
          end
          tasa
        else
          unless divisa.is_principal && factura.tasa_aplicada.to_d == BigDecimal('1')
            raise ReglaIncompletaError, ['La compra local debe conservar moneda principal y tasa histórica igual a 1.']
          end
          BigDecimal('1')
        end
      end

      def decimal_tasa!(value)
        tasa = BigDecimal(value.to_s)
        raise ReglaIncompletaError, ['La tasa histórica de la compra extranjera debe ser finita y mayor que cero.'] unless tasa.finite? && tasa.positive?

        tasa
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['La compra extranjera no conserva una tasa histórica válida.']
      end

      private

      def validar_importes_persistidos!(factura, detalles)
        atributos = factura.attributes.merge(
          detalle_facturas: detalles.map(&:attributes)
        )
        resultado = CabeceraFactura.send(:validar_consistencia_importes, atributos)
        return if resultado.status_valid

        raise ReglaIncompletaError, resultado.get_msgs
      end

      def estado_periodo(fecha)
        periodos = PeriodoFiscal.where(estado: true, is_open: true)
          .where('fecha_inicio <= ? AND fecha_cierre >= ?', fecha, fecha).to_a

        return { id: nil, estado: 'sin_periodo_abierto', abierto: false, mensaje: 'No hay un período fiscal abierto para la fecha de la factura.' } if periodos.empty?
        return { id: nil, estado: 'periodos_ambiguos', abierto: false, mensaje: 'Hay más de un período fiscal abierto para la fecha de la factura.' } if periodos.length > 1

        periodo = periodos.first
        detalle = periodo.detalle_periodo_fiscal
        mes = Mes::Label.byNumber(fecha.month)
        abierto = periodo.fecha_inicio.year == fecha.year && detalle && detalle[mes] == true
        {
          id: periodo.id,
          fecha_inicio: periodo.fecha_inicio,
          fecha_cierre: periodo.fecha_cierre,
          mes: mes.to_s,
          estado: abierto ? 'abierto' : 'mes_cerrado',
          abierto: !!abierto,
          mensaje: abierto ? nil : "El mes #{mes} está cerrado para la fecha de la factura."
        }
      end

      def serializar_linea(linea, detalles_por_id)
        cuenta = CuentaContable.find(linea[:cuenta_contable_auxiliar_id])
        detalle = detalles_por_id[linea[:origen_detalle_id].to_s] if linea[:origen_detalle_id].present?
        {
          orden: linea[:orden],
          concepto: linea[:concepto],
          lado: linea[:valor_debito].present? ? 'debito' : 'credito',
          cuenta_contable_id: cuenta.id,
          codigo: cuenta.codigo,
          descripcion: cuenta.descripcion,
          valor_debito: decimal(linea[:valor_debito]),
          valor_credito: decimal(linea[:valor_credito]),
          cuenta_comun: linea[:cuenta_comun],
          tercero_type: linea[:tercero_type],
          tercero_id: linea[:tercero_id],
          entidad_type: linea[:entidad_type],
          entidad_id: linea[:entidad_id],
          origen_detalle_type: linea[:origen_detalle_type],
          origen_detalle_id: linea[:origen_detalle_id],
          origen_detalle: detalle && {
            id: detalle.id,
            articulo_id: detalle.articulo_id,
            articulo: detalle.articulo.nombre,
            cantidad: decimal(detalle.cantidad),
            total: decimal(detalle.total),
            devuelto: !!detalle.is_devuelto,
            defectuoso: !!detalle.is_defectuoso
          }
        }
      end

      def decimal(value)
        value.nil? ? nil : BigDecimal(value.to_s).to_s('F')
      end

      def nombre_tercero(tercero)
        tercero.respond_to?(:nombre_completo) ? tercero.nombre_completo : tercero.nombre
      end
    end
  end
end
