require 'set'

module Contabilidad
  class ClasificadorManualFlujoEfectivo
    class ErrorOperacion < StandardError; end

    def sincronizar!(asiento:, detalles:, snapshot_antes:, actor:)
      raise ErrorOperacion, 'Solo se clasifican manualmente líneas de asientos manuales.' unless asiento.tipo == AsientoContable.manual
      raise ErrorOperacion, 'No se pueden clasificar líneas enlazadas a una contabilización automática.' if asiento.contabilizacion_automatica.present?

      fecha = asiento.fecha_equivalente&.to_date
      raise ErrorOperacion, 'El asiento requiere fecha para asignar una clasificación EFE.' unless fecha
      PeriodoFiscal.with_open_period_for!(fecha)
      Contabilidad::AdvisoryLock.acquire!(Contabilidad::ConfiguracionFlujoEfectivo::LOCK_KEY)

      configuracion = ::ConfiguracionFlujoEfectivo.where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
        .order(vigente_desde: :desc, version: :desc).first
      cuentas_efectivo = configuracion&.cuentas_efectivo_configuradas&.index_by(&:cuenta_contable_id) || {}
      cuentas_cash_conocidas = CuentaEfectivoConfigurada.distinct.pluck(:cuenta_contable_id).to_set
      reglas_manuales = configuracion&.reglas_flujo_efectivo&.where(selector_tipo: 'manual')&.index_by(&:id) || {}
      actuales = detalles.index_by(&:id)

      registrar_eliminados!(snapshot_antes, actuales.keys.compact, actor)
      detalles.each do |detalle|
        anterior = snapshot_antes[detalle.id]
        procesar_detalle!(asiento, detalle, anterior, fecha, configuracion, cuentas_efectivo, cuentas_cash_conocidas, reglas_manuales, actor)
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    def registrar_eliminados!(snapshot_antes, ids_actuales, actor)
      snapshot_antes.each do |detalle_id, snapshot|
        next if ids_actuales.include?(detalle_id)
        next if ::DetalleAsientoContable.exists?(id: detalle_id)

        evento = snapshot[:ultimo_evento]
        next unless evento&.clasificacion_activa?

        crear_evento!(snapshot, accion: 'eliminada', regla: evento.regla_flujo_efectivo, usuario: actor, detalle: nil)
      end
    end

    private

    def procesar_detalle!(asiento, detalle, anterior, fecha, configuracion, cuentas_efectivo, cuentas_cash_conocidas, reglas_manuales, actor)
      regla_solicitada = detalle.efe_regla_id_solicitada
      cuenta_actual_id = detalle.cuenta_contable_auxiliar_id
      es_efectivo = cuentas_efectivo.key?(cuenta_actual_id)
      es_cuenta_cash_conocida = cuentas_cash_conocidas.include?(cuenta_actual_id)
      ultimo = anterior&.dig(:ultimo_evento)
      regla_previa = ultimo&.regla_flujo_efectivo if ultimo&.clasificacion_activa?
      cambio_cuenta = anterior && anterior[:cuenta_contable_id] != cuenta_actual_id
      cambio_fecha = anterior && anterior[:fecha_equivalente] != fecha

      unless configuracion
        raise ErrorOperacion, 'No hay configuración EFE publicada efectiva para asignar la regla seleccionada.' if regla_solicitada.present?

        if regla_previa && (cambio_cuenta || cambio_fecha || detalle.efe_regla_manual_presente)
          proteger_clasificacion!(detalle, asiento, fecha)
          snapshot_retiro = if cambio_cuenta || cambio_fecha
            anterior
          else
            snapshot_detalle(detalle, asiento, fecha)
          end
          crear_evento!(snapshot_retiro, accion: 'retirada', regla: regla_previa, usuario: actor, detalle: detalle)
        end
        return
      end

      if es_efectivo
        if detalle.efe_regla_manual_presente && regla_solicitada.blank?
          if regla_previa
            proteger_clasificacion!(detalle, asiento, fecha)
            crear_evento!(snapshot_detalle(detalle, asiento, fecha), accion: 'retirada', regla: regla_previa, usuario: actor, detalle: detalle)
          elsif anterior.nil? || cambio_cuenta || cambio_fecha
            raise ErrorOperacion, 'Seleccione una regla EFE manual válida para esta línea de efectivo y la configuración efectiva a su fecha.'
          end
          return
        end

        if regla_solicitada.present?
          regla = reglas_manuales[Integer(regla_solicitada.to_s, 10)]
          raise ErrorOperacion, 'La regla EFE seleccionada no es manual o no pertenece a la configuración efectiva.' unless regla
          proteger_clasificacion!(detalle, asiento, fecha)
          return if regla_previa&.id == regla.id && !cambio_cuenta

          accion = regla_previa ? 'reclasificada' : 'asignada'
          crear_evento!(snapshot_detalle(detalle, asiento, fecha), accion: accion, regla: regla, usuario: actor, detalle: detalle)
          return
        end

        regla_vigente = regla_previa&.configuracion_flujo_efectivo_id == configuracion.id
        intacta = anterior && !cambio_cuenta && !cambio_fecha
        version_valida = anterior && regla_vigente && (!cambio_cuenta || regla_solicitada.present?)
        return if intacta && (regla_previa.nil? || regla_vigente)
        return if version_valida

        raise ErrorOperacion, 'Seleccione una regla EFE manual válida para esta línea de efectivo y la configuración efectiva a su fecha.'
      end

      if es_cuenta_cash_conocida
        if regla_solicitada.present?
          raise ErrorOperacion, 'La cuenta estuvo configurada como efectivo, pero no pertenece a la configuración efectiva en la fecha del asiento.'
        end
        raise ErrorOperacion, 'La cuenta de efectivo no pertenece a la configuración efectiva de la fecha; seleccione otra cuenta o publique una versión aplicable.' if anterior.nil? || cambio_cuenta || cambio_fecha || regla_previa

        return
      end

      if regla_solicitada.present?
        raise ErrorOperacion, 'Solo las cuentas configuradas como efectivo o equivalente admiten regla EFE manual.'
      end
      if regla_previa && (cambio_cuenta || cambio_fecha)
        proteger_clasificacion!(detalle, asiento, fecha)
        crear_evento!(anterior || snapshot_detalle(detalle, asiento, fecha), accion: 'retirada', regla: regla_previa, usuario: actor, detalle: detalle)
      end
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'El identificador de regla EFE manual no es válido.'
    end

    def proteger_clasificacion!(detalle, asiento, fecha)
      mensaje = ConciliacionBancariaLock.lock_and_check_closed!(cuenta_ids: [detalle.cuenta_contable_auxiliar_id], fechas: [fecha])
      raise ErrorOperacion, mensaje if mensaje

      return unless detalle.persisted?

      conciliacion_cerrada = ConciliacionBancariaMatch.activos
        .joins(partida_extracto_bancario: :conciliacion_bancaria)
        .where(detalle_asiento_contable_id: detalle.id, conciliaciones_bancarias: { estado: 'cerrada' }).exists?
      raise ErrorOperacion, 'La clasificación de una línea vinculada a una conciliación cerrada no se puede modificar.' if conciliacion_cerrada
      raise ErrorOperacion, 'No se puede reclasificar un asiento vinculado a un cierre anual.' if asiento.cierre_anual_id.present?
    end

    def snapshot_detalle(detalle, asiento, fecha)
      {
        detalle_id: detalle.id,
        cabeza_asiento_id: asiento.id,
        fecha_equivalente: fecha,
        cuenta_contable_id: detalle.cuenta_contable_auxiliar_id,
        valor_debito: detalle.valor_debito,
        valor_credito: detalle.valor_credito
      }
    end

    def crear_evento!(snapshot, accion:, regla:, usuario:, detalle:)
      EventoClasificacionManualFlujoEfectivo.create!(
        detalle_asiento_contable: detalle,
        detalle_id_snapshot: snapshot[:detalle_id],
        cabeza_asiento_id_snapshot: snapshot[:cabeza_asiento_id],
        regla_flujo_efectivo: regla,
        usuario: usuario,
        accion: accion,
        fecha_equivalente_snapshot: snapshot[:fecha_equivalente],
        cuenta_contable_id_snapshot: snapshot[:cuenta_contable_id],
        valor_debito_snapshot: snapshot[:valor_debito],
        valor_credito_snapshot: snapshot[:valor_credito]
      )
    end
  end
end
