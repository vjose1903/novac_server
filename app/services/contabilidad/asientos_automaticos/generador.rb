require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Generador
      def initialize(cuenta_resolver: CuentaResolver.new)
        @cuenta_resolver = cuenta_resolver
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
      def proponer(plantilla:, fecha:, evento_key:, origen_type:, origen_id:, revision:, importes:, contexto: {})
        fecha = fecha.to_date
        unless plantilla&.estado && fecha >= plantilla.vigente_desde && (!plantilla.vigente_hasta || fecha <= plantilla.vigente_hasta)
          raise ReglaIncompletaError, ['No existe una plantilla activa vigente para la fecha del evento.']
        end
        plantilla.validar_completa!
        validar_identidad_evento!(evento_key, origen_type, origen_id, revision)

        lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a.sort_by(&:orden)
        propuesta_lineas = lineas.map do |linea|
          monto = monto_positivo!(importes, linea.importe_key, linea.orden)
          resultado = @cuenta_resolver.resolver(linea, contexto)
          cuenta = resultado.fetch(:cuenta)
          registro_entidad = resultado[:entidad_cuenta]
          tercero = contexto[:tercero] || contexto['tercero'] || {}
          origen_detalle = contexto[:origen_detalle] || contexto['origen_detalle'] || {}
          entidad = contexto[:entidad] || contexto['entidad']
          tercero_type, tercero_id = identity(tercero)
          origen_detalle_type, origen_detalle_id = identity(origen_detalle)
          entidad_type, entidad_id = identity(entidad)
          {
            orden: linea.orden,
            concepto: linea.concepto,
            cuenta_contable_auxiliar_id: cuenta.id,
            cuenta_contable_control_id: cuenta.cuenta_control_id,
            valor_debito: linea.lado == 'debito' ? monto : nil,
            valor_credito: linea.lado == 'credito' ? monto : nil,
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
          idempotency_key: IdentidadEvento.clave(evento_key: evento_key, origen_type: origen_type, origen_id: origen_id, revision: revision),
          lineas: propuesta_lineas
        }
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        propuesta
      end

      private

      def validar_identidad_evento!(evento_key, origen_type, origen_id, revision)
        raise ArgumentError, 'evento_key es obligatorio.' if evento_key.blank?
        raise ArgumentError, 'origen_type y origen_id son obligatorios para la idempotencia.' if origen_type.blank? || origen_id.blank?
        IdentidadEvento.revision_entero!(revision)
      end

      def monto_positivo!(importes, key, orden)
        raw = importes[key.to_sym] || importes[key.to_s]
        raise ReglaIncompletaError, ["Falta el importe '#{key}' requerido por la línea #{orden}."] if raw.nil?
        monto = BigDecimal(raw.to_s)
        raise ReglaIncompletaError, ["El importe '#{key}' debe ser finito y mayor que cero."] unless monto.finite? && monto.positive?
        monto
      rescue ArgumentError
        raise ReglaIncompletaError, ["El importe '#{key}' no es numérico."]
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
