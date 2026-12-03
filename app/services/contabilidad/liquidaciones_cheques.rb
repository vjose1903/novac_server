require 'bigdecimal'
require 'date'
require 'digest'
require 'json'

module Contabilidad
  class LiquidacionesCheques
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'liquidacion-cheque-suplidor'.freeze
    EVENTO = 'liquidacion_suplidor_cheque'.freeze
    EVENTO_REVERSA = 'liquidacion_suplidor_cheque_reversion'.freeze
    ROL_TRANSITO = 'cheque_pendiente_liquidacion'.freeze
    ROL_BANCO = 'banco_cheque_liquidacion'.freeze

    def consultar(cheque:)
      origen = Cheque.includes(:cuenta_bancaria, :pago_factura).find(cheque.id)
      liquidacion = LiquidacionContableCheque.includes(:user, :cuenta_bancaria, :cuenta_contable_banco,
        :cuenta_control_banco, :cuenta_contable_transito, :cuenta_control_transito,
        :contabilizacion_original, :asiento_original, :contabilizacion_automatica,
        :cabeza_asiento_contable, reversion: %i[user contabilizacion_automatica cabeza_asiento_contable])
        .find_by(cheque_id: origen.id)
      diagnosticos = diagnosticos_cheque(origen, liquidacion)
      {
        cheque_id: origen.id,
        estado: if liquidacion
          liquidacion.revertida? ? 'revertido' : 'liquidado'
        elsif origen.estado_liquidacion == 'pendiente_liquidacion'
          'pendiente'
        elsif origen.estado_liquidacion == 'emitido'
          'emitido'
        else
          'sin_estado_contable'
        end,
        elegible: diagnosticos.empty? && liquidacion.nil?,
        diagnosticos: diagnosticos,
        cheque: serializar_cheque(origen),
        liquidacion: serializar_liquidacion(liquidacion),
        reversion: serializar_reversion(liquidacion&.reversion),
        acciones: {
          liquidar_elegible: diagnosticos.empty? && liquidacion.nil?,
          revertir_elegible: liquidacion.present? && !liquidacion.revertida? && diagnosticos_de_reversion(liquidacion).empty?
        }
      }
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'El cheque no existe.'
    end

    def liquidar!(cheque:, fecha_liquidacion:, request_key:, evidencia_bancaria:, actor:)
      validar_actor_y_clave!(actor, request_key)
      fecha = parse_fecha!(fecha_liquidacion)
      evidencia = texto_obligatorio!(evidencia_bancaria, 'La referencia de evidencia bancaria', 500)

      LiquidacionContableCheque.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{cheque.id}")
        origen = Cheque.lock.includes(:cuenta_bancaria, :divisa, :pago_factura).find(cheque.id)
        existente = LiquidacionContableCheque.lock.includes(:reversion).find_by(cheque_id: origen.id)
        if existente
          fingerprint = fingerprint_liquidacion(origen, fecha, evidencia, request_key, actor,
            existente.contabilizacion_original_id, existente.asiento_original_id,
            existente.cuenta_contable_transito_id, existente.cuenta_contable_banco_id,
            existente.plantilla_liquidacion_key, existente.plantilla_liquidacion_version)
          raise ErrorOperacion, 'El cheque ya fue liquidado con una solicitud distinta; no se permite reliquidarlo.' unless
            existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'Solo se pueden liquidar cheques activos del flujo contable.' unless origen.estado?
        raise ErrorOperacion, 'Solo se pueden liquidar cheques en estado pendiente de liquidación.' unless
          origen.estado_liquidacion == 'pendiente_liquidacion'
        validar_fecha_liquidacion!(origen, fecha)
        pago, evento_original, asiento_original, detalle_transito = validar_origen_contable!(origen)
        banco, cuenta_banco, control_banco = validar_banco!(origen)
        transito, control_transito = validar_transito!(detalle_transito)
        plantilla = plantilla_vigente!(fecha)
        PeriodoFiscal.with_open_period_for!(fecha)

        fingerprint = fingerprint_liquidacion(origen, fecha, evidencia, request_key, actor,
          evento_original.id, asiento_original.id, transito.id, cuenta_banco.id, plantilla.key, plantilla.version)
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: EVENTO, origen_type: 'Cheque',
          origen_id: origen.id, revision: 1, importes: { total: decimal!(origen.monto_local) },
          contexto: { cheque: origen, pago_factura: pago, cuenta_bancaria: banco,
            tercero: pago.suplidor, entidad: pago.suplidor, detalle_transito_historico: detalle_transito }
        )
        asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Liquidación del cheque ##{origen.secuencia} a suplidor"
        )
        evento = contabilizacion_procesada!(EVENTO, 'Cheque', origen.id, propuesta, asiento)
        LiquidacionContableCheque.create!(
          cheque: origen, pago_factura: pago, user: actor, fecha_liquidacion: fecha,
          monto_funcional: decimal!(origen.monto_local), evidencia_bancaria: evidencia,
          request_key: request_key.to_s.strip, request_fingerprint: fingerprint,
          cuenta_bancaria: banco, cuenta_contable_banco: cuenta_banco, cuenta_control_banco: control_banco,
          cuenta_contable_transito: transito, cuenta_control_transito: control_transito,
          cuenta_comun_transito: detalle_transito.cuenta_comun == true,
          tercero_transito_type: detalle_transito.tercero_type, tercero_transito_id: detalle_transito.tercero_id,
          entidad_transito_type: detalle_transito.entidad_type, entidad_transito_id: detalle_transito.entidad_id,
          rol_transito: detalle_transito.rol_contable,
          contabilizacion_original: evento_original, asiento_original: asiento_original,
          plantilla_pago_key: evento_original.plantilla_key, plantilla_pago_version: evento_original.plantilla_version,
          plantilla_liquidacion_key: plantilla.key, plantilla_liquidacion_version: plantilla.version,
          contabilizacion_automatica: evento, cabeza_asiento_contable: asiento
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotUnique
      existente = LiquidacionContableCheque.find_by(request_key: request_key.to_s.strip)
      raise ErrorOperacion, 'La liquidación concurrente fue registrada; vuelva a consultar.' unless existente
      raise ErrorOperacion, 'La clave idempotente ya fue utilizada para otro cheque.' unless existente.cheque_id.to_s == cheque.id.to_s
      raise ErrorOperacion, 'La clave idempotente ya fue usada con otros datos.' unless existente.request_fingerprint ==
        fingerprint_liquidacion(cheque, parse_fecha!(fecha_liquidacion), evidencia_bancaria, request_key, actor,
          existente.contabilizacion_original_id, existente.asiento_original_id,
          existente.cuenta_contable_transito_id, existente.cuenta_contable_banco_id,
          existente.plantilla_liquidacion_key, existente.plantilla_liquidacion_version)
      existente
    rescue Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    def revertir!(cheque:, liquidacion_id:, fecha_efectiva:, motivo:, evidencia_reverso_bancario:, request_key:, actor:)
      validar_actor_y_clave!(actor, request_key)
      fecha = parse_fecha!(fecha_efectiva)
      motivo = texto_obligatorio!(motivo, 'El motivo de reversa', 500)
      evidencia = texto_obligatorio!(evidencia_reverso_bancario, 'La referencia bancaria de reversa', 500)

      ReversionLiquidacionContableCheque.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{cheque.id}")
        origen = Cheque.lock.find(cheque.id)
        liquidacion = LiquidacionContableCheque.lock.includes(:contabilizacion_automatica,
          :cabeza_asiento_contable, :reversion).find_by!(id: liquidacion_id, cheque_id: origen.id)
        existente = ReversionLiquidacionContableCheque.lock.find_by(request_key: request_key.to_s.strip)
        if existente
          raise ErrorOperacion, 'La clave de reversa pertenece a otra liquidación.' unless
            existente.liquidacion_contable_cheque_id.to_s == liquidacion.id.to_s
          fingerprint = fingerprint_reversion(liquidacion, fecha, motivo, evidencia, request_key, actor)
          raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'La liquidación ya fue revertida.' if liquidacion.revertida?
        raise ErrorOperacion, 'La fecha de reversa no puede ser anterior a la liquidación ni futura.' if
          fecha < liquidacion.fecha_liquidacion || fecha > Date.current
        PeriodoFiscal.with_open_period_for!(fecha)
        asiento_original = validar_asiento_liquidacion!(liquidacion)
        propuesta = propuesta_reversa(liquidacion, asiento_original, fecha)
        asiento_reverso = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reversa de liquidación del cheque ##{origen.secuencia}: #{motivo}"
        )
        evento = contabilizacion_procesada!(EVENTO_REVERSA, 'LiquidacionContableCheque', liquidacion.id,
          propuesta, asiento_reverso)
        ReversionLiquidacionContableCheque.create!(
          liquidacion_contable_cheque: liquidacion, user: actor, fecha_efectiva: fecha,
          motivo: motivo, evidencia_reverso_bancario: evidencia, request_key: request_key.to_s.strip,
          request_fingerprint: fingerprint_reversion(liquidacion, fecha, motivo, evidencia, request_key, actor),
          contabilizacion_automatica: evento, cabeza_asiento_contable: asiento_reverso
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'No existe la liquidación de cheque que se intenta revertir.'
    rescue ActiveRecord::RecordNotUnique
      existente = ReversionLiquidacionContableCheque.find_by(request_key: request_key.to_s.strip)
      raise ErrorOperacion, 'La reversa concurrente fue registrada; vuelva a consultar.' unless existente
      raise ErrorOperacion, 'La clave de reversa pertenece a otra liquidación.' unless existente.liquidacion_contable_cheque_id.to_s == liquidacion_id.to_s
      raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint ==
        fingerprint_reversion(LiquidacionContableCheque.find(liquidacion_id), parse_fecha!(fecha_efectiva), motivo,
          evidencia, request_key, actor)
      existente
    rescue Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    private

    def diagnosticos_cheque(cheque, liquidacion)
      return [] if liquidacion && !liquidacion.revertida?
      errores = []
      errores << 'El cheque está anulado.' unless cheque.estado?
      errores << 'Solo se liquidan cheques pendientes de suplidor.' unless cheque.estado_liquidacion == 'pendiente_liquidacion'
      errores << 'El cheque ya tiene una liquidación revertida; no se permite volver a liquidarlo.' if liquidacion&.revertida?
      begin
        validar_origen_contable!(cheque)
        validar_banco!(cheque)
        plantilla_vigente!(Date.current)
        raise ErrorOperacion, 'El cheque no tiene una fecha efectiva válida.' unless cheque.fecha_equivalente.present?
      rescue ErrorOperacion, PeriodoFiscal::PeriodoCerradoError => error
        errores << error.message
      end
      errores.compact.uniq
    end

    def diagnosticos_de_reversion(liquidacion)
      errores = []
      begin
        validar_asiento_liquidacion!(liquidacion)
      rescue ErrorOperacion, PeriodoFiscal::PeriodoCerradoError => error
        errores << error.message
      end
      errores
    end

    def validar_origen_contable!(cheque)
      raise ErrorOperacion, 'El cheque no pertenece a un pago de suplidor contabilizado.' unless cheque.pago_factura_id.present? && cheque.pago_factura
      pago = PagoFactura.lock.find(cheque.pago_factura_id)
      raise ErrorOperacion, 'El pago de suplidor está inactivo.' unless pago.estado?
      evento = ContabilizacionAutomatica.lock.find_by(
        evento_key: 'pago_suplidor_cheque', origen_type: 'PagoFactura', origen_id: pago.id, estado: 'procesada'
      )
      asiento = evento&.cabeza_asiento_contable
      unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? &&
          evento.cabeza_asiento_contable_id == asiento.id && evento.plantilla_key == 'pago_suplidor_cheque' &&
          evento.fecha.to_date == pago.fecha_equivalente.to_date
        raise ErrorOperacion, 'El pago no tiene un asiento contable original procesado, activo y validado.'
      end
      raise ErrorOperacion, 'El cheque no coincide con el total contabilizado del pago.' unless decimal!(cheque.monto_local).round(6) == decimal!(pago.total).round(6)
      lineas = asiento.detalles_asientos_contables.order(:id).to_a
      transitos = lineas.select do |linea|
        linea.rol_contable == 'pago_suplidor_cheque' && linea.valor_credito.present? && decimal!(linea.valor_credito).positive?
      end
      raise ErrorOperacion, 'El asiento del pago no tiene una contrapartida acreedora histórica única para el cheque.' unless transitos.one?
      linea = transitos.first
      unless lineas.length >= 2 && linea.origen_type == 'PagoFactura' && linea.origen_id.to_s == pago.id.to_s &&
          decimal!(linea.valor_credito).round(6) == decimal!(cheque.monto_local).round(6) && decimal_cero(linea.valor_debito).zero?
        raise ErrorOperacion, 'La cuenta transitoria histórica no coincide con el total y origen del cheque.'
      end
      [pago, evento, asiento, linea]
    end

    def validar_banco!(cheque)
      banco = CuentaBancaria.lock.includes(:divisa, :cuenta_contable).find_by(id: cheque.cuenta_bancaria_id)
      raise ErrorOperacion, 'La cuenta bancaria del cheque no existe o está inactiva.' unless banco&.estado?
      raise ErrorOperacion, 'El cheque debe estar en moneda funcional.' unless banco.divisa&.estado? && banco.divisa.is_principal && cheque.divisa_id == banco.divisa_id
      cuenta, control = validar_auxiliar!(banco.cuenta_contable)
      unless cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 && control.grupo_cuenta&.grupo.to_i == 1
        raise ErrorOperacion, 'La cuenta contable del banco debe ser una auxiliar de activo del grupo 1.'
      end
      [banco, cuenta, control]
    end

    def validar_transito!(linea)
      cuenta = CuentaContable.lock.includes(:cuenta_control, :grupo_cuenta).find_by(id: linea.cuenta_contable_auxiliar_id)
      auxiliar, control = validar_auxiliar!(cuenta)
      unless auxiliar.origen == 'C' && auxiliar.grupo_cuenta&.grupo.to_i == 2 && control.grupo_cuenta&.grupo.to_i == 2
        raise ErrorOperacion, 'La cuenta de cheques pendientes debe seguir siendo una auxiliar de pasivo del grupo 2.'
      end
      [auxiliar, control]
    end

    def validar_auxiliar!(cuenta)
      raise ErrorOperacion, 'Falta una cuenta contable auxiliar del snapshot.' unless cuenta
      cuenta = CuentaContable.includes(:cuenta_control, :grupo_cuenta).lock.find(cuenta.id)
      control = cuenta.cuenta_control
      unless cuenta.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.cuenta_control_id.present? &&
          control&.estado? && control.is_control && control.id == cuenta.cuenta_control_id &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise ErrorOperacion, 'La cuenta contable debe ser auxiliar real activa con cuenta control activa.'
      end
      [cuenta, control]
    end

    def validar_fecha_liquidacion!(cheque, fecha)
      origen = cheque.fecha_equivalente&.to_date
      raise ErrorOperacion, 'El cheque no tiene una fecha efectiva válida.' unless origen
      raise ErrorOperacion, 'La fecha de liquidación no puede ser anterior a la emisión del cheque ni futura.' if fecha < origen || fecha > Date.current
    end

    def plantilla_vigente!(fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, fecha).lock.to_a
      raise ErrorOperacion, 'No hay una plantilla publicada vigente para liquidar cheques pendientes.' unless plantillas.one?
      plantilla = plantillas.first
      plantilla.validar_completa!
      lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a
      roles = lineas.index_by(&:rol_contable_semantico)
      unless lineas.length == 2 && roles.keys.compact.sort == [ROL_TRANSITO, ROL_BANCO].sort
        raise ErrorOperacion, 'La plantilla de liquidación debe contener exactamente débito a tránsito histórico y crédito al banco.'
      end
      plantilla
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def validar_asiento_liquidacion!(liquidacion)
      evento = ContabilizacionAutomatica.lock.find_by(id: liquidacion.contabilizacion_automatica_id)
      asiento = CabezaAsientoContable.lock.find_by(id: liquidacion.cabeza_asiento_contable_id)
      unless evento&.procesada_historicamente? && evento.estado == 'procesada' &&
          evento.cabeza_asiento_contable_id == asiento&.id && evento.evento_key == EVENTO &&
          evento.origen_type == 'Cheque' && evento.origen_id.to_s == liquidacion.cheque_id.to_s &&
          evento.fecha.to_date == liquidacion.fecha_liquidacion &&
          evento.plantilla_key == liquidacion.plantilla_liquidacion_key &&
          evento.plantilla_version == liquidacion.plantilla_liquidacion_version
        raise ErrorOperacion, 'La liquidación no tiene el evento contable procesado exacto.'
      end
      unless asiento&.estado? && asiento.is_validated? && asiento.fecha_equivalente&.to_date == liquidacion.fecha_liquidacion
        raise ErrorOperacion, 'El asiento original de liquidación debe estar activo, validado y fechado correctamente.'
      end
      detalles = asiento.detalles_asientos_contables.order(:id).to_a
      detalles.each { |detalle| validar_detalle_historico!(detalle) }
      roles = detalles.index_by(&:rol_contable)
      transito, banco = roles[ROL_TRANSITO], roles[ROL_BANCO]
      monto = decimal!(liquidacion.monto_funcional)
      unless detalles.length == 2 && transito && banco && [transito, banco].all? { |d| d.origen_type == 'Cheque' && d.origen_id.to_s == liquidacion.cheque_id.to_s } &&
          transito.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_transito_id &&
          transito.cuenta_contable_control_id == liquidacion.cuenta_control_transito_id &&
          banco.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_banco_id &&
          banco.cuenta_contable_control_id == liquidacion.cuenta_control_banco_id &&
          transito.cuenta_comun == liquidacion.cuenta_comun_transito &&
          transito.tercero_type == liquidacion.tercero_transito_type && transito.tercero_id.to_s == liquidacion.tercero_transito_id.to_s &&
          transito.entidad_type == liquidacion.entidad_transito_type && transito.entidad_id.to_s == liquidacion.entidad_transito_id.to_s &&
          transito.rol_contable == liquidacion.rol_transito &&
          banco.entidad_type == 'CuentaBancaria' && banco.entidad_id.to_s == liquidacion.cuenta_bancaria_id.to_s &&
          banco.tercero_type.nil? && banco.tercero_id.nil? && banco.cuenta_comun == false && banco.forma_pago == 'Cheque' &&
          decimal!(transito.valor_debito).round(6) == monto && decimal_cero(transito.valor_credito).zero? &&
          decimal!(banco.valor_credito).round(6) == monto && decimal_cero(banco.valor_debito).zero?
        raise ErrorOperacion, 'Las líneas del asiento de liquidación no coinciden con los snapshots históricos.'
      end
      asiento
    end

    def propuesta_reversa(liquidacion, asiento, fecha)
      detalles = asiento.detalles_asientos_contables.order(:id).to_a
      lineas = detalles.map.with_index do |detalle, index|
        validar_detalle_historico!(detalle)
        { orden: index + 1, cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id,
          valor_debito: detalle.valor_credito, valor_credito: detalle.valor_debito,
          cuenta_comun: detalle.cuenta_comun, tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id,
          entidad_type: detalle.entidad_type, entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago,
          rol_contable: detalle.rol_contable, origen_type: 'LiquidacionContableCheque', origen_id: liquidacion.id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id }
      end
      identidad = { evento_key: EVENTO_REVERSA, origen_type: 'LiquidacionContableCheque', origen_id: liquidacion.id, revision: 1 }
      construir_propuesta(identidad, liquidacion.plantilla_liquidacion_key, liquidacion.plantilla_liquidacion_version, fecha, lineas)
    end

    def construir_propuesta(identidad, plantilla_key, plantilla_version, fecha, lineas)
      debitos = lineas.sum { |linea| decimal_cero(linea[:valor_debito]) }
      creditos = lineas.sum { |linea| decimal_cero(linea[:valor_credito]) }
      raise ErrorOperacion, 'El asiento automático de reversa debe quedar balanceado.' unless debitos == creditos && debitos.positive?
      propuesta = { **identidad, plantilla_key: plantilla_key, plantilla_version: plantilla_version,
        fecha: fecha, total_debito: debitos, total_credito: creditos, lineas: lineas }
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      propuesta
    end

    def validar_detalle_historico!(detalle)
      auxiliar = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
      control = CuentaContable.find_by(id: detalle.cuenta_contable_control_id)
      unless auxiliar&.estado? && !auxiliar.is_control && auxiliar.cuenta_control_id == control&.id && control&.estado? && control.is_control &&
          auxiliar.grupo_cuenta_id == control.grupo_cuenta_id && auxiliar.tipo == control.tipo && auxiliar.origen == control.origen
        raise ErrorOperacion, 'Una cuenta histórica del asiento de liquidación ya no está activa o cambió su estructura; no puede reversarse.'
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

    def serializar_cheque(cheque)
      { id: cheque.id, secuencia: cheque.secuencia, monto_funcional: cheque.monto_local,
        fecha_emision: cheque.fecha_equivalente&.to_date&.iso8601, estado_liquidacion: cheque.estado_liquidacion,
        cuenta_bancaria: serializar_cuenta_bancaria(cheque.cuenta_bancaria), pago_factura_id: cheque.pago_factura_id }
    end

    def serializar_liquidacion(liquidacion)
      return nil unless liquidacion
      { id: liquidacion.id, fecha_efectiva: liquidacion.fecha_liquidacion.iso8601,
        monto_funcional: liquidacion.monto_funcional, evidencia_bancaria: liquidacion.evidencia_bancaria,
        cuenta_bancaria: serializar_cuenta_bancaria(liquidacion.cuenta_bancaria),
        cuenta_transitoria: serializar_cuenta(liquidacion.cuenta_contable_transito),
        cuenta_contable_banco: serializar_cuenta(liquidacion.cuenta_contable_banco),
        asiento_id: liquidacion.cabeza_asiento_contable_id,
        asiento_original_id: liquidacion.asiento_original_id,
        plantilla_pago_key: liquidacion.plantilla_pago_key, plantilla_pago_version: liquidacion.plantilla_pago_version,
        plantilla_key: liquidacion.plantilla_liquidacion_key, plantilla_version: liquidacion.plantilla_liquidacion_version,
        contabilizacion_automatica_id: liquidacion.contabilizacion_automatica_id,
        creada_por_id: liquidacion.user_id, reversion: serializar_reversion(liquidacion.reversion) }
    end

    def serializar_reversion(reversion)
      return nil unless reversion
      { id: reversion.id, fecha_efectiva: reversion.fecha_efectiva.iso8601, motivo: reversion.motivo,
        evidencia_reverso_bancario: reversion.evidencia_reverso_bancario,
        asiento_id: reversion.cabeza_asiento_contable_id, contabilizacion_automatica_id: reversion.contabilizacion_automatica_id,
        usuario_id: reversion.user_id }
    end

    def serializar_cuenta_bancaria(banco)
      return nil unless banco
      { id: banco.id, descripcion: banco.descripcion, numero_cuenta: banco.numero_cuenta,
        label: banco.respond_to?(:info_completa) ? banco.info_completa : banco.descripcion }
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
      texto = value.to_s.strip
      raise ErrorOperacion, "#{label} es obligatoria y no debe superar #{max} caracteres." if texto.blank? || texto.length > max
      texto
    end

    def parse_fecha!(value)
      Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError, Date::Error
      raise ErrorOperacion, 'La fecha debe ser válida y usar formato YYYY-MM-DD.'
    end

    def decimal!(value)
      resultado = BigDecimal(value.to_s)
      raise ErrorOperacion, 'El importe guardado no es finito.' unless resultado.finite?
      resultado
    rescue ArgumentError, TypeError, FloatDomainError
      raise ErrorOperacion, 'El importe guardado no es numérico.'
    end

    def decimal_cero(value)
      value.nil? ? BigDecimal('0') : decimal!(value)
    end

    def fingerprint_liquidacion(cheque, fecha, evidencia, request_key, actor, evento_id, asiento_id, transito_id, banco_id, plantilla_key, plantilla_version)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        cheque_id: cheque.id, pago_factura_id: cheque.pago_factura_id, monto: cheque.monto_local,
        banco_id: cheque.cuenta_bancaria_id, cuenta_banco_id: banco_id, cuenta_transito_id: transito_id,
        evento_original_id: evento_id, asiento_original_id: asiento_id, fecha: fecha,
        plantilla_liquidacion_key: plantilla_key, plantilla_liquidacion_version: plantilla_version,
        evidencia: evidencia.to_s.strip, request_key: request_key.to_s.strip, actor_id: actor.id
      })))
    end

    def fingerprint_reversion(liquidacion, fecha, motivo, evidencia, request_key, actor)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        liquidacion_id: liquidacion.id, fecha_efectiva: fecha, motivo: motivo.to_s.strip,
        evidencia: evidencia.to_s.strip, request_key: request_key.to_s.strip, actor_id: actor.id,
        asiento_original_id: liquidacion.cabeza_asiento_contable_id
      })))
    end
  end
end
