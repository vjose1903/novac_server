require 'bigdecimal'
require 'date'
require 'digest'
require 'json'

module Contabilidad
  module AsientosAutomaticos
    class ReversorRecibo
      class Error < StandardError; end

      EVENTO_KEY = 'recibo_ingreso_reversion'.freeze
      ORIGEN_TYPE = 'ReversionReciboIngreso'.freeze

      def revertir!(recibo_id:, tipo:, fecha_efectiva:, motivo:, request_key:, actor:)
        fecha = Date.iso8601(fecha_efectiva.to_s)
        motivo = motivo.to_s.strip
        request_key = request_key.to_s.strip
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        raise Error, 'El motivo es obligatorio y no puede superar 1000 caracteres.' if motivo.blank? || motivo.length > 1000
        raise Error, 'La clave idempotente de reversa es obligatoria.' if request_key.blank? || request_key.length > 200

        ReversionReciboIngreso.transaction do
          fingerprint = fingerprint_solicitud(tipo, recibo_id, fecha, motivo, request_key, actor)
          existente = ReversionReciboIngreso.lock.find_by(request_key: request_key)
          if existente
            raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
            next existente
          end

          recibo, detalle_solicitado = cargar_recibo_bloqueado!(tipo, recibo_id)
          recibo.lock!
          existente = ReversionReciboIngreso.lock.find_by(request_key: request_key)
          if existente
            raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
            next existente
          end
          raise Error, 'El recibo ya está anulado.' unless recibo.estado == true
          raise Error, 'El recibo ya fue revertido contablemente.' if recibo.reversion_contable

          evento_original = ContabilizacionAutomatica.lock.find_by(
            evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada'
          )
          asiento_original = evento_original&.cabeza_asiento_contable
          unless evento_original&.procesada_historicamente? && asiento_original
            raise Error, 'El recibo no tiene una contabilización original procesada que pueda revertirse.'
          end
          asiento_original.lock!
          unless asiento_original.tipo == AsientoContable.automatico && asiento_original.estado && asiento_original.is_validated
            raise Error, 'El asiento original no está activo y validado; no se puede revertir.'
          end

          validar_aplicaciones_y_bloquear!(recibo, detalle_solicitado)
          validar_limite_cuadre!(recibo, fecha)
          periodo = PeriodoFiscal.with_open_period_for!(fecha)
          detalles_originales = asiento_original.detalles_asientos_contables.order(:id).to_a
          raise Error, 'El asiento original no tiene líneas para revertir.' if detalles_originales.empty?

          cliente = Cliente.lock.find(recibo.cliente_id)
          detalles_recibo = recibo.detalle_recibos.includes(:cabecera_factura).order(:cabecera_factura_id, :id).to_a
          validar_balance_facturas!(detalles_recibo)

          asiento_reverso = crear_asiento_reverso!(
            asiento_original: asiento_original,
            detalles_originales: detalles_originales,
            fecha: fecha,
            periodo: periodo,
            actor: actor,
            recibo: recibo,
            motivo: motivo
          )

          reversion = ReversionReciboIngreso.create!(
            recibos_ingreso: recibo,
            contabilizacion_automatica_original: evento_original,
            cabeza_asiento_original: asiento_original,
            cabeza_asiento_reverso: asiento_reverso,
            fecha_efectiva: fecha,
            motivo: motivo,
            request_key: request_key,
            request_fingerprint: fingerprint,
            user: actor
          )

          asiento_reverso.detalles_asientos_contables.each do |detalle|
            detalle.update!(origen_type: ORIGEN_TYPE, origen_id: reversion.id)
          end

          registrar_evento_reverso!(reversion, asiento_reverso, evento_original, detalles_originales, actor)
          restaurar_aplicaciones!(detalles_recibo)
          deposito_total = detalles_recibo.sum { |detalle| decimal(detalle.deposito) }
          actualizar_balance_cliente!(cliente, deposito_total) if deposito_total.positive?
          recibo.update!(estado: false)

          reversion
        end
      rescue Date::Error, ArgumentError, TypeError => error
        raise Error, error.message.presence || 'La fecha de reversa no es válida.'
      rescue PeriodoFiscal::PeriodoCerradoError, ActiveRecord::RecordInvalid,
        ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
        raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
      end

      private

      def cargar_recibo_bloqueado!(tipo, id)
        case tipo.to_s
        when 'by_id'
          [RecibosIngreso.lock.find(id), nil]
        when 'by_factura'
          detalle = DetalleRecibo.joins(:recibos_ingreso)
            .where(cabecera_factura_id: id, recibos_ingresos: { estado: true })
            .order(created_at: :desc, id: :desc).first
          raise Error, 'No existe una aplicación activa para esa factura.' unless detalle

          [RecibosIngreso.lock.find(detalle.recibos_ingreso_id), detalle]
        else
          raise Error, 'El tipo de reversión debe ser by_id o by_factura.'
        end
      end

      def fingerprint_solicitud(tipo, identificador, fecha, motivo, request_key, actor)
        Digest::SHA256.hexdigest(JSON.generate(IdentidadEvento.canonicalizar({
          tipo: tipo.to_s,
          identificador: identificador.to_s,
          fecha_efectiva: fecha,
          motivo: motivo,
          request_key: request_key,
          actor_id: actor.id
        })))
      end

      def validar_aplicaciones_y_bloquear!(recibo, detalle_solicitado)
        detalles = recibo.detalle_recibos.order(:cabecera_factura_id, :id).to_a
        raise Error, 'El recibo no tiene facturas aplicadas.' if detalles.empty?
        factura_ids = detalles.map(&:cabecera_factura_id).compact.uniq
        raise Error, 'El recibo contiene una aplicación sin factura.' unless factura_ids.length == detalles.length

        facturas = CabeceraFactura.where(id: factura_ids).order(:id).lock.to_a.index_by(&:id)
        raise Error, 'No se encontraron todas las facturas del recibo.' unless facturas.length == factura_ids.length

        detalles.each do |detalle|
          factura = facturas.fetch(detalle.cabecera_factura_id)
          ultima_aplicacion = DetalleRecibo.joins(:recibos_ingreso)
            .where(cabecera_factura_id: factura.id, recibos_ingresos: { estado: true })
            .order(created_at: :desc, id: :desc).first
          raise Error, "El recibo ya no es la última aplicación de la factura #{factura.id}." unless ultima_aplicacion&.id == detalle.id
        end

        if detalle_solicitado && detalles.none? { |detalle| detalle.id == detalle_solicitado.id }
          raise Error, 'La aplicación solicitada ya no pertenece al último recibo de esa factura.'
        end

        detalles.each { |detalle| detalle.lock! }
        detalles
      end

      def validar_limite_cuadre!(recibo, fecha_reversion)
        fecha_recibo = recibo.fecha_equivalente&.to_date
        raise Error, 'El recibo no tiene una fecha efectiva válida.' unless fecha_recibo
        raise Error, 'La fecha de reversa no puede ser anterior al recibo.' if fecha_reversion < fecha_recibo

        ultimo_cuadre = CuadreCaja.order(:id).last
        return unless ultimo_cuadre && fecha_recibo < ultimo_cuadre.created_at.to_date

        raise Error, 'El recibo no puede anularse porque pertenece a un período de caja ya cuadrado.'
      end

      def validar_balance_facturas!(detalles)
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          balance_actual = decimal(factura.balance).round(2, BigDecimal::ROUND_HALF_UP)
          balance_despues = decimal(detalle.balance_factura).round(2, BigDecimal::ROUND_HALF_UP)
          unless balance_actual == balance_despues
            raise Error, "La factura #{factura.id} cambió después del recibo; no se puede restaurar su balance con el snapshot antiguo."
          end
          raise Error, "El estado de la factura #{factura.id} cambió después del recibo." unless factura.pagada == balance_despues.zero?
          if decimal(detalle.balance_anterior_factura) <= 0
            raise Error, "La factura #{factura.id} no tenía saldo pendiente antes de este recibo."
          end
        end
      end

      def crear_asiento_reverso!(asiento_original:, detalles_originales:, fecha:, periodo:, actor:, recibo:, motivo:)
        asiento = CabezaAsientoContable.new(
          usuario_creador_id: actor.id,
          periodo_fiscal_id: periodo.id,
          fecha_equivalente: fecha,
          comentario: "Reversa de recibo ##{recibo.id}: #{motivo}"[0, 255],
          tipo: AsientoContable.automatico,
          estado: true
        )
        asiento.get_sequence

        detalles = detalles_originales.map do |original|
          validar_cuentas_historicas!(original)
          DetalleAsientoContable.new(
            cabeza_asiento_contable: asiento,
            cuenta_contable_auxiliar_id: original.cuenta_contable_auxiliar_id,
            cuenta_contable_control_id: original.cuenta_contable_control_id,
            valor_debito: original.valor_credito,
            valor_credito: original.valor_debito,
            cuenta_comun: original.cuenta_comun,
            tercero_type: original.tercero_type,
            tercero_id: original.tercero_id,
            entidad_type: original.entidad_type,
            entidad_id: original.entidad_id,
            forma_pago: original.forma_pago,
            rol_contable: original.rol_contable,
            origen_type: 'RecibosIngreso',
            origen_id: recibo.id,
            origen_detalle_type: original.origen_detalle_type,
            origen_detalle_id: original.origen_detalle_id
          )
        end
        asiento.detalles_asientos_contables = detalles

        detalles.each do |detalle|
          detalle.valid?
          detalle.otras_validaciones({})
          raise Error, detalle.errors.full_messages.join(' ') if detalle.errors.any?
        end
        balance = asiento.validate_detalles_amount(detalles)
        raise Error, balance.get_msgs.to_a.join(' ') unless balance.status_valid
        raise Error, asiento.errors.full_messages.join(' ') unless asiento.valid?

        asiento.save!
        detalles.each(&:save!)
        asiento
      end

      def validar_cuentas_historicas!(detalle)
        auxiliar = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        control = CuentaContable.find_by(id: detalle.cuenta_contable_control_id)
        unless auxiliar && !auxiliar.is_control && control&.is_control && auxiliar.cuenta_control_id.to_s == control.id.to_s
          raise Error, 'Falta una cuenta auxiliar o control histórica del asiento original; no se puede revertir.'
        end
      end

      def registrar_evento_reverso!(reversion, asiento, evento_original, detalles_originales, actor)
        lineas = detalles_originales.map.with_index do |detalle, index|
          {
            orden: index + 1,
            cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
            cuenta_contable_control_id: detalle.cuenta_contable_control_id,
            valor_debito: detalle.valor_credito,
            valor_credito: detalle.valor_debito,
            cuenta_comun: detalle.cuenta_comun,
            tercero_type: detalle.tercero_type,
            tercero_id: detalle.tercero_id,
            entidad_type: detalle.entidad_type,
            entidad_id: detalle.entidad_id,
            forma_pago: detalle.forma_pago,
            rol_contable: detalle.rol_contable,
            origen_type: 'ReversionReciboIngreso',
            origen_id: reversion.id,
            origen_detalle_type: detalle.origen_detalle_type,
            origen_detalle_id: detalle.origen_detalle_id
          }
        end
        identidad = {
          evento_key: EVENTO_KEY,
          origen_type: ORIGEN_TYPE,
          origen_id: reversion.id,
          revision: 1
        }
        propuesta = identidad.merge(
          plantilla_key: evento_original.plantilla_key,
          plantilla_version: evento_original.plantilla_version,
          fecha: reversion.fecha_efectiva,
          total_debito: lineas.sum { |linea| decimal(linea[:valor_debito]) },
          total_credito: lineas.sum { |linea| decimal(linea[:valor_credito]) },
          lineas: lineas
        )
        propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)

        evento = ContabilizacionAutomatica.create!(
          idempotency_key: propuesta[:idempotency_key],
          evento_key: EVENTO_KEY,
          origen_type: ORIGEN_TYPE,
          origen_id: reversion.id,
          revision: 1,
          fingerprint: propuesta[:fingerprint],
          plantilla_key: evento_original.plantilla_key,
          plantilla_version: evento_original.plantilla_version,
          fecha: reversion.fecha_efectiva,
          estado: 'procesada',
          intentos: 1,
          ultimo_intento_at: Time.current,
          procesado_at: Time.current,
          cabeza_asiento_contable: asiento
        )
        evento
      end

      def restaurar_aplicaciones!(detalles)
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          factura.update!(
            balance: detalle.balance_anterior_factura,
            pagada: false,
            fecha_completada: nil
          )
          detalle.update!(is_ultimo: false)
          anterior = DetalleRecibo.joins(:recibos_ingreso)
            .where(cabecera_factura_id: factura.id, recibos_ingresos: { estado: true })
            .where.not(id: detalle.id)
            .order(created_at: :desc, id: :desc).first
          anterior&.update!(is_ultimo: true)
        end
      end

      def actualizar_balance_cliente!(cliente, deposito)
        resultado = Cliente.calculate_balance_cliente(cliente.id, deposito.to_f, '+')
        raise Error, resultado.get_msgs.to_a.join(' ') unless resultado.status_valid
      end

      def decimal(value)
        BigDecimal(value.to_s)
      rescue ArgumentError, TypeError
        BigDecimal('0')
      end
    end
  end
end
