require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Generador
      def initialize(cuenta_resolver: CuentaResolver.new)
        @cuenta_resolver = cuenta_resolver
        @importe_resolver = ImporteResolver.new
      end

      def proponer_vigente(key:, fecha:, **args)
        plantillas = PlantillaAsientoAutomatico.vigente(key, fecha).to_a
        raise ReglaIncompletaError, ['No hay una plantilla activa vigente para el evento.'] if plantillas.empty?
        if plantillas.length > 1
          raise ReglaIncompletaError, ['Hay más de una versión activa de la plantilla para la fecha del evento.']
        end

        proponer(plantilla: plantillas.first, fecha: fecha, **args)
      end

      # Devuelve una propuesta ordenada; no crea ni publica el asiento.
      # `contexto` admite :entidad y metadatos de tercero/documento para trazabilidad futura.
      def proponer(plantilla:, fecha:, evento_key:, origen_type:, origen_id:, revision:, importes:, contexto: {}, conversion_factor: BigDecimal('1'), previsualizacion: false)
        fecha = fecha.to_date
        conversion_factor = validar_factor_conversion!(conversion_factor)
        unless (previsualizacion || plantilla&.estado) && fecha >= plantilla.vigente_desde && (!plantilla.vigente_hasta || fecha <= plantilla.vigente_hasta)
          raise ReglaIncompletaError, ['No existe una plantilla activa vigente para la fecha del evento.']
        end
        plantilla.validar_completa!
        validar_identidad_evento!(evento_key, origen_type, origen_id, revision)

        lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a.sort_by(&:orden)
        lineas.each do |linea|
          unless LineaPlantillaAsientoAutomatico::AMBITOS_VALIDOS.include?(ambito(linea))
            raise ReglaIncompletaError, ["La línea #{value(linea, :orden)} tiene un ámbito desconocido."]
          end
        end
        requiere_detalles = lineas.any? { |linea| ambito(linea) == 'detalle' }
        es_factura = origen_type.to_s == 'CabeceraFactura'
        detalles_contexto = if requiere_detalles || es_factura
          detalles_persistidos = validar_detalles_persistidos!(contexto, origen_type, origen_id)
          elegibles = detalles_persistidos.select { |detalle| detalle_contabilizable?(detalle) }
          if elegibles.empty?
            raise ReglaIncompletaError, ['La factura solo contiene líneas devueltas no defectuosas; el reverso debe registrarse mediante su flujo de nota de crédito.']
          end
          elegibles
        end
        propuesta_lineas = lineas.flat_map do |linea|
          if ambito(linea) == 'detalle'
            detalles_contexto.map do |detalle|
              articulo = detalle.articulo
              monto = resolver_importe!(linea, importes, detalle, conversion_factor)
              next if omitir_linea?(linea, monto)

              contexto_linea = contexto.merge(entidad: articulo, origen_detalle: detalle)
              crear_linea_propuesta(linea, monto, contexto_linea, origen_type, origen_id)
            end.compact
          else
            monto = resolver_importe!(linea, importes, nil, conversion_factor)
            next [] if omitir_linea?(linea, monto)

            [crear_linea_propuesta(linea, monto, contexto, origen_type, origen_id)]
          end
        end

        raise ReglaIncompletaError, ['La expansión de reglas no produjo líneas de asiento.'] if propuesta_lineas.empty?
        propuesta_lineas.each_with_index { |linea, indice| linea[:orden] = indice + 1 }

        debitos = propuesta_lineas.sum { |linea| linea[:valor_debito] || BigDecimal('0') }
        creditos = propuesta_lineas.sum { |linea| linea[:valor_credito] || BigDecimal('0') }
        raise AsientoDesbalanceadoError, "La propuesta no está balanceada (débito #{debitos.to_s('F')}, crédito #{creditos.to_s('F')})." unless debitos == creditos

        propuesta = {
          evento_key: evento_key,
          origen_type: origen_type,
          origen_id: origen_id,
          revision: Integer(revision),
          plantilla_key: plantilla.key,
          plantilla_version: plantilla.version,
          fecha: fecha,
          total_debito: debitos,
          total_credito: creditos,
          lineas: propuesta_lineas
        }
        unless previsualizacion
          propuesta[:idempotency_key] = IdentidadEvento.clave(evento_key: evento_key, origen_type: origen_type, origen_id: origen_id, revision: revision)
          propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        end
        propuesta
      end

      private

      def validar_identidad_evento!(evento_key, origen_type, origen_id, revision)
        raise ArgumentError, 'evento_key es obligatorio.' if evento_key.blank?
        raise ArgumentError, 'origen_type y origen_id son obligatorios para la idempotencia.' if origen_type.blank? || origen_id.blank?
        IdentidadEvento.revision_entero!(revision)
      end

      def ambito(linea)
        value(linea, :ambito).presence || 'documento'
      end

      def resolver_importe!(linea, importes, detalle = nil, conversion_factor = BigDecimal('1'))
        monto = @importe_resolver.resolver(
          key: value(linea, :importe_key), importes: importes, orden: value(linea, :orden), detalle: detalle,
          omitir_si_cero: value(linea, :omitir_si_cero) == true
        ) * conversion_factor
        if monto.zero? && value(linea, :omitir_si_cero) == true
          return BigDecimal('0')
        end
        raise ReglaIncompletaError, ["El importe de la línea #{value(linea, :orden)} debe ser mayor que cero."] unless monto.positive?

        monto
      end

      def validar_factor_conversion!(factor)
        decimal = BigDecimal(factor.to_s)
        unless decimal.finite? && decimal.positive?
          raise ReglaIncompletaError, ['El factor histórico de conversión a moneda funcional debe ser finito y mayor que cero.']
        end
        decimal
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ['El factor histórico de conversión a moneda funcional no es válido.']
      end

      def omitir_linea?(linea, monto)
        monto.zero? && value(linea, :omitir_si_cero) == true
      end

      def validar_detalles_persistidos!(contexto, origen_type, origen_id)
        unless origen_type.to_s == 'CabeceraFactura'
          raise ReglaIncompletaError, ['Las reglas por detalle requieren que el origen sea una factura persistida.']
        end

        factura = CabeceraFactura.find_by(id: origen_id)
        raise ReglaIncompletaError, ['La factura de origen no existe o no está persistida.'] unless factura&.persisted?

        detalles_persistidos = factura.detalle_facturas.includes(:articulo).to_a
        raise ReglaIncompletaError, ['La factura de origen no tiene detalles persistidos.'] if detalles_persistidos.empty?

        if contexto_detalles_proporcionado?(contexto)
          detalles = Array(value(contexto, :detalles))
          detalles.each do |detalle|
            unless detalle.is_a?(DetalleFactura) && detalle.persisted? && detalle.id.present? && !detalle.has_changes_to_save?
              raise ReglaIncompletaError, ['Las reglas por detalle requieren detalles de factura persistidos en el servidor.']
            end
            if detalle.cabecera_factura_id.to_s != origen_id.to_s
              raise ReglaIncompletaError, "El detalle #{detalle.id} no pertenece a la factura de origen #{origen_id}."
            end
          end

          ids_provistos = detalles.map { |detalle| detalle.id.to_s }
          if ids_provistos.uniq.length != ids_provistos.length
            raise ReglaIncompletaError, ['La lista de detalles de factura contiene IDs duplicados.']
          end

          ids_persistidos = detalles_persistidos.map { |detalle| detalle.id.to_s }
          unless ids_provistos.sort == ids_persistidos.sort
            raise ReglaIncompletaError, ['La lista de detalles debe incluir exactamente todos los detalles actuales de la factura.']
          end
        end

        detalles_persistidos.each do |detalle|
          unless detalle.cabecera_factura_id.to_s == factura.id.to_s && detalle.persisted? && !detalle.has_changes_to_save?
            raise ReglaIncompletaError, ["El detalle #{detalle.id} no pertenece a la factura persistida de origen."]
          end

          articulo = detalle.articulo
          unless articulo.is_a?(Articulo) && articulo.persisted? && articulo.id.present? && !articulo.has_changes_to_save?
            raise ReglaIncompletaError, ["El detalle #{detalle.id} no tiene un artículo persistido válido."]
          end
        end
        detalles_persistidos
      end

      def contexto_detalles_proporcionado?(contexto)
        (contexto.is_a?(Hash) || contexto.respond_to?(:key?)) &&
          (contexto.key?(:detalles) || contexto.key?('detalles'))
      end

      def detalle_contabilizable?(detalle)
        !(value(detalle, :is_devuelto) == true && value(detalle, :is_defectuoso) != true)
      end

      def crear_linea_propuesta(linea, monto, contexto_linea, origen_type, origen_id)
        resultado = @cuenta_resolver.resolver(linea, contexto_linea)
        cuenta = resultado.fetch(:cuenta)
        registro_entidad = resultado[:entidad_cuenta]
        tercero = value(contexto_linea, :tercero) || {}
        origen_detalle = value(contexto_linea, :origen_detalle) || {}
        entidad = value(contexto_linea, :entidad)
        tercero_type, tercero_id = identity(tercero)
        origen_detalle_type, origen_detalle_id = identity(origen_detalle)
        entidad_type, entidad_id = identity(entidad)
        {
          orden: value(linea, :orden),
          concepto: value(linea, :concepto),
          cuenta_contable_auxiliar_id: cuenta.id,
          cuenta_contable_control_id: cuenta.cuenta_control_id,
          valor_debito: value(linea, :lado) == 'debito' ? monto : nil,
          valor_credito: value(linea, :lado) == 'credito' ? monto : nil,
          cuenta_comun: !!registro_entidad&.is_comun,
          tercero_type: tercero_type,
          tercero_id: tercero_id,
          origen_type: origen_type,
          origen_id: origen_id,
          origen_detalle_type: origen_detalle_type,
          origen_detalle_id: origen_detalle_id,
          entidad_type: entidad_type,
          entidad_id: entidad_id
        }
      end

      def value(hash, key)
        return nil if hash.nil?
        return hash[key] || hash[key.to_s] if hash.is_a?(Hash) || hash.respond_to?(:to_unsafe_h)
        return hash.public_send(key) if hash.respond_to?(key)

        nil
      end

      def identity(value)
        return [nil, nil] if value.nil?
        if value.is_a?(Hash) || value.respond_to?(:to_unsafe_h)
          [self.value(value, :type), self.value(value, :id)]
        elsif value.respond_to?(:id)
          model = value.class.respond_to?(:base_class) ? value.class.base_class : value.class
          [model.name, value.id]
        else
          [nil, nil]
        end
      end

    end
  end
end
