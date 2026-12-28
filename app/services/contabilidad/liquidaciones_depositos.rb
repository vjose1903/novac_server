require 'bigdecimal'
require 'digest'
require 'json'

module Contabilidad
  class LiquidacionesDepositos
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'liquidacion-deposito'.freeze
    REVERSA_EVENTO = 'deposito_liquidacion_reversion'.freeze

    def consultar(deposito:)
      deposito = Deposito.find(deposito.id) unless deposito.is_a?(Deposito) && deposito.persisted?
      liquidacion = deposito.liquidaciones_depositos.includes(:configuracion_liquidacion_deposito,
        :origen_configuracion_liquidacion_deposito, :cuenta_bancaria, :cuenta_contable_banco,
        :cuenta_contable_contrapartida, :contabilizacion_automatica, :cabeza_asiento_contable,
        reversion: %i[contabilizacion_automatica cabeza_asiento_contable]).first
      diagnosticos = diagnosticos_deposito(deposito)
      {
        deposito_id: deposito.id,
        estado: liquidacion ? (liquidacion.revertida? ? 'revertido' : 'liquidado') : 'pendiente',
        elegible: diagnosticos.empty? && liquidacion.nil?,
        diagnosticos: diagnosticos,
        configuracion_version: liquidacion&.configuracion_liquidacion_deposito&.version,
        origen: serializar_origen(deposito, liquidacion),
        liquidacion: serializar_liquidacion(liquidacion),
        reversion: serializar_reversion(liquidacion&.reversion),
        acciones: {
          liquidar_elegible: diagnosticos.empty? && liquidacion.nil?,
          revertir_elegible: deposito.estado? && liquidacion.present? && !liquidacion.revertida?,
          anular_elegible: deposito.estado? && (liquidacion.nil? || liquidacion.revertida?),
          atestar_elegible: deposito.estado? && liquidacion.nil? && deposito.es_moneda_funcional_snapshot.nil? &&
            deposito.divisa_codigo_snapshot.blank? && deposito.atestacion_monetaria.nil?
        },
        opciones: { cuentas_contrapartida: serializar_cuentas_auxiliares,
          tenders_recibo_fx_vinculables: (deposito.tipo_origen == 'cobro_vinculado' ? tenders_vinculables(deposito) : []),
          cheques_recibidos_vinculables: cheques_vinculables(deposito) }
      }
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'El depósito no existe.'
    end

    def liquidar!(deposito:, fecha_liquidacion:, request_key:, evidencia_bancaria:, cuenta_contrapartida_id: nil,
      tasa_manual: nil, recibo_ingreso_id: nil, tender_recibo_divisa_id: nil, cheque_recibido_id: nil, actor:)
      validar_actor_y_clave!(actor, request_key)
      fecha = parse_fecha!(fecha_liquidacion)
      evidencia = texto_obligatorio!(evidencia_bancaria, 'La referencia de evidencia bancaria', 500)

      LiquidacionDeposito.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{deposito.id}")
        origen = Deposito.lock.find(deposito.id)
        existente = LiquidacionDeposito.lock.includes(:reversion).find_by(deposito_id: origen.id)
        if existente
          fingerprint = fingerprint_liquidacion(origen, existente.configuracion_liquidacion_deposito,
            existente.origen_configuracion_liquidacion_deposito, existente.cuenta_contable_contrapartida_id,
            fecha, request_key, evidencia, actor, tasa_manual, recibo_ingreso_id, tender_recibo_divisa_id, cheque_recibido_id)
          raise ErrorOperacion, 'El depósito ya fue liquidado con una solicitud distinta.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'Solo se pueden liquidar depósitos activos.' unless origen.estado?
        raise ErrorOperacion, 'El depósito debe tener un tipo de origen explícito.' if origen.tipo_origen.blank?
        cheque = nil
        recibo, tender = if origen.tipo_origen == 'cobro_vinculado'
          if cheque_recibido_id.present?
            raise ErrorOperacion, 'Seleccione un cheque o un tender FX, no ambos.' if tender_recibo_divisa_id.present?
            recibo_cheque, cheque = ChequesRecibidos.validar_vinculo!(cheque_id: cheque_recibido_id, recibo_id: recibo_ingreso_id, deposito: origen)
            [recibo_cheque, nil]
          else
            validar_fuente_cobro_vinculado!(origen, recibo_ingreso_id, tender_recibo_divisa_id)
          end
        else
          raise ErrorOperacion, 'No se admite un recibo en un origen distinto a cobro_vinculado.' if recibo_ingreso_id.present? || tender_recibo_divisa_id.present? || cheque_recibido_id.present?
          [nil, nil]
        end

        validar_fecha_liquidacion!(origen, fecha)
        config = configuracion_vigente!(fecha)
        origen_config = config.origenes.lock.find_by(tipo_origen: origen.tipo_origen)
        raise ErrorOperacion, 'El tipo de origen no está habilitado en la configuración vigente.' unless origen_config&.habilitado?
        raise ErrorOperacion, 'El origen de configuración no coincide con el depósito.' unless origen_config.tipo_origen == origen.tipo_origen
        validar_modo_origen!(origen, origen_config, cuenta_contrapartida_id, tender || cheque)
        fx = es_moneda_funcional_snapshot(origen) == false
        validar_cuentas_diferencias_fx!(origen_config) if fx
        plantilla_key = (fx ? Contabilidad::ConfiguracionLiquidacionDeposito::EVENTOS_FX : Contabilidad::ConfiguracionLiquidacionDeposito::EVENTOS).fetch(origen.tipo_origen)
        estado_readiness = Contabilidad::ConfiguracionLiquidacionDeposito.new.readiness(config, fecha).fetch(origen.tipo_origen)
        readiness = fx ? estado_readiness.fetch(:fx) : estado_readiness
        raise ErrorOperacion, readiness.fetch(:errores).to_sentence unless readiness.fetch(:configurada)
        plantilla = PlantillaAsientoAutomatico.vigente(plantilla_key, fecha).lock.first!
        validar_plantilla!(plantilla, fx: fx)

        banco = CuentaBancaria.lock.includes(:divisa, :cuenta_contable).find(origen.cuenta_bancaria_id)
        cuenta_banco, control_banco = validar_cuenta_bancaria!(banco, origen)
        cuenta_contrapartida = cuenta_para_origen!(origen, origen_config, tender: tender || cheque)
        cuenta_contrapartida, control_contrapartida = bloquear_y_validar_cuenta!(cuenta_contrapartida)
        raise ErrorOperacion, 'La cuenta del banco y la contrapartida deben ser distintas.' if cuenta_banco.id == cuenta_contrapartida.id
        ids_cuentas = [cuenta_banco.id, control_banco.id, cuenta_contrapartida.id, control_contrapartida.id].uniq.sort
        cuentas_bloqueadas = ids_cuentas.index_with { |id| CuentaContable.lock.find(id) }
        cuenta_banco_bloqueada = cuentas_bloqueadas.fetch(cuenta_banco.id)
        control_banco_bloqueado = cuentas_bloqueadas.fetch(control_banco.id)
        cuenta_contrapartida_bloqueada = cuentas_bloqueadas.fetch(cuenta_contrapartida.id)
        control_contrapartida_bloqueado = cuentas_bloqueadas.fetch(control_contrapartida.id)
        validar_cuenta_bancaria_snapshot!(cuenta_banco_bloqueada, control_banco_bloqueado, control_banco.id)
        validar_cuenta_snapshot!(cuenta_contrapartida_bloqueada, control_contrapartida_bloqueado, control_contrapartida.id)
        cuenta_banco = cuenta_banco_bloqueada
        control_banco = control_banco_bloqueado
        cuenta_contrapartida = cuenta_contrapartida_bloqueada
        control_contrapartida = control_contrapartida_bloqueado

        monetario = validar_importes!(origen, origen_config: origen_config, fecha: fecha, tasa_manual: tasa_manual,
          tender_recibo_divisa: tender)
        monto_funcional, monto_divisa, tasa = monetario.values_at(:monto_banco_funcional, :monto_divisa, :tasa)
        PeriodoFiscal.with_open_period_for!(fecha)
        fingerprint = fingerprint_liquidacion(origen, config, origen_config, cuenta_contrapartida.id,
          fecha, request_key, evidencia, actor, tasa_manual, recibo_ingreso_id, tender_recibo_divisa_id, cheque_recibido_id)
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: plantilla_key,
          origen_type: 'Deposito', origen_id: origen.id, revision: 1,
          importes: { total: monto_funcional, valor_funcional_origen_fx: monetario.fetch(:monto_origen_funcional),
            diferencia_realizada: monetario.fetch(:diferencia_funcional) },
          contexto: { deposito: origen, cuenta_bancaria: banco, entidad: banco,
            origen_configuracion_liquidacion_deposito: origen_config,
            cuenta_contable_contrapartida_deposito: cuenta_contrapartida,
            evidencia_moneda_por_rol: monetario[:evidencia_por_rol], tender_recibo_divisa: tender,
            recibo_ingreso: recibo, cheque_recibido: cheque,
            entidad_por_rol: (tender ? { cuenta_contrapartida_deposito: tender.cuenta_bancaria } : {}) }
        )
        asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Liquidación contable del depósito ##{origen.id}"
        )
        evento = contabilizacion_procesada!(plantilla_key, 'Deposito', origen.id, propuesta, asiento)
        if monetario[:snapshot]
          monetario[:snapshot].merge!(configuracion_liquidacion_id: config.id, configuracion_liquidacion_version: config.version,
            origen_configuracion_id: origen_config.id, cuenta_banco_id: cuenta_banco.id,
            cuenta_control_banco_id: control_banco.id, cuenta_contrapartida_id: cuenta_contrapartida.id,
            cuenta_control_contrapartida_id: control_contrapartida.id, asiento_id: asiento.id, evento_id: evento.id,
            lineas: asiento.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).map do |detalle|
              evidencia_linea = detalle.evidencia_moneda_detalle_asiento
              { rol: detalle.rol_contable, cuenta_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
                cuenta_control_id: detalle.cuenta_contable_control_id, debito: detalle.valor_debito,
                credito: detalle.valor_credito, evidencia_id: evidencia_linea&.id,
                importe_divisa: evidencia_linea&.importe_divisa, tasa_aplicada: evidencia_linea&.tasa_aplicada,
                fecha_tasa: evidencia_linea&.fecha_tasa }
            end)
        end
        LiquidacionDeposito.create!(
          deposito: origen, configuracion_liquidacion_deposito: config,
          origen_configuracion_liquidacion_deposito: origen_config, user: actor, divisa: origen.divisa,
          cuenta_bancaria: banco, cuenta_contable_banco: cuenta_banco, cuenta_control_banco: control_banco,
          cuenta_contable_contrapartida: cuenta_contrapartida, cuenta_control_contrapartida: control_contrapartida,
          contabilizacion_automatica: evento, cabeza_asiento_contable: asiento,
          tipo_origen_snapshot: origen.tipo_origen, modo_contrapartida_snapshot: origen_config.modo_contrapartida,
          recibo_ingreso: recibo, tender_recibo_divisa: tender, cheque_recibido: cheque,
          fecha_liquidacion: fecha, monto_divisa: monto_divisa, tasa_aplicada: tasa, monto_funcional: monto_funcional,
          divisa_codigo_snapshot: (origen.atestacion_monetaria&.divisa_codigo_snapshot.presence || origen.divisa_codigo_snapshot.presence || origen.divisa&.code.presence || origen.divisa&.simbolo.presence || origen.divisa&.nombre).to_s,
          evidencia_bancaria: evidencia,
          politica_fecha_reversa_snapshot: config.politica_fecha_reversa, plantilla_key: plantilla.key,
          plantilla_version: plantilla.version, request_key: request_key.to_s.strip, request_fingerprint: fingerprint,
          snapshot_monetario: monetario[:snapshot].presence || {}
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotUnique
      existente = LiquidacionDeposito.find_by(request_key: request_key.to_s.strip)
      raise ErrorOperacion, 'La liquidación concurrente fue registrada; vuelva a consultar.' unless existente
      raise ErrorOperacion, 'La clave idempotente ya fue utilizada para otro depósito.' unless existente.deposito_id.to_s == deposito.id.to_s
      huella = fingerprint_liquidacion(deposito, existente.configuracion_liquidacion_deposito,
        existente.origen_configuracion_liquidacion_deposito, existente.cuenta_contable_contrapartida_id,
        parse_fecha!(fecha_liquidacion), request_key, evidencia_bancaria, actor, tasa_manual,
        recibo_ingreso_id, tender_recibo_divisa_id, cheque_recibido_id)
      raise ErrorOperacion, 'La clave idempotente ya fue usada con otros datos.' unless existente.request_fingerprint == huella
      existente
    rescue ChequesRecibidos::Error, Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    def revertir!(deposito:, liquidacion_id:, motivo:, evidencia_reverso_bancario:, request_key:, actor:, fecha_efectiva: nil)
      validar_actor_y_clave!(actor, request_key)
      motivo = texto_obligatorio!(motivo, 'El motivo de reversa', 500)
      evidencia = texto_obligatorio!(evidencia_reverso_bancario, 'La referencia bancaria de reversa', 500)

      LiquidacionDeposito.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{deposito.id}")
        liquidacion_previa = LiquidacionDeposito.find_by!(id: liquidacion_id, deposito_id: deposito.id)
        recibo_origen = if liquidacion_previa.tender_recibo_divisa_id.present? || liquidacion_previa.cheque_recibido_id.present?
          # Receipt reversal locks receipt then liquidation; use the same order here.
          RecibosIngreso.lock.find(liquidacion_previa.recibo_ingreso_id)
        end
        origen = Deposito.lock.find(deposito.id)
        liquidacion = LiquidacionDeposito.lock.includes(:contabilizacion_automatica, :cabeza_asiento_contable,
          :cuenta_contable_banco, :cuenta_control_banco, :cuenta_contable_contrapartida,
          :cuenta_control_contrapartida, :reversion, :recibo_ingreso, :tender_recibo_divisa)
          .find_by!(id: liquidacion_id, deposito_id: origen.id)
        existente = ReversionLiquidacionDeposito.lock.find_by(request_key: request_key.to_s.strip)
        if existente
          raise ErrorOperacion, 'La clave de reversa pertenece a otra liquidación.' unless existente.liquidacion_deposito_id.to_s == liquidacion.id.to_s
          fingerprint = fingerprint_reversion(liquidacion, existente.fecha_efectiva, motivo, evidencia, request_key, actor)
          raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'Solo se puede revertir un depósito activo.' unless origen.estado?
        raise ErrorOperacion, 'La liquidación ya tiene una reversa.' if liquidacion.revertida?
        if liquidacion.tender_recibo_divisa_id.present?
          tender_origen = TenderReciboDivisa.lock.find(liquidacion.tender_recibo_divisa_id)
          unless recibo_origen&.id.to_s == liquidacion.recibo_ingreso_id.to_s && recibo_origen.estado == true &&
              recibo_origen.reversion_contable.nil? && tender_origen.recibos_ingreso_id == recibo_origen.id
            raise ErrorOperacion, 'El recibo fuente del cobro vinculado ya fue revertido o no coincide con el snapshot.'
          end
        end
        if liquidacion.cheque_recibido_id.present?
          cheque = ChequeRecibido.lock.find(liquidacion.cheque_recibido_id)
          unless recibo_origen&.estado == true && recibo_origen.reversion_contable.nil? && cheque.recibos_ingreso_id == recibo_origen.id
            raise ErrorOperacion, 'El recibo fuente del cheque fue revertido o no coincide.'
          end
        end
        fecha = fecha_reversa!(liquidacion)
        if fecha_efectiva.present? && parse_fecha!(fecha_efectiva) != fecha
          raise ErrorOperacion, 'La fecha solicitada no coincide con la política histórica de reversa del depósito.'
        end
        PeriodoFiscal.with_open_period_for!(fecha)
        asiento_original = validar_asiento_original!(liquidacion)
        propuesta = propuesta_reversa!(liquidacion, asiento_original, fecha, motivo)
        asiento_reverso = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reversa de liquidación del depósito ##{origen.id}: #{motivo}"
        )
        evento_reverso = contabilizacion_procesada!(REVERSA_EVENTO, 'LiquidacionDeposito', liquidacion.id, propuesta, asiento_reverso)
        snapshot_reversa = liquidacion.snapshot_monetario.presence&.deep_dup || {}
        if snapshot_reversa.present?
          snapshot_reversa.merge!(reversion_asiento_id: asiento_reverso.id, reversion_evento_id: evento_reverso.id,
            reversion_lineas: asiento_reverso.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).map do |detalle|
              evidencia_linea = detalle.evidencia_moneda_detalle_asiento
              { rol: detalle.rol_contable, cuenta_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
                cuenta_control_id: detalle.cuenta_contable_control_id, debito: detalle.valor_debito,
                credito: detalle.valor_credito, evidencia_id: evidencia_linea&.id,
                importe_divisa: evidencia_linea&.importe_divisa, tasa_aplicada: evidencia_linea&.tasa_aplicada,
                fecha_tasa: evidencia_linea&.fecha_tasa }
            end)
        end
        ReversionLiquidacionDeposito.create!(
          liquidacion_deposito: liquidacion, user: actor, contabilizacion_automatica: evento_reverso,
          cabeza_asiento_contable: asiento_reverso, fecha_efectiva: fecha, motivo: motivo,
          evidencia_reverso_bancario: evidencia, request_key: request_key.to_s.strip,
          request_fingerprint: fingerprint_reversion(liquidacion, fecha, motivo, evidencia, request_key, actor),
          snapshot_monetario: snapshot_reversa
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'No existe la liquidación del depósito que se intenta revertir.'
    rescue ActiveRecord::RecordNotUnique
      existente = ReversionLiquidacionDeposito.find_by(request_key: request_key.to_s.strip)
      raise ErrorOperacion, 'La reversa concurrente fue registrada; vuelva a consultar.' unless existente
      raise ErrorOperacion, 'La clave de reversa pertenece a otra liquidación.' unless existente.liquidacion_deposito_id.to_s == liquidacion_id.to_s
      fingerprint = fingerprint_reversion(LiquidacionDeposito.find(liquidacion_id), existente.fecha_efectiva, motivo, evidencia, request_key, actor)
      raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
      existente
    rescue PeriodoFiscal::PeriodoCerradoError, Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError => error
      raise ErrorOperacion, error.message
    end

    private

    def validar_fuente_cobro_vinculado!(deposito, recibo_ingreso_id, tender_id)
      raise ErrorOperacion, 'El origen cobro_vinculado requiere el ID del tender FX contabilizado.' if tender_id.blank?

      tender_previa = TenderReciboDivisa.find(tender_id)
      if recibo_ingreso_id.present? && recibo_ingreso_id.to_s != tender_previa.recibos_ingreso_id.to_s
        raise ErrorOperacion, 'El tender FX no pertenece al recibo solicitado.'
      end
      recibo = RecibosIngreso.lock.find(tender_previa.recibos_ingreso_id)
      tender = TenderReciboDivisa.lock.includes(:cuenta_bancaria, :cuenta_contable, :divisa, :divisa_funcional)
        .find(tender_id)
      raise ErrorOperacion, 'El propietario del tender cambió durante la validación.' unless tender.recibos_ingreso_id == recibo.id
      raise ErrorOperacion, 'El recibo vinculado debe estar activo y no revertido.' unless recibo.estado == true && recibo.reversion_contable.nil?
      evento = ContabilizacionAutomatica.lock.find_by(
        evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada'
      )
      asiento = evento&.cabeza_asiento_contable
      unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        raise ErrorOperacion, 'El recibo vinculado no tiene un posting activo y validado.'
      end
      raise ErrorOperacion, 'El tender ya está vinculado a otra liquidación de depósito.' if
        LiquidacionDeposito.where(tender_recibo_divisa_id: tender.id).exists?

      raise ErrorOperacion, 'El origen cobro vinculado solo admite depósitos con snapshot de moneda extranjera.' unless
        es_moneda_funcional_snapshot(deposito) == false
      snapshot_deposito = snapshot_monetario_deposito!(deposito)
      unless tender_fx_snapshot?(tender) && tender.divisa_id.to_s == deposito.divisa_id.to_s &&
          snapshot_deposito[:codigo].present? && snapshot_deposito[:codigo].to_s == tender.divisa_codigo_snapshot.to_s
        raise ErrorOperacion, 'El tender no conserva una divisa extranjera distinta de su moneda funcional o no coincide con el snapshot del depósito.'
      end
      banco_origen = tender.cuenta_bancaria
      cuenta_origen = tender.cuenta_contable
      raise ErrorOperacion, 'El recibo vinculado requiere un snapshot FX completo.' unless
        tender.persisted? && tender.importe_divisa.present? && tender.tasa_aplicada.present? &&
        tender.importe_funcional.present? && tender.fecha_tasa.present? && tender.fecha_operacion.present? &&
        tender.divisa_codigo_snapshot.present? && tender.divisa_funcional_codigo_snapshot.present?
      unless tender.divisa_id.to_s == deposito.divisa_id.to_s &&
          BigDecimal(tender.importe_divisa.to_s).round(6, BigDecimal::ROUND_HALF_UP) == BigDecimal(deposito.monto.to_s).round(6, BigDecimal::ROUND_HALF_UP)
        raise ErrorOperacion, 'El tender FX debe coincidir exactamente con la divisa y el monto del depósito.'
      end
      unless banco_origen&.estado? && banco_origen.divisa_id == tender.divisa_id &&
          banco_origen.cuenta_contable_id == tender.cuenta_contable_id && cuenta_origen&.estado?
        raise ErrorOperacion, 'El tender FX no conserva una cuenta bancaria y una cuenta contable de origen coherentes.'
      end
      if banco_origen.id.to_s == deposito.cuenta_bancaria_id.to_s || cuenta_origen.id.to_s == deposito.cuenta_bancaria&.cuenta_contable_id.to_s
        raise ErrorOperacion, 'El recibo ya contabilizó el efectivo en el banco destino; no se puede volver a debitar ese banco.'
      end

      detalles = asiento.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento)
        .where(rol_contable: 'banco_recibo_fx').to_a
      validos = detalles.select do |detalle|
        evidencia = detalle.evidencia_moneda_detalle_asiento
        evidencia && detalle.cuenta_contable_auxiliar_id.to_s == tender.cuenta_contable_id.to_s &&
          detalle.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP) == BigDecimal(tender.importe_funcional.to_s).round(6, BigDecimal::ROUND_HALF_UP) &&
          detalle.valor_credito.to_d.zero? && evidencia.fuente_tasa == 'recibo_fx' &&
          evidencia.divisa_id.to_s == tender.divisa_id.to_s &&
          evidencia.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) == tender.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
          evidencia.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) == tender.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) &&
          evidencia.fecha_tasa.to_date == tender.fecha_tasa.to_date
      end
      raise ErrorOperacion, 'El posting del recibo no contiene una línea bancaria FX que coincida con el snapshot histórico del tender.' unless validos.one?

      [recibo, tender]
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'No existe el recibo o tender FX indicado.'
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'El snapshot del tender FX contiene datos inválidos.'
    end

    def diagnosticos_deposito(deposito)
      errores = []
      origen_config = nil
      errores << 'El depósito está anulado.' unless deposito.estado?
      errores << 'El depósito no tiene un tipo de origen explícito.' if deposito.tipo_origen.blank?
        errores << 'Seleccione un cheque recibido local o tender FX contabilizado para liquidar el cobro vinculado.' if
        deposito.tipo_origen == 'cobro_vinculado' && deposito.liquidaciones_depositos.empty?
      begin
        banco = deposito.cuenta_bancaria
        errores << 'La cuenta bancaria está inactiva o no usa la divisa del depósito.' unless banco&.estado? && banco.divisa_id == deposito.divisa_id
        validar_cuenta_bancaria!(banco, deposito) if banco
        if deposito.tipo_origen.present?
          config = configuracion_vigente!(deposito.fecha_equivalente || Date.current)
          origen_config = config.origenes.find_by(tipo_origen: deposito.tipo_origen)
          errores << 'El tipo de origen no está habilitado en la configuración vigente.' unless origen_config&.habilitado?
          if origen_config&.habilitado?
            readiness = Contabilidad::ConfiguracionLiquidacionDeposito.new.readiness(config, deposito.fecha_equivalente || Date.current).fetch(deposito.tipo_origen)
            if es_moneda_funcional_snapshot(deposito) == false
              estado_fx = readiness[:fx]
              errores.concat(estado_fx[:errores]) unless estado_fx[:configurada]
              validar_cuentas_diferencias_fx!(origen_config) if origen_config&.habilitado?
            else
              errores.concat(readiness[:errores]) unless readiness[:configurada]
            end
            if deposito.tipo_origen == 'cobro_vinculado'
              # The user selects a persisted tender in the liquidation request; its historical
              # account cannot be inferred from the deposit record.
            else
              validar_modo_origen!(deposito, origen_config, deposito.cuenta_contable_contrapartida_id)
              cuenta_para_origen!(deposito, origen_config)
            end
          end
        end
        validar_importes!(deposito, origen_config: origen_config, fecha: deposito.fecha_equivalente || Date.current, diagnostico: true)
      rescue ErrorOperacion => error
        errores << error.message
      end
      errores.compact.uniq
    end

    def validar_modo_origen!(deposito, origen_config, cuenta_id_payload, tender = nil)
      case origen_config.modo_contrapartida
      when 'cuenta_fija'
        raise ErrorOperacion, 'El traslado de caja requiere una cuenta fija en la configuración.' unless origen_config.cuenta_contable_id.present?
        raise ErrorOperacion, 'No se acepta una cuenta enviada en el payload cuando el origen usa cuenta fija.' if cuenta_id_payload.present?
      when 'seleccion_documento'
        raise ErrorOperacion, 'El depósito debe tener una cuenta auxiliar de contrapartida seleccionada.' unless deposito.cuenta_contable_contrapartida_id.present?
        if cuenta_id_payload.present? && deposito.cuenta_contable_contrapartida_id.to_s != cuenta_id_payload.to_s
          raise ErrorOperacion, 'La cuenta solicitada no coincide con la cuenta de contrapartida persistida en el depósito.'
        end
      when 'cuenta_origen_vinculada'
        raise ErrorOperacion, 'El origen cobro vinculado requiere un tender FX o cheque validado.' unless tender.is_a?(TenderReciboDivisa) || tender.is_a?(ChequeRecibido)
        raise ErrorOperacion, 'No se admite seleccionar una cuenta manual para un cobro vinculado.' if cuenta_id_payload.present?
      else
        raise ErrorOperacion, 'El modo de contrapartida guardado no es válido.'
      end
    end

    def cuenta_para_origen!(deposito, origen_config, tender: nil)
      cuenta = case origen_config.modo_contrapartida
      when 'cuenta_fija' then origen_config.cuenta_contable
      when 'seleccion_documento' then deposito.cuenta_contable_contrapartida
      when 'cuenta_origen_vinculada'
        if tender.is_a?(ChequeRecibido)
          tender.cuenta_transitoria
        elsif tender.is_a?(TenderReciboDivisa)
          tender.cuenta_contable
        else
          raise ErrorOperacion, 'El origen cobro vinculado requiere una fuente histórica.'
        end
      else
        raise ErrorOperacion, 'Este modo de origen no está disponible para liquidar depósitos.'
      end
      cuenta = bloquear_y_validar_cuenta!(cuenta).first
      banco_usa_cuenta = CuentaBancaria.where(cuenta_contable_id: cuenta.id)
        .or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta.id)).exists?
      raise ErrorOperacion, 'Una cuenta bancaria solo se admite como origen histórico de un cobro vinculado.' if banco_usa_cuenta && !tender
      if tender && cuenta.id.to_s != (tender.is_a?(ChequeRecibido) ? tender.cuenta_transitoria_id : tender.cuenta_contable_id).to_s
        raise ErrorOperacion, 'La cuenta de contrapartida no coincide con la cuenta bancaria snapshot del tender.'
      end
      cuenta
    end

    def bloquear_y_validar_cuenta!(cuenta)
      raise ErrorOperacion, 'La cuenta de contrapartida no existe.' unless cuenta
      cuenta = CuentaContable.includes(:cuenta_control, :grupo_cuenta).find(cuenta.id)
      control = cuenta.cuenta_control
      unless cuenta.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.cuenta_control_id.present? &&
          control&.estado? && control.is_control && control.id == cuenta.cuenta_control_id && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise ErrorOperacion, 'La cuenta de contrapartida debe ser una cuenta auxiliar real activa con cuenta control activa.'
      end
      [cuenta, control]
    end

    def validar_cuenta_snapshot!(cuenta, control, control_id_previo)
      unless cuenta.estado? && cuenta.is_control == false && cuenta.tipo == 'R' &&
          cuenta.cuenta_control_id.to_s == control_id_previo.to_s && control&.estado? && control.is_control &&
          control.id.to_s == control_id_previo.to_s && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise ErrorOperacion, 'La cuenta de contrapartida cambió o dejó de ser elegible durante la liquidación.'
      end
    end

    def validar_cuenta_bancaria_snapshot!(cuenta, control, control_id_previo)
      validar_cuenta_snapshot!(cuenta, control, control_id_previo)
      unless cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 && control.grupo_cuenta&.grupo.to_i == 1
        raise ErrorOperacion, 'La cuenta bancaria dejó de ser auxiliar de activo del grupo 1.'
      end
    end

    def validar_cuenta_bancaria!(banco, deposito)
      unless banco&.estado? && banco.divisa_id.to_s == deposito.divisa_id.to_s
        raise ErrorOperacion, 'La cuenta bancaria debe estar activa y usar exactamente la divisa del depósito.'
      end
      cuenta, control = bloquear_y_validar_cuenta!(banco.cuenta_contable)
      unless cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 && control.grupo_cuenta&.grupo.to_i == 1
        raise ErrorOperacion, 'La cuenta contable bancaria debe ser auxiliar de activo del grupo 1.'
      end
      [cuenta, control]
    end

    def validar_importes!(deposito, origen_config:, fecha:, tasa_manual: nil, diagnostico: false, tender_recibo_divisa: nil)
      monetario = snapshot_monetario_deposito!(deposito)
      unless monetario[:es_moneda_funcional]
        return validar_importes_fx!(deposito, origen_config, fecha, tasa_manual, diagnostico: diagnostico,
          tender_recibo_divisa: tender_recibo_divisa)
      end
      monto = decimal_positivo!(monetario[:importe_divisa], 'El monto del depósito')
      tasa = decimal_positivo!(monetario[:tasa], 'La tasa del depósito')
      funcional = decimal_positivo!(monetario[:importe_funcional], 'El monto funcional del depósito')
      esperado = (monto * tasa).round(6, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, 'El importe funcional del depósito no coincide con monto × tasa guardados.' unless funcional.round(6, BigDecimal::ROUND_HALF_UP) == esperado
      { monto_banco_funcional: esperado, monto_origen_funcional: esperado,
        monto_divisa: monto.round(6, BigDecimal::ROUND_HALF_UP), tasa: tasa.round(10, BigDecimal::ROUND_HALF_UP),
        diferencia_funcional: BigDecimal('0'), evidencia_por_rol: nil, snapshot: nil }
    end

    def validar_importes_fx!(deposito, origen_config, fecha, tasa_manual, diagnostico: false, tender_recibo_divisa: nil)
      unless origen_config&.fuente_tasa_fx.present? && origen_config&.tratamiento_valor_origen_fx.present? &&
          origen_config.cuenta_ganancia_realizada_fx.present? && origen_config.cuenta_perdida_realizada_fx.present?
        raise ErrorOperacion, 'La configuración vigente no contiene una política FX completa para liquidar depósitos en moneda extranjera.'
      end
      monetario = snapshot_monetario_deposito!(deposito)
      if tender_recibo_divisa
        raise ErrorOperacion, 'El tender FX no coincide con el snapshot del depósito.' unless
          tender_recibo_divisa.divisa_id.to_s == monetario[:divisa_id].to_s &&
          tender_recibo_divisa.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) == monetario[:importe_divisa].to_d.round(6, BigDecimal::ROUND_HALF_UP)
        monetario = monetario.merge(tasa: tender_recibo_divisa.tasa_aplicada,
          importe_funcional: tender_recibo_divisa.importe_funcional,
          codigo: tender_recibo_divisa.divisa_codigo_snapshot,
          moneda_funcional_id: tender_recibo_divisa.divisa_funcional_id,
          fuente_tasa: 'recibo_fx', fecha_fuente: tender_recibo_divisa.fecha_tasa,
          recibo_ingreso_id: tender_recibo_divisa.recibos_ingreso_id,
          tender_recibo_divisa_id: tender_recibo_divisa.id,
          cuenta_bancaria_origen_id: tender_recibo_divisa.cuenta_bancaria_id,
          cuenta_contable_origen_id: tender_recibo_divisa.cuenta_contable_id)
      end
      monto = decimal_positivo!(monetario[:importe_divisa], 'El monto del depósito').round(6, BigDecimal::ROUND_HALF_UP)
      tasa_origen = tasa_fx_positiva!(monetario[:tasa], 'La tasa histórica del depósito')
      valor_origen = decimal_positivo!(monetario[:importe_funcional], 'El valor funcional histórico del depósito').round(6, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, 'El valor funcional histórico del depósito no coincide con monto × tasa guardados.' unless
        valor_origen == (monto * tasa_origen).round(6, BigDecimal::ROUND_HALF_UP)
      tasa_id = nil
      tasa = case origen_config.fuente_tasa_fx
      when 'snapshot_deposito' then tasa_origen
      when 'tasa_cambio_por_fecha'
        tasas = TasaCambio.where(divisa_id: deposito.divisa_id, fecha_equivalente: fecha).lock.limit(2).to_a
        return { monto_banco_funcional: valor_origen, monto_origen_funcional: valor_origen,
          monto_divisa: monto, tasa: tasa_origen, diferencia_funcional: BigDecimal('0'), evidencia_por_rol: nil, snapshot: nil } if diagnostico && !tasas.one?
        raise ErrorOperacion, 'Debe existir exactamente una tasa de cambio para la divisa y fecha de liquidación.' unless tasas.one?
        tasa_id = tasas.first.id
        tasa_fx_positiva!(tasas.first.valor, 'La tasa de cambio de liquidación')
      when 'captura_manual'
        tasa_fx_positiva!(diagnostico ? tasa_manual.presence || tasa_origen : tasa_manual, 'La tasa manual de liquidación')
      else
        raise ErrorOperacion, 'La fuente de tasa FX publicada para depósitos no está soportada.'
      end
      raise ErrorOperacion, 'La tasa manual solo se admite si la configuración FX vigente seleccionó captura manual.' if
        tasa_manual.present? && origen_config.fuente_tasa_fx != 'captura_manual'
      monto_banco = (monto * tasa).round(6, BigDecimal::ROUND_HALF_UP)
      monto_origen = case origen_config.tratamiento_valor_origen_fx
      when 'conservar_valor_libros' then valor_origen
      when 'reexpresar_a_tasa_liquidacion' then monto_banco
      else raise ErrorOperacion, 'El tratamiento del valor de origen de la política FX no es válido.'
      end
      diferencia = (monto_banco - monto_origen).round(6, BigDecimal::ROUND_HALF_UP)
      unless monetario[:es_moneda_funcional] == false
        raise ErrorOperacion, 'El depósito no conserva un snapshot histórico que identifique su divisa como extranjera.'
      end
      codigo = monetario[:codigo].presence
      raise ErrorOperacion, 'La divisa del depósito no conserva un código o nombre para el snapshot.' if codigo.blank?
      fuente_evidencia = 'deposito_fx'
      fecha_origen = tender_recibo_divisa ? tender_recibo_divisa.fecha_tasa : deposito.fecha_equivalente
      evidencia = {
        'banco_deposito' => { divisa_id: monetario[:divisa_id], es_moneda_funcional_snapshot: false,
          tasa_cambio_id: tasa_id, divisa_codigo_snapshot: codigo, importe_divisa: monto,
          tasa_aplicada: tasa, fecha_tasa: (origen_config.fuente_tasa_fx == 'snapshot_deposito' ? (tender_recibo_divisa ? tender_recibo_divisa.fecha_tasa : deposito.fecha_equivalente) : fecha), fuente_tasa: 'deposito_fx',
          recibo_ingreso_id: tender_recibo_divisa&.recibos_ingreso_id, tender_recibo_divisa_id: tender_recibo_divisa&.id,
          cuenta_bancaria_origen_id: tender_recibo_divisa&.cuenta_bancaria_id, cuenta_contable_origen_id: tender_recibo_divisa&.cuenta_contable_id },
        'cuenta_contrapartida_deposito' => { divisa_id: monetario[:divisa_id], es_moneda_funcional_snapshot: false,
          tasa_cambio_id: nil, divisa_codigo_snapshot: codigo, importe_divisa: monto,
          tasa_aplicada: (origen_config.tratamiento_valor_origen_fx == 'conservar_valor_libros' ? tasa_origen : tasa),
          fecha_tasa: (origen_config.tratamiento_valor_origen_fx == 'conservar_valor_libros' ? fecha_origen : fecha),
          fuente_tasa: fuente_evidencia, recibo_ingreso_id: tender_recibo_divisa&.recibos_ingreso_id,
          tender_recibo_divisa_id: tender_recibo_divisa&.id }
      }
      snapshot = { divisa_id: monetario[:divisa_id], divisa_codigo: codigo, es_moneda_funcional_snapshot: false, importe_divisa: monto,
        tasa_origen: tasa_origen, valor_origen_funcional: valor_origen, fuente_tasa: origen_config.fuente_tasa_fx,
        tasa_cambio_id: tasa_id, tasa_liquidacion: tasa, fecha_tasa: fecha.iso8601,
        tratamiento_valor_origen: origen_config.tratamiento_valor_origen_fx,
        valor_liquidacion_funcional: monto_banco, valor_origen_posteado_funcional: monto_origen,
        diferencia_funcional: diferencia, cuenta_ganancia_realizada_id: origen_config.cuenta_ganancia_realizada_fx_id,
        cuenta_perdida_realizada_id: origen_config.cuenta_perdida_realizada_fx_id,
        moneda_funcional_id: monetario[:moneda_funcional_id] || Divisa.find_by!(estado: true, is_principal: true).id,
        atestacion_monetaria_deposito_id: monetario[:atestacion_id],
        fuente_tasa_origen: monetario[:fuente_tasa], referencia_evidencia_origen: monetario[:referencia_evidencia],
        recibo_ingreso_id: monetario[:recibo_ingreso_id], tender_recibo_divisa_id: monetario[:tender_recibo_divisa_id],
        cuenta_bancaria_origen_id: monetario[:cuenta_bancaria_origen_id], cuenta_contable_origen_id: monetario[:cuenta_contable_origen_id],
        roles: evidencia }
      { monto_banco_funcional: monto_banco, monto_origen_funcional: monto_origen,
        monto_divisa: monto, tasa: tasa, diferencia_funcional: diferencia,
        evidencia_por_rol: evidencia, snapshot: snapshot }
    end

    def configuracion_vigente!(fecha)
      fecha = fecha.to_date
      config = ::ConfiguracionLiquidacionDeposito.where('publicada_at IS NOT NULL AND vigente_desde <= ?', fecha)
        .order(vigente_desde: :desc, version: :desc).lock.first
      raise ErrorOperacion, 'No existe una configuración de liquidación de depósitos vigente para esa fecha.' unless config
      config.lock!
      config
    end

    def validar_plantilla!(plantilla, fx: false)
      lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a
      roles = lineas.index_by(&:rol_contable_semantico)
      if fx
        requeridos = %w[banco_deposito cuenta_contrapartida_deposito]
        unless roles.keys.compact.include?(requeridos[0]) && roles.keys.compact.include?(requeridos[1]) &&
            roles['banco_deposito']&.importe_key == 'total' && roles['cuenta_contrapartida_deposito']&.importe_key == 'valor_funcional_origen_fx'
          raise ErrorOperacion, 'La plantilla FX debe usar total para el banco y valor_funcional_origen_fx para la contrapartida.'
        end
        diferencias = roles.keys.compact & %w[ganancia_realizada perdida_realizada]
        raise ErrorOperacion, 'La plantilla FX requiere una línea omitible para cada lado de diferencia realizada.' unless diferencias.sort == %w[ganancia_realizada perdida_realizada].sort
        diferencias.each do |rol|
          linea = roles[rol]
          unless linea.selector_tipo == 'cuenta_politica_fx' && linea.importe_key == 'ganancia_perdida_realizada' && linea.omitir_si_cero
            raise ErrorOperacion, 'Las diferencias FX requieren líneas omitibles resueltas desde la política publicada.'
          end
        end
        return true
      end
      unless lineas.length == 2 && roles.keys.compact.sort == %w[banco_deposito cuenta_contrapartida_deposito].sort
        raise ErrorOperacion, 'La plantilla del depósito debe contener exactamente los roles banco y contrapartida.'
      end
      true
    end

    def validar_cuentas_diferencias_fx!(origen_config)
      ids = [origen_config&.cuenta_ganancia_realizada_fx_id, origen_config&.cuenta_perdida_realizada_fx_id]
      raise ErrorOperacion, 'La política FX requiere dos cuentas nominales explícitas y distintas.' if ids.any?(&:blank?) || ids.uniq.length != 2
      cuentas = CuentaContable.where(id: ids).order(:id).lock.to_a.index_by(&:id)
      ids.each do |id|
        cuenta = cuentas[id]
        unless cuenta&.estado? && !cuenta.is_control && cuenta.tipo == TipoGrupo.nominal
          raise ErrorOperacion, 'Las cuentas de diferencias FX deben seguir activas y ser auxiliares nominales posteables.'
        end
      end
      cuentas
    end

    def validar_fecha_liquidacion!(deposito, fecha)
      origen = deposito.fecha_equivalente&.to_date
      raise ErrorOperacion, 'El depósito no tiene una fecha efectiva válida.' unless origen
      raise ErrorOperacion, 'La fecha de liquidación no puede ser anterior a la fecha del depósito.' if fecha < origen
      raise ErrorOperacion, 'La fecha de liquidación no puede ser futura; registre la fecha efectiva del depósito ya liquidado.' if fecha > Date.current
    end

    def validar_asiento_original!(liquidacion)
      evento = ContabilizacionAutomatica.lock.find_by(id: liquidacion.contabilizacion_automatica_id)
      asiento = CabezaAsientoContable.lock.find_by(id: liquidacion.cabeza_asiento_contable_id)
      unless evento&.procesada_historicamente? && evento.estado == 'procesada' && evento.cabeza_asiento_contable_id == asiento&.id &&
          evento.evento_key == liquidacion.plantilla_key && evento.origen_type == 'Deposito' &&
          evento.origen_id.to_s == liquidacion.deposito_id.to_s && evento.fecha.to_date == liquidacion.fecha_liquidacion &&
          evento.plantilla_key == liquidacion.plantilla_key && evento.plantilla_version == liquidacion.plantilla_version
        raise ErrorOperacion, 'La liquidación no tiene el evento contable procesado exacto.'
      end
      unless asiento&.estado? && asiento.is_validated? && asiento.fecha_equivalente&.to_date == liquidacion.fecha_liquidacion
        raise ErrorOperacion, 'El asiento original debe estar activo, validado y con la fecha de liquidación.'
      end
      detalles = asiento.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).to_a
      fx = liquidacion.snapshot_monetario.present?
      raise ErrorOperacion, 'El asiento original no contiene exactamente dos líneas.' unless fx || detalles.length == 2
      raise ErrorOperacion, 'El asiento original FX debe contener entre dos y cuatro líneas.' if fx && !(2..4).cover?(detalles.length)
      roles = detalles.index_by(&:rol_contable)
      banco = roles['banco_deposito']
      contrapartida = roles['cuenta_contrapartida_deposito']
      importe = decimal(liquidacion.monto_funcional)
      source_bank_id = (liquidacion.snapshot_monetario || {}).with_indifferent_access[:cuenta_bancaria_origen_id]
      lineas_identidad_validas = [banco, contrapartida].all? do |detalle|
        detalle && detalle.origen_type == 'Deposito' && detalle.origen_id.to_s == liquidacion.deposito_id.to_s &&
          detalle.entidad_type == 'CuentaBancaria' &&
          detalle.entidad_id.to_s == (detalle == contrapartida && source_bank_id.present? ? source_bank_id : liquidacion.cuenta_bancaria_id).to_s &&
          detalle.tercero_type.nil? && detalle.tercero_id.nil? && detalle.origen_detalle_type.nil? &&
          detalle.origen_detalle_id.nil? && detalle.forma_pago.nil? && detalle.cuenta_comun == false
      end
      unless banco && contrapartida && lineas_identidad_validas && banco.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_banco_id &&
        banco.cuenta_contable_control_id == liquidacion.cuenta_control_banco_id &&
        contrapartida.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_contrapartida_id &&
        contrapartida.cuenta_contable_control_id == liquidacion.cuenta_control_contrapartida_id &&
        decimal(banco.valor_debito) == importe && decimal(banco.valor_credito).zero? &&
        (fx ? validar_lineas_fx_historicas?(liquidacion, roles, importe) :
          decimal(contrapartida.valor_credito) == importe && decimal(contrapartida.valor_debito).zero?)
        raise ErrorOperacion, 'Las líneas del asiento original no coinciden con las cuentas y el importe históricos del depósito.'
      end
      asiento
    end

    def validar_lineas_fx_historicas?(liquidacion, roles, importe_banco)
      snapshot = liquidacion.snapshot_monetario.with_indifferent_access
      importe_origen = decimal(snapshot[:valor_origen_posteado_funcional])
      diferencia = decimal(snapshot[:diferencia_funcional])
      contrapartida = roles['cuenta_contrapartida_deposito']
      return false unless contrapartida && decimal(contrapartida.valor_credito) == importe_origen &&
        decimal(contrapartida.valor_debito).zero? && contrapartida.evidencia_moneda_detalle_asiento.present? &&
        roles['banco_deposito']&.evidencia_moneda_detalle_asiento.present?
      esperados = %w[banco_deposito cuenta_contrapartida_deposito]
      if diferencia.positive?
        detalle = roles['ganancia_realizada']
        return false unless detalle && decimal(detalle.valor_credito) == diferencia && decimal(detalle.valor_debito).zero? &&
          detalle.cuenta_contable_auxiliar_id.to_s == snapshot[:cuenta_ganancia_realizada_id].to_s
        esperados << 'ganancia_realizada'
      elsif diferencia.negative?
        detalle = roles['perdida_realizada']
        return false unless detalle && decimal(detalle.valor_debito) == diferencia.abs && decimal(detalle.valor_credito).zero? &&
          detalle.cuenta_contable_auxiliar_id.to_s == snapshot[:cuenta_perdida_realizada_id].to_s
        esperados << 'perdida_realizada'
      end
      roles.keys.sort == esperados.sort && importe_banco == decimal(snapshot[:valor_liquidacion_funcional])
    end

    def propuesta_reversa!(liquidacion, asiento, fecha, motivo)
      detalles = asiento.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).to_a
      lineas = detalles.map.with_index do |detalle, index|
        validar_detalle_historico!(detalle)
        linea = { orden: index + 1, cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id, valor_debito: detalle.valor_credito,
          valor_credito: detalle.valor_debito, cuenta_comun: detalle.cuenta_comun,
          tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id,
          entidad_type: detalle.entidad_type, entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago,
          rol_contable: detalle.rol_contable, origen_type: 'LiquidacionDeposito', origen_id: liquidacion.id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id }
        if (evidencia = detalle.evidencia_moneda_detalle_asiento)
          linea[:plantilla_linea_id] = evidencia.linea_plantilla_asiento_automatico_id
          linea[:evidencia_moneda] = { divisa_id: evidencia.divisa_id,
            es_moneda_funcional_snapshot: evidencia.es_moneda_funcional_snapshot, tasa_cambio_id: evidencia.tasa_cambio_id,
            divisa_codigo_snapshot: evidencia.divisa_codigo_snapshot, importe_divisa: evidencia.importe_divisa,
            tasa_aplicada: evidencia.tasa_aplicada, fecha_tasa: evidencia.fecha_tasa, fuente_tasa: 'reversa' }
        end
        linea
      end
      identidad = { evento_key: REVERSA_EVENTO, origen_type: 'LiquidacionDeposito', origen_id: liquidacion.id, revision: 1 }
      propuesta = { **identidad, plantilla_key: liquidacion.plantilla_key, plantilla_version: liquidacion.plantilla_version,
        fecha: fecha, total_debito: detalles.sum { |detalle| decimal(detalle.valor_credito) },
        total_credito: detalles.sum { |detalle| decimal(detalle.valor_debito) }, lineas: lineas }
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      propuesta
    end

    def validar_detalle_historico!(detalle)
      auxiliar = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
      control = CuentaContable.find_by(id: detalle.cuenta_contable_control_id)
      unless auxiliar&.estado? && !auxiliar.is_control && auxiliar.cuenta_control_id == control&.id && control&.estado? && control.is_control
        raise ErrorOperacion, 'Una cuenta histórica del asiento original ya no es válida para reversar.'
      end
    end

    def contabilizacion_procesada!(evento_key, origen_type, origen_id, propuesta, asiento)
      evento = ContabilizacionAutomatica.lock.find_by!(idempotency_key: propuesta.fetch(:idempotency_key))
      unless evento.estado == 'procesada' && evento.procesado_at.present? && evento.evento_key == evento_key &&
          evento.origen_type == origen_type && evento.origen_id.to_s == origen_id.to_s &&
          evento.fingerprint == propuesta.fetch(:fingerprint) && evento.cabeza_asiento_contable_id == asiento.id &&
          asiento.estado? && asiento.is_validated?
        raise ErrorOperacion, 'El posting no quedó procesado con la identidad esperada.'
      end
      evento
    end

    def fecha_reversa!(liquidacion)
      original = liquidacion.fecha_liquidacion
      case liquidacion.politica_fecha_reversa_snapshot
      when 'periodo_original' then original
      when 'siguiente_periodo_abierto'
        fecha = original.next_month.beginning_of_month
        120.times do
          begin
            PeriodoFiscal.with_open_period_for!(fecha)
            return fecha
          rescue PeriodoFiscal::PeriodoCerradoError
            fecha = fecha.next_month.beginning_of_month
          end
        end
        raise ErrorOperacion, 'No se encontró un período abierto posterior para la reversa.'
      else
        raise ErrorOperacion, 'La política histórica de reversa del depósito no es válida.'
      end
    end

    def serializar_origen(deposito, liquidacion)
      atestacion = deposito.atestacion_monetaria
      origen = liquidacion&.origen_configuracion_liquidacion_deposito
      unless origen
        origen = ::ConfiguracionLiquidacionDeposito.includes(:origenes)
          .where('publicada_at IS NOT NULL AND vigente_desde <= ?', (deposito.fecha_equivalente || Date.current).to_date)
          .order(vigente_desde: :desc, version: :desc).first&.origenes&.find_by(tipo_origen: deposito.tipo_origen)
      end
      cuenta = liquidacion&.cuenta_contable_contrapartida ||
        (origen&.modo_contrapartida == 'cuenta_fija' ? origen.cuenta_contable : deposito.cuenta_contable_contrapartida)
      { tipo: deposito.tipo_origen, modo_contrapartida: liquidacion&.modo_contrapartida_snapshot || origen&.modo_contrapartida,
        cuenta_contable: serializar_cuenta(cuenta),
        recibo: liquidacion&.recibo_ingreso && { id: liquidacion.recibo_ingreso.id,
          numero: liquidacion.recibo_ingreso.numero_recibo, fecha: liquidacion.recibo_ingreso.fecha_equivalente&.to_date&.iso8601,
          cliente_id: liquidacion.recibo_ingreso.cliente_id },
        tender_recibo_divisa: liquidacion&.tender_recibo_divisa && { id: liquidacion.tender_recibo_divisa.id,
          cuenta_bancaria_id: liquidacion.tender_recibo_divisa.cuenta_bancaria_id,
          cuenta_contable_id: liquidacion.tender_recibo_divisa.cuenta_contable_id,
          divisa_id: liquidacion.tender_recibo_divisa.divisa_id,
          divisa_codigo: liquidacion.tender_recibo_divisa.divisa_codigo_snapshot,
          importe_divisa: liquidacion.tender_recibo_divisa.importe_divisa,
          tasa: liquidacion.tender_recibo_divisa.tasa_aplicada,
          importe_funcional: liquidacion.tender_recibo_divisa.importe_funcional },
        atestacion_monetaria: atestacion && { id: atestacion.id, moneda_funcional_id: atestacion.moneda_funcional_id,
          es_moneda_funcional: atestacion.es_moneda_funcional_snapshot, divisa_id: atestacion.divisa_id,
          divisa_codigo: atestacion.divisa_codigo_snapshot, fuente_tasa: atestacion.fuente_tasa,
          referencia_evidencia: atestacion.referencia_evidencia, motivo: atestacion.motivo, atestada_at: atestacion.atestada_at.iso8601 },
        politica_fx: origen && { fuente_tasa: origen.fuente_tasa_fx,
          tratamiento_valor_origen: origen.tratamiento_valor_origen_fx,
          cuenta_ganancia_realizada: serializar_cuenta(origen.cuenta_ganancia_realizada_fx),
          cuenta_perdida_realizada: serializar_cuenta(origen.cuenta_perdida_realizada_fx) } }
    end

    def serializar_liquidacion(liquidacion)
      return nil unless liquidacion
      { id: liquidacion.id, fecha_efectiva: liquidacion.fecha_liquidacion.iso8601,
        monto_funcional: liquidacion.monto_funcional, monto_divisa: liquidacion.monto_divisa,
        tasa_aplicada: liquidacion.tasa_aplicada, divisa_codigo: liquidacion.divisa_codigo_snapshot,
        evidencia_bancaria: liquidacion.evidencia_bancaria,
        cuenta_bancaria: { id: liquidacion.cuenta_bancaria_id, descripcion: liquidacion.cuenta_bancaria&.descripcion,
          numero_cuenta: liquidacion.cuenta_bancaria&.numero_cuenta, label: liquidacion.cuenta_bancaria&.info_completa },
        cuenta_contable_banco: serializar_cuenta(liquidacion.cuenta_contable_banco),
        cuenta_contable_contrapartida: serializar_cuenta(liquidacion.cuenta_contable_contrapartida),
        configuracion_version: liquidacion.configuracion_liquidacion_deposito&.version,
        plantilla_key: liquidacion.plantilla_key, plantilla_version: liquidacion.plantilla_version,
        snapshot_monetario: liquidacion.snapshot_monetario,
        contabilizacion_automatica_id: liquidacion.contabilizacion_automatica_id,
        cabeza_asiento_contable_id: liquidacion.cabeza_asiento_contable_id,
        evento_id: liquidacion.contabilizacion_automatica_id, asiento_id: liquidacion.cabeza_asiento_contable_id,
        reversion: serializar_reversion(liquidacion.reversion) }
    end

    def serializar_reversion(reversion)
      return nil unless reversion
      { id: reversion.id, fecha_efectiva: reversion.fecha_efectiva.iso8601, motivo: reversion.motivo,
        evidencia_reverso_bancario: reversion.evidencia_reverso_bancario,
        snapshot_monetario: reversion.snapshot_monetario,
        contabilizacion_automatica_id: reversion.contabilizacion_automatica_id,
        cabeza_asiento_contable_id: reversion.cabeza_asiento_contable_id }
    end

    def serializar_cuentas_auxiliares
      CuentaContable.where(estado: true, tipo: 'R', is_control: false).includes(:cuenta_control).order(:codigo).filter_map do |cuenta|
        next unless cuenta.cuenta_control&.estado? && cuenta.cuenta_control.is_control && cuenta.cuenta_control_id == cuenta.cuenta_control.id
        serializar_cuenta(cuenta)
      end
    end

    def cheques_vinculables(deposito)
      return [] unless ConfiguracionChequesRecibidos.habilitada?
      return [] unless deposito.tipo_origen == 'cobro_vinculado' && deposito.es_moneda_funcional_snapshot == true
      ChequeRecibido.joins(:recibos_ingreso).where(recibos_ingresos: { estado: true }, monto: deposito.monto)
        .where.not(id: LiquidacionDeposito.where.not(cheque_recibido_id: nil).select(:cheque_recibido_id))
        .order(id: :desc).limit(100).filter_map do |cheque|
          begin
            ChequesRecibidos.validar_vinculo!(cheque_id: cheque.id, recibo_id: nil, deposito: deposito)
            ChequesRecibidos.serializar(cheque)
          rescue ChequesRecibidos::Error
            nil
          end
        end
    end

    def tenders_vinculables(deposito)
      return [] unless deposito.es_moneda_funcional_snapshot == false && deposito.divisa_id.present?
      codigo_divisa = snapshot_monetario_deposito!(deposito)[:codigo].to_s
      return [] if codigo_divisa.blank?

      TenderReciboDivisa.includes(:recibos_ingreso, :cuenta_bancaria, :cuenta_contable, :divisa)
        .where(divisa_id: deposito.divisa_id)
        .where(importe_divisa: deposito.monto)
        .order(id: :desc).limit(100).filter_map do |tender|
          recibo = tender.recibos_ingreso
          next unless recibo&.estado == true && recibo.reversion_contable.nil? &&
            recibo.contabilizacion_automatica_procesada&.procesada_historicamente? &&
            tender.cuenta_bancaria_id.to_s != deposito.cuenta_bancaria_id.to_s &&
          !LiquidacionDeposito.where(tender_recibo_divisa_id: tender.id).exists? &&
            tender.cuenta_contable_id.to_s != deposito.cuenta_bancaria&.cuenta_contable_id.to_s &&
            tender_fx_snapshot?(tender) &&
            tender.divisa_codigo_snapshot.to_s == codigo_divisa &&
            tender.fecha_tasa.present? && tender.importe_funcional.present? && tender_posting_coincide?(tender, recibo)

          { recibo_ingreso_id: recibo.id, recibo_numero: recibo.numero_recibo,
            fecha: recibo.fecha_equivalente&.to_date&.iso8601, cliente_id: recibo.cliente_id,
            tender_recibo_divisa_id: tender.id, divisa_id: tender.divisa_id,
            divisa_codigo: tender.divisa_codigo_snapshot, importe_divisa: tender.importe_divisa,
            tasa: tender.tasa_aplicada, importe_funcional: tender.importe_funcional,
            banco_origen: { id: tender.cuenta_bancaria_id, descripcion: tender.cuenta_bancaria&.info_completa },
            cuenta_contable_origen: serializar_cuenta(tender.cuenta_contable),
            cuenta_bancaria_origen_id: tender.cuenta_bancaria_id }
        end
    end

    def tender_fx_snapshot?(tender)
      tender.divisa_id.present? && tender.divisa_funcional_id.present? &&
        tender.divisa_id.to_s != tender.divisa_funcional_id.to_s &&
        tender.divisa_codigo_snapshot.present? && tender.divisa_funcional_codigo_snapshot.present? &&
        tender.divisa_codigo_snapshot.to_s != tender.divisa_funcional_codigo_snapshot.to_s
    end

    def tender_posting_coincide?(tender, recibo)
      evento = recibo.contabilizacion_automatica_procesada
      asiento = evento&.cabeza_asiento_contable
      return false unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?

      detalles = asiento.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento)
        .where(rol_contable: 'banco_recibo_fx', cuenta_contable_auxiliar_id: tender.cuenta_contable_id).to_a
      detalles.one? && detalles.first.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP) == tender.importe_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
        detalles.first.valor_credito.to_d.zero? && detalles.first.evidencia_moneda_detalle_asiento&.then { |e|
          e.fuente_tasa == 'recibo_fx' && e.divisa_id.to_s == tender.divisa_id.to_s &&
            e.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) == tender.importe_divisa.to_d.round(6, BigDecimal::ROUND_HALF_UP) &&
            e.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) == tender.tasa_aplicada.to_d.round(10, BigDecimal::ROUND_HALF_UP) &&
            e.fecha_tasa.to_date == tender.fecha_tasa.to_date
        }
    end

    def serializar_cuenta(cuenta)
      cuenta && { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label }
    end

    def validar_actor_y_clave!(actor, request_key)
      raise ErrorOperacion, 'Debe iniciar sesión.' unless actor&.persisted?
      key = request_key.to_s.strip
      raise ErrorOperacion, 'La clave idempotente es obligatoria y no debe superar 200 caracteres.' if key.blank? || key.length > 200
    end

    def texto_obligatorio!(value, label, max)
      text = value.to_s.strip
      raise ErrorOperacion, "#{label} es obligatoria y no debe superar #{max} caracteres." if text.blank? || text.length > max
      text
    end

    def parse_fecha!(value)
      Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError, Date::Error
      raise ErrorOperacion, 'La fecha debe ser válida y usar formato YYYY-MM-DD.'
    end

    def decimal_positivo!(value, label)
      result = decimal(value)
      raise ErrorOperacion, "#{label} debe ser positivo." unless result.finite? && result.positive?
      result
    rescue ArgumentError, TypeError
      raise ErrorOperacion, "#{label} no es válido."
    end

    def tasa_fx_positiva!(value, label)
      tasa = decimal_positivo!(value, label)
      redondeada = tasa.round(10, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, "#{label} debe tener como máximo 10 decimales." unless tasa == redondeada
      redondeada
    end

    def decimal(value)
      value.nil? ? BigDecimal('0') : BigDecimal(value.to_s)
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'El importe guardado no es numérico.'
    end

    def es_moneda_funcional_snapshot(deposito)
      snapshot_monetario_deposito!(deposito)[:es_moneda_funcional]
    end

    def snapshot_monetario_deposito!(deposito)
      if [true, false].include?(deposito.es_moneda_funcional_snapshot) && deposito.divisa_codigo_snapshot.present?
        return { es_moneda_funcional: deposito.es_moneda_funcional_snapshot, divisa_id: deposito.divisa_id,
          codigo: deposito.divisa_codigo_snapshot, importe_divisa: deposito.monto, tasa: deposito.tasa,
          importe_funcional: deposito.monto_local, moneda_funcional_id: nil, atestacion_id: nil }
      end
      atestacion = deposito.atestacion_monetaria
      raise ErrorOperacion, 'El depósito legacy requiere revisión manual: no tiene snapshot ni atestación monetaria con evidencia.' unless atestacion
      { es_moneda_funcional: atestacion.es_moneda_funcional_snapshot, divisa_id: atestacion.divisa_id,
        codigo: atestacion.divisa_codigo_snapshot, importe_divisa: atestacion.importe_divisa,
        tasa: atestacion.tasa_aplicada, importe_funcional: atestacion.importe_funcional,
        moneda_funcional_id: atestacion.moneda_funcional_id, atestacion_id: atestacion.id,
        fuente_tasa: atestacion.fuente_tasa, referencia_evidencia: atestacion.referencia_evidencia }
    end

    def fingerprint_liquidacion(deposito, config, origen_config, contraparte_id, fecha, request_key, evidencia, actor,
      tasa_manual = nil, recibo_ingreso_id = nil, tender_recibo_divisa_id = nil, cheque_recibido_id = nil)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        deposito_id: deposito.id, tipo_origen: deposito.tipo_origen,
        banco_id: deposito.cuenta_bancaria_id, divisa_id: deposito.divisa_id,
        monto: deposito.monto, tasa: deposito.tasa, monto_funcional: deposito.monto_local,
        config_id: config&.id, config_version: config&.version, origen_config_id: origen_config&.id,
        contraparte_id: contraparte_id, fecha: fecha, request_key: request_key.to_s.strip,
        recibo_ingreso_id: recibo_ingreso_id.presence, tender_recibo_divisa_id: tender_recibo_divisa_id.presence,
        **(cheque_recibido_id.present? ? { cheque_recibido_id: cheque_recibido_id } : {}),
        evidencia: evidencia.to_s.strip, tasa_manual: tasa_manual.presence,
        politica_fx: origen_config&.attributes&.slice('fuente_tasa_fx', 'tratamiento_valor_origen_fx'), actor_id: actor.id
      })))
    end

    def fingerprint_reversion(liquidacion, fecha, motivo, evidencia, request_key, actor)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        liquidacion_id: liquidacion.id, fecha: fecha, motivo: motivo.to_s.strip,
        evidencia: evidencia.to_s.strip, request_key: request_key.to_s.strip, actor_id: actor.id,
        politica: liquidacion.politica_fecha_reversa_snapshot
      })))
    end
  end
end
