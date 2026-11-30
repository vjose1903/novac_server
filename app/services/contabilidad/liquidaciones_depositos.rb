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
          anular_elegible: deposito.estado? && (liquidacion.nil? || liquidacion.revertida?)
        },
        opciones: { cuentas_contrapartida: serializar_cuentas_auxiliares }
      }
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'El depósito no existe.'
    end

    def liquidar!(deposito:, fecha_liquidacion:, request_key:, evidencia_bancaria:, cuenta_contrapartida_id: nil, actor:)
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
            fecha, request_key, evidencia, actor)
          raise ErrorOperacion, 'El depósito ya fue liquidado con una solicitud distinta.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'Solo se pueden liquidar depósitos activos.' unless origen.estado?
        raise ErrorOperacion, 'El depósito debe tener un tipo de origen explícito.' if origen.tipo_origen.blank?
        raise ErrorOperacion, 'El origen cobro vinculado está bloqueado hasta implementar la verificación del posting de fondos del recibo.' if origen.tipo_origen == 'cobro_vinculado'

        validar_fecha_liquidacion!(origen, fecha)
        config = configuracion_vigente!(fecha)
        origen_config = config.origenes.lock.find_by(tipo_origen: origen.tipo_origen)
        raise ErrorOperacion, 'El tipo de origen no está habilitado en la configuración vigente.' unless origen_config&.habilitado?
        raise ErrorOperacion, 'El origen de configuración no coincide con el depósito.' unless origen_config.tipo_origen == origen.tipo_origen
        validar_modo_origen!(origen, origen_config, cuenta_contrapartida_id)
        plantilla_key = Contabilidad::ConfiguracionLiquidacionDeposito::EVENTOS.fetch(origen.tipo_origen)
        readiness = Contabilidad::ConfiguracionLiquidacionDeposito.new.readiness(config, fecha).fetch(origen.tipo_origen)
        raise ErrorOperacion, readiness.fetch(:errores).to_sentence unless readiness.fetch(:configurada)
        plantilla = PlantillaAsientoAutomatico.vigente(plantilla_key, fecha).lock.first!
        validar_plantilla!(plantilla)

        banco = CuentaBancaria.lock.includes(:divisa, :cuenta_contable).find(origen.cuenta_bancaria_id)
        cuenta_banco, control_banco = validar_cuenta_bancaria!(banco, origen)
        cuenta_contrapartida = cuenta_para_origen!(origen, origen_config)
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

        monto_funcional, monto_divisa, tasa = validar_importes!(origen)
        PeriodoFiscal.with_open_period_for!(fecha)
        fingerprint = fingerprint_liquidacion(origen, config, origen_config, cuenta_contrapartida.id,
          fecha, request_key, evidencia, actor)
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: plantilla_key,
          origen_type: 'Deposito', origen_id: origen.id, revision: 1,
          importes: { total: monto_funcional },
          contexto: { deposito: origen, cuenta_bancaria: banco, entidad: banco,
            origen_configuracion_liquidacion_deposito: origen_config,
            cuenta_contable_contrapartida_deposito: cuenta_contrapartida }
        )
        asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Liquidación contable del depósito ##{origen.id}"
        )
        evento = contabilizacion_procesada!(plantilla_key, 'Deposito', origen.id, propuesta, asiento)
        LiquidacionDeposito.create!(
          deposito: origen, configuracion_liquidacion_deposito: config,
          origen_configuracion_liquidacion_deposito: origen_config, user: actor, divisa: origen.divisa,
          cuenta_bancaria: banco, cuenta_contable_banco: cuenta_banco, cuenta_control_banco: control_banco,
          cuenta_contable_contrapartida: cuenta_contrapartida, cuenta_control_contrapartida: control_contrapartida,
          contabilizacion_automatica: evento, cabeza_asiento_contable: asiento,
          tipo_origen_snapshot: origen.tipo_origen, modo_contrapartida_snapshot: origen_config.modo_contrapartida,
          fecha_liquidacion: fecha, monto_divisa: monto_divisa, tasa_aplicada: tasa, monto_funcional: monto_funcional,
          divisa_codigo_snapshot: (origen.divisa&.code.presence || origen.divisa&.simbolo.presence || origen.divisa&.nombre).to_s,
          evidencia_bancaria: evidencia,
          politica_fecha_reversa_snapshot: config.politica_fecha_reversa, plantilla_key: plantilla.key,
          plantilla_version: plantilla.version, request_key: request_key.to_s.strip, request_fingerprint: fingerprint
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
        parse_fecha!(fecha_liquidacion), request_key, evidencia_bancaria, actor)
      raise ErrorOperacion, 'La clave idempotente ya fue usada con otros datos.' unless existente.request_fingerprint == huella
      existente
    rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    def revertir!(deposito:, liquidacion_id:, motivo:, evidencia_reverso_bancario:, request_key:, actor:)
      validar_actor_y_clave!(actor, request_key)
      motivo = texto_obligatorio!(motivo, 'El motivo de reversa', 500)
      evidencia = texto_obligatorio!(evidencia_reverso_bancario, 'La referencia bancaria de reversa', 500)

      LiquidacionDeposito.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{deposito.id}")
        origen = Deposito.lock.find(deposito.id)
        liquidacion = LiquidacionDeposito.lock.includes(:contabilizacion_automatica, :cabeza_asiento_contable,
          :cuenta_contable_banco, :cuenta_control_banco, :cuenta_contable_contrapartida,
          :cuenta_control_contrapartida, :reversion).find_by!(id: liquidacion_id, deposito_id: origen.id)
        existente = ReversionLiquidacionDeposito.lock.find_by(request_key: request_key.to_s.strip)
        if existente
          raise ErrorOperacion, 'La clave de reversa pertenece a otra liquidación.' unless existente.liquidacion_deposito_id.to_s == liquidacion.id.to_s
          fingerprint = fingerprint_reversion(liquidacion, existente.fecha_efectiva, motivo, evidencia, request_key, actor)
          raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'Solo se puede revertir un depósito activo.' unless origen.estado?
        raise ErrorOperacion, 'La liquidación ya tiene una reversa.' if liquidacion.revertida?
        fecha = fecha_reversa!(liquidacion)
        PeriodoFiscal.with_open_period_for!(fecha)
        asiento_original = validar_asiento_original!(liquidacion)
        propuesta = propuesta_reversa!(liquidacion, asiento_original, fecha, motivo)
        asiento_reverso = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reversa de liquidación del depósito ##{origen.id}: #{motivo}"
        )
        evento_reverso = contabilizacion_procesada!(REVERSA_EVENTO, 'LiquidacionDeposito', liquidacion.id, propuesta, asiento_reverso)
        ReversionLiquidacionDeposito.create!(
          liquidacion_deposito: liquidacion, user: actor, contabilizacion_automatica: evento_reverso,
          cabeza_asiento_contable: asiento_reverso, fecha_efectiva: fecha, motivo: motivo,
          evidencia_reverso_bancario: evidencia, request_key: request_key.to_s.strip,
          request_fingerprint: fingerprint_reversion(liquidacion, fecha, motivo, evidencia, request_key, actor)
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

    def diagnosticos_deposito(deposito)
      errores = []
      errores << 'El depósito está anulado.' unless deposito.estado?
      errores << 'El depósito no tiene un tipo de origen explícito.' if deposito.tipo_origen.blank?
      errores << 'El origen cobro vinculado no está soportado hasta verificar la cuenta de fondos histórica.' if deposito.tipo_origen == 'cobro_vinculado'
      begin
        banco = deposito.cuenta_bancaria
        errores << 'La cuenta bancaria está inactiva o no usa la divisa del depósito.' unless banco&.estado? && banco.divisa_id == deposito.divisa_id
        validar_cuenta_bancaria!(banco, deposito) if banco
        if deposito.tipo_origen.present? && deposito.tipo_origen != 'cobro_vinculado'
          config = configuracion_vigente!(deposito.fecha_equivalente || Date.current)
          origen_config = config.origenes.find_by(tipo_origen: deposito.tipo_origen)
          errores << 'El tipo de origen no está habilitado en la configuración vigente.' unless origen_config&.habilitado?
          if origen_config&.habilitado?
            plantilla_key = Contabilidad::ConfiguracionLiquidacionDeposito::EVENTOS.fetch(deposito.tipo_origen)
            readiness = Contabilidad::ConfiguracionLiquidacionDeposito.new.readiness(config, deposito.fecha_equivalente || Date.current).fetch(deposito.tipo_origen)
            errores.concat(readiness[:errores]) unless readiness[:configurada]
            validar_modo_origen!(deposito, origen_config, deposito.cuenta_contable_contrapartida_id)
            cuenta_para_origen!(deposito, origen_config)
          end
        end
        validar_importes!(deposito)
      rescue ErrorOperacion => error
        errores << error.message
      end
      errores.compact.uniq
    end

    def validar_modo_origen!(deposito, origen_config, cuenta_id_payload)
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
        raise ErrorOperacion, 'El origen cobro vinculado todavía no puede liquidarse; falta una fuente contable de fondos verificable.'
      else
        raise ErrorOperacion, 'El modo de contrapartida guardado no es válido.'
      end
    end

    def cuenta_para_origen!(deposito, origen_config)
      cuenta = case origen_config.modo_contrapartida
      when 'cuenta_fija' then origen_config.cuenta_contable
      when 'seleccion_documento' then deposito.cuenta_contable_contrapartida
      else
        raise ErrorOperacion, 'Este modo de origen no está disponible para liquidar depósitos.'
      end
      cuenta = bloquear_y_validar_cuenta!(cuenta).first
      banco_usa_cuenta = CuentaBancaria.where(cuenta_contable_id: cuenta.id)
        .or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta.id)).exists?
      raise ErrorOperacion, 'Una cuenta bancaria como contrapartida debe liquidarse mediante Transferencia; no se admite duplicar el asiento en un depósito.' if banco_usa_cuenta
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

    def validar_importes!(deposito)
      unless deposito.divisa&.is_principal == true
        raise ErrorOperacion, 'La liquidación en divisa extranjera está bloqueada hasta conservar una base contable de origen verificable y configurar la política de diferencias cambiarias.'
      end
      monto = decimal_positivo!(deposito.monto, 'El monto del depósito')
      tasa = decimal_positivo!(deposito.tasa, 'La tasa del depósito')
      funcional = decimal_positivo!(deposito.monto_local, 'El monto funcional del depósito')
      esperado = (monto * tasa).round(6, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, 'El importe funcional del depósito no coincide con monto × tasa guardados.' unless funcional.round(6, BigDecimal::ROUND_HALF_UP) == esperado
      [esperado, monto.round(6, BigDecimal::ROUND_HALF_UP), tasa.round(10, BigDecimal::ROUND_HALF_UP)]
    end

    def configuracion_vigente!(fecha)
      fecha = fecha.to_date
      config = ::ConfiguracionLiquidacionDeposito.where('publicada_at IS NOT NULL AND vigente_desde <= ?', fecha)
        .order(vigente_desde: :desc, version: :desc).lock.first
      raise ErrorOperacion, 'No existe una configuración de liquidación de depósitos vigente para esa fecha.' unless config
      config.lock!
      config
    end

    def validar_plantilla!(plantilla)
      lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a
      roles = lineas.index_by(&:rol_contable_semantico)
      unless lineas.length == 2 && roles.keys.compact.sort == %w[banco_deposito cuenta_contrapartida_deposito].sort
        raise ErrorOperacion, 'La plantilla del depósito debe contener exactamente los roles banco y contrapartida.'
      end
      true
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
      detalles = asiento.detalles_asientos_contables.order(:id).to_a
      raise ErrorOperacion, 'El asiento original no contiene exactamente dos líneas.' unless detalles.length == 2
      roles = detalles.index_by(&:rol_contable)
      banco = roles['banco_deposito']
      contrapartida = roles['cuenta_contrapartida_deposito']
      importe = decimal(liquidacion.monto_funcional)
      lineas_identidad_validas = [banco, contrapartida].all? do |detalle|
        detalle && detalle.origen_type == 'Deposito' && detalle.origen_id.to_s == liquidacion.deposito_id.to_s &&
          detalle.entidad_type == 'CuentaBancaria' && detalle.entidad_id.to_s == liquidacion.cuenta_bancaria_id.to_s &&
          detalle.tercero_type.nil? && detalle.tercero_id.nil? && detalle.origen_detalle_type.nil? &&
          detalle.origen_detalle_id.nil? && detalle.forma_pago.nil? && detalle.cuenta_comun == false
      end
      unless banco && contrapartida && lineas_identidad_validas && banco.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_banco_id &&
        banco.cuenta_contable_control_id == liquidacion.cuenta_control_banco_id &&
        contrapartida.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_contrapartida_id &&
        contrapartida.cuenta_contable_control_id == liquidacion.cuenta_control_contrapartida_id &&
        decimal(banco.valor_debito) == importe && decimal(banco.valor_credito).zero? &&
        decimal(contrapartida.valor_credito) == importe && decimal(contrapartida.valor_debito).zero?
        raise ErrorOperacion, 'Las líneas del asiento original no coinciden con las cuentas y el importe históricos del depósito.'
      end
      asiento
    end

    def propuesta_reversa!(liquidacion, asiento, fecha, motivo)
      detalles = asiento.detalles_asientos_contables.order(:id).to_a
      lineas = detalles.map.with_index do |detalle, index|
        validar_detalle_historico!(detalle)
        { orden: index + 1, cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id, valor_debito: detalle.valor_credito,
          valor_credito: detalle.valor_debito, cuenta_comun: detalle.cuenta_comun,
          tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id,
          entidad_type: detalle.entidad_type, entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago,
          rol_contable: detalle.rol_contable, origen_type: 'LiquidacionDeposito', origen_id: liquidacion.id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id }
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
      origen = liquidacion&.origen_configuracion_liquidacion_deposito
      cuenta = liquidacion&.cuenta_contable_contrapartida ||
        (origen&.modo_contrapartida == 'cuenta_fija' ? origen.cuenta_contable : deposito.cuenta_contable_contrapartida)
      { tipo: deposito.tipo_origen, modo_contrapartida: liquidacion&.modo_contrapartida_snapshot || origen&.modo_contrapartida,
        cuenta_contable: serializar_cuenta(cuenta), recibo: nil }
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
        contabilizacion_automatica_id: liquidacion.contabilizacion_automatica_id,
        cabeza_asiento_contable_id: liquidacion.cabeza_asiento_contable_id,
        evento_id: liquidacion.contabilizacion_automatica_id, asiento_id: liquidacion.cabeza_asiento_contable_id,
        reversion: serializar_reversion(liquidacion.reversion) }
    end

    def serializar_reversion(reversion)
      return nil unless reversion
      { id: reversion.id, fecha_efectiva: reversion.fecha_efectiva.iso8601, motivo: reversion.motivo,
        evidencia_reverso_bancario: reversion.evidencia_reverso_bancario,
        contabilizacion_automatica_id: reversion.contabilizacion_automatica_id,
        cabeza_asiento_contable_id: reversion.cabeza_asiento_contable_id }
    end

    def serializar_cuentas_auxiliares
      CuentaContable.where(estado: true, tipo: 'R', is_control: false).includes(:cuenta_control).order(:codigo).filter_map do |cuenta|
        next unless cuenta.cuenta_control&.estado? && cuenta.cuenta_control.is_control && cuenta.cuenta_control_id == cuenta.cuenta_control.id
        serializar_cuenta(cuenta)
      end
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

    def decimal(value)
      value.nil? ? BigDecimal('0') : BigDecimal(value.to_s)
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'El importe guardado no es numérico.'
    end

    def fingerprint_liquidacion(deposito, config, origen_config, contraparte_id, fecha, request_key, evidencia, actor)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        deposito_id: deposito.id, tipo_origen: deposito.tipo_origen,
        banco_id: deposito.cuenta_bancaria_id, divisa_id: deposito.divisa_id,
        monto: deposito.monto, tasa: deposito.tasa, monto_funcional: deposito.monto_local,
        config_id: config&.id, config_version: config&.version, origen_config_id: origen_config&.id,
        contraparte_id: contraparte_id, fecha: fecha, request_key: request_key.to_s.strip,
        evidencia: evidencia.to_s.strip, actor_id: actor.id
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
