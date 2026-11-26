require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class Persistidor
      def procesar(propuesta:, usuario_creador_id:, comentario: nil)
        identidad = identidad_propuesta(propuesta)
        clave = IdentidadEvento.clave(**identidad)
        fingerprint = IdentidadEvento.fingerprint(propuesta)

        unless proposal_value(propuesta, :idempotency_key) == clave && proposal_value(propuesta, :fingerprint) == fingerprint
          raise ConflictoIdempotenciaError, 'La propuesta no coincide con su clave idempotente o fingerprint.'
        end
        validar_balance_propuesta!(propuesta)

        ActiveRecord::Base.transaction(requires_new: true) do
          AdvisoryLock.acquire!("contabilizacion-automatica:#{clave}")
          evento = ContabilizacionAutomatica.lock.find_by(idempotency_key: clave)
          verificar_fingerprint!(evento, fingerprint) if evento

          if evento&.procesada_historicamente?
            asiento_existente = evento.cabeza_asiento_contable
            raise ErrorPersistencia, 'La contabilización figura como procesada pero no tiene asiento vinculado.' unless asiento_existente
            asiento_existente
          else
            evento ||= crear_evento!(propuesta, identidad, clave, fingerprint)
            evento.estado = 'procesando'
            evento.intentos += 1
            evento.ultimo_intento_at = Time.current
            evento.ultimo_error = nil
            evento.save!

            periodo = obtener_periodo_abierto!(proposal_value(propuesta, :fecha))
            asiento = construir_asiento!(propuesta, periodo, usuario_creador_id, comentario)

            marcar_procesado!(evento, asiento)
            asiento
          end
        end
      rescue ConflictoIdempotenciaError
        raise
      rescue StandardError => error
        registrar_fallo(propuesta, identidad, clave, fingerprint, error) if identidad && clave && fingerprint
        raise
      end

      private

      def identidad_propuesta(propuesta)
        evento_key = proposal_value(propuesta, :evento_key)
        origen_type = proposal_value(propuesta, :origen_type)
        origen_id = proposal_value(propuesta, :origen_id)
        revision = IdentidadEvento.revision_entero!(proposal_value(propuesta, :revision))
        raise ArgumentError, 'evento_key, origen_type y origen_id son obligatorios.' if evento_key.blank? || origen_type.blank? || origen_id.blank?

        { evento_key: evento_key, origen_type: origen_type, origen_id: origen_id, revision: revision }
      end

      def crear_evento!(propuesta, identidad, clave, fingerprint)
        ContabilizacionAutomatica.create!(
          idempotency_key: clave,
          evento_key: identidad[:evento_key],
          origen_type: identidad[:origen_type],
          origen_id: identidad[:origen_id],
          revision: identidad[:revision],
          fingerprint: fingerprint,
          plantilla_key: proposal_value(propuesta, :plantilla_key),
          plantilla_version: proposal_value(propuesta, :plantilla_version),
          fecha: proposal_value(propuesta, :fecha),
          estado: 'pendiente'
        )
      end

      def verificar_fingerprint!(evento, fingerprint)
        return if evento.fingerprint == fingerprint
        raise ConflictoIdempotenciaError, 'La misma clave de idempotencia ya fue usada con un payload diferente.'
      end

      def obtener_periodo_abierto!(fecha)
        fecha = fecha.to_date
        periodos = PeriodoFiscal.where(estado: true, is_open: true)
          .where('fecha_inicio <= ? AND fecha_cierre >= ?', fecha, fecha)
          .lock('FOR UPDATE').to_a

        raise PeriodoCerradoError, 'No hay un periodo fiscal abierto para la fecha del asiento.' if periodos.empty?
        raise PeriodoCerradoError, 'Hay más de un periodo fiscal abierto para la fecha del asiento.' if periodos.length > 1

        periodo = periodos.first
        detalle = DetallePeriodoFiscal.where(periodo_fiscal_id: periodo.id).lock('FOR UPDATE').first
        mes = Mes::Label.byNumber(fecha.month)
        unless periodo.fecha_inicio.year == fecha.year && detalle && detalle[mes] == true
          raise PeriodoCerradoError, "El mes #{mes} está cerrado para la fecha del asiento."
        end
        periodo
      end

      def construir_asiento!(propuesta, periodo, usuario_creador_id, comentario)
        fecha = proposal_value(propuesta, :fecha).to_date
        asiento = CabezaAsientoContable.new(
          usuario_creador_id: usuario_creador_id,
          periodo_fiscal_id: periodo.id,
          fecha_equivalente: fecha,
          comentario: comentario,
          tipo: AsientoContable.automatico
        )
        asiento.get_sequence

        detalles = Array(proposal_value(propuesta, :lineas)).map do |linea|
          construir_detalle!(linea, asiento)
        end
        asiento.detalles_asientos_contables = detalles

        detalles.each do |detalle|
          detalle.valid?
          detalle.otras_validaciones({})
          raise ErrorPersistencia, detalle.errors.full_messages.join(' ') if detalle.errors.any?
        end

        resultado_balance = asiento.validate_detalles_amount(detalles)
        raise ErrorPersistencia, resultado_balance.get_msgs.join(' ') unless resultado_balance.status_valid
        raise ErrorPersistencia, asiento.errors.full_messages.join(' ') unless asiento.valid?

        asiento.save!
        detalles.each { |detalle| detalle.save! unless detalle.persisted? }
        asiento
      rescue ActiveRecord::RecordInvalid => error
        raise ErrorPersistencia, error.record.errors.full_messages.join(' ')
      end

      def marcar_procesado!(evento, asiento)
        evento.cabeza_asiento_contable = asiento
        evento.estado = 'procesada'
        evento.procesado_at = Time.current
        evento.ultimo_error = nil
        evento.save!
      end

      def validar_balance_propuesta!(propuesta)
        lineas = Array(proposal_value(propuesta, :lineas))
        raise ErrorPersistencia, 'La propuesta no contiene líneas.' if lineas.empty?

        debitos = BigDecimal('0')
        creditos = BigDecimal('0')
        lineas.each do |linea|
          validar_atribucion_linea!(linea, propuesta)
          debito = line_value(linea, :valor_debito)
          credito = line_value(linea, :valor_credito)
          raise ErrorPersistencia, 'La línea debe definir débito o crédito, pero no ambos.' if debito.nil? == credito.nil?
          if debito
            debitos += normalizar_monto_propuesta(debito)
          else
            creditos += normalizar_monto_propuesta(credito)
          end
        end

        total_debito = normalizar_monto_propuesta(proposal_value(propuesta, :total_debito))
        total_credito = normalizar_monto_propuesta(proposal_value(propuesta, :total_credito))
        unless debitos == creditos && total_debito == debitos && total_credito == creditos
          raise ErrorPersistencia, 'La propuesta no está balanceada después de normalizar sus importes a seis decimales.'
        end
      end

      def validar_atribucion_linea!(linea, propuesta)
        tipos_ids = %i[tercero origen origen_detalle entidad]
        tipos_ids.each do |tipo|
          valor_tipo = line_value(linea, "#{tipo}_type".to_sym)
          valor_id = line_value(linea, "#{tipo}_id".to_sym)
          if valor_tipo.present? != valor_id.present?
            raise ErrorPersistencia, "La línea contiene una atribución incompleta para #{tipo}."
          end
        end

        if line_value(linea, :origen_type).to_s != proposal_value(propuesta, :origen_type).to_s ||
            line_value(linea, :origen_id).to_s != proposal_value(propuesta, :origen_id).to_s
          raise ErrorPersistencia, 'El origen de una línea no coincide con el documento de la contabilización.'
        end

        if line_value(linea, :cuenta_comun) == true && line_value(linea, :entidad_id).blank?
          raise ErrorPersistencia, 'Las líneas con cuenta común requieren identificar la entidad asociada.'
        end
      end

      def normalizar_monto_propuesta(value)
        monto = BigDecimal(value.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        unless monto.finite? && monto.positive? && monto <= DetalleAsientoContable::MAX_VALOR_DECIMAL
          raise ErrorPersistencia, 'La propuesta contiene un importe fuera del rango decimal(20,6) o que redondea a cero.'
        end
        monto
      rescue ArgumentError, TypeError, FloatDomainError
        raise ErrorPersistencia, 'La propuesta contiene un importe no numérico o no finito.'
      end

      def construir_detalle!(linea, asiento)
        auxiliar_id = line_value(linea, :cuenta_contable_auxiliar_id)
        auxiliar = CuentaContable.find_by(id: auxiliar_id, estado: true, is_control: false)
        raise ErrorPersistencia, 'La propuesta contiene una cuenta auxiliar inexistente o inactiva.' unless auxiliar
        control = CuentaContable.find_by(id: auxiliar.cuenta_control_id, estado: true, is_control: true)
        raise ErrorPersistencia, 'La cuenta auxiliar no tiene una cuenta control activa.' unless control

        control_id = line_value(linea, :cuenta_contable_control_id)
        if control_id.present? && control_id.to_s != control.id.to_s
          raise ErrorPersistencia, 'La cuenta control de la propuesta no corresponde a la cuenta auxiliar.'
        end

        debito = line_value(linea, :valor_debito)
        credito = line_value(linea, :valor_credito)
        raise ErrorPersistencia, 'La línea debe definir débito o crédito, pero no ambos.' if debito.nil? == credito.nil?

        DetalleAsientoContable.new(
          cabeza_asiento_contable: asiento,
          cuenta_contable_auxiliar_id: auxiliar.id,
          cuenta_contable_control_id: control.id,
          valor_debito: debito,
          valor_credito: credito,
          cuenta_comun: line_value(linea, :cuenta_comun) == true,
          tercero_type: line_value(linea, :tercero_type),
          tercero_id: line_value(linea, :tercero_id),
          origen_type: line_value(linea, :origen_type),
          origen_id: line_value(linea, :origen_id),
          origen_detalle_type: line_value(linea, :origen_detalle_type),
          origen_detalle_id: line_value(linea, :origen_detalle_id),
          entidad_type: line_value(linea, :entidad_type),
          entidad_id: line_value(linea, :entidad_id)
        )
      end

      def registrar_fallo(propuesta, identidad, clave, fingerprint, error)
        ActiveRecord::Base.transaction(requires_new: true) do
          AdvisoryLock.acquire!("contabilizacion-automatica:#{clave}")
          evento = ContabilizacionAutomatica.lock.find_by(idempotency_key: clave)
          next if evento&.procesada_historicamente?
          next if evento && evento.fingerprint != fingerprint

          evento ||= crear_evento!(propuesta, identidad, clave, fingerprint)
          evento.estado = 'fallida'
          evento.intentos += 1
          evento.ultimo_intento_at = Time.current
          evento.ultimo_error = error.message.to_s[0, 4000]
          evento.save!
        end
      rescue StandardError => error_al_registrar
        Rails.logger.error("No se pudo guardar el fallo de contabilización #{clave}: #{error_al_registrar.class}")
      end

      def proposal_value(propuesta, key)
        value(propuesta, key)
      end

      def line_value(linea, key)
        value(linea, key)
      end

      def value(hash, key)
        return hash[key] if hash.respond_to?(:key?) && hash.key?(key)
        return hash[key.to_s] if hash.respond_to?(:key?) && hash.key?(key.to_s)

        nil
      end
    end
  end
end
