require 'bigdecimal'
require 'digest'
require 'json'

module Contabilidad
  class LiquidacionesTransferencias
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'liquidacion-transferencia'.freeze
    EVENTOS = { 'salida' => 'transferencia_salida', 'entrada' => 'transferencia_entrada' }.freeze

    def consultar(transferencia:)
      transferencia = Transferencia.find(transferencia.id) unless transferencia.is_a?(Transferencia) && transferencia.persisted?
      piernas = transferencia.liquidaciones_transferencias.includes(:cuenta_bancaria, :cuenta_contable_banco,
        :cuenta_contable_transito, :configuracion_liquidacion_transferencia, :contabilizacion_automatica,
        :cabeza_asiento_contable, reversion: [:contabilizacion_automatica, :cabeza_asiento_contable]).index_by(&:pierna)
      diagnosticos = diagnosticos_transferencia(transferencia)
      config = piernas.values.first&.configuracion_liquidacion_transferencia
      hay_reversa = piernas.values.any?(&:revertida?)
      diagnosticos << 'La transferencia tiene una pierna revertida y no admite nuevas liquidaciones.' if hay_reversa && diagnosticos.exclude?('La transferencia tiene una pierna revertida y no admite nuevas liquidaciones.')
      salida_elegible = diagnosticos.empty? && !hay_reversa && piernas['salida'].nil?
      entrada_elegible = diagnosticos.empty? && !hay_reversa && piernas['entrada'].nil?
      salida_reversible = transferencia.estado? && piernas['salida'].present? && !piernas['salida'].revertida?
      entrada_reversible = transferencia.estado? && piernas['entrada'].present? && !piernas['entrada'].revertida?
      {
        transferencia_id: transferencia.id,
        estado: estado_transferencia(piernas),
        elegible: salida_elegible || entrada_elegible,
        acciones: { salida_elegible: salida_elegible, entrada_elegible: entrada_elegible,
          salida_reversible: salida_reversible, entrada_reversible: entrada_reversible },
        diagnosticos: diagnosticos,
        configuracion_version: config&.version,
        salida: serializar_liquidacion(piernas['salida']),
        entrada: serializar_liquidacion(piernas['entrada'])
      }
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'La transferencia no existe.'
    end

    def liquidar!(transferencia:, pierna:, fecha_liquidacion:, request_key:, actor:)
      pierna = pierna.to_s
      evento_key = EVENTOS[pierna]
      raise ErrorOperacion, 'La pierna debe ser salida o entrada.' unless evento_key
      validar_actor_y_clave!(actor, request_key)
      fecha = parse_fecha!(fecha_liquidacion)

      Transferencia.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{transferencia.id}")
        origen = Transferencia.lock.find(transferencia.id)
        fingerprint = fingerprint_liquidacion(origen, pierna, fecha, request_key, actor)
        replay = LiquidacionTransferencia.lock.find_by(request_key: request_key.to_s.strip)
        if replay
          raise ErrorOperacion, 'La clave idempotente ya fue usada con otros datos.' unless replay.request_fingerprint == fingerprint
          next replay
        end
        piernas_previas = origen.liquidaciones_transferencias.includes(:reversion).order(:id).lock.to_a
        raise ErrorOperacion, 'La transferencia ya tiene una pierna revertida; no se puede liquidar una pierna nueva.' if piernas_previas.any?(&:revertida?)
        raise ErrorOperacion, "La pierna #{pierna} ya fue liquidada." if piernas_previas.any? { |liquidacion| liquidacion.pierna == pierna }

        bancos = bancos_propios!(origen)
        bancos_bloqueados = bancos.values.map(&:id).sort.index_with { |id| CuentaBancaria.lock.find(id) }
        bancos = { origen: bancos_bloqueados.fetch(bancos[:origen].id), destino: bancos_bloqueados.fetch(bancos[:destino].id) }
        banco = pierna == 'salida' ? bancos.fetch(:origen) : bancos.fetch(:destino)
        validar_fecha_liquidacion!(origen, fecha)
        config = configuracion_para_pierna!(origen, fecha)
        validar_cuentas_transito!(config.cuenta_contable_transito)

        readiness = Contabilidad::ConfiguracionLiquidacionTransferencia.new.readiness(config, fecha)
        errores_plantillas = readiness.values.flat_map { |info| info[:errores] }
        unless readiness.values.all? { |info| info[:configurada] }
          raise ErrorOperacion, "Debe publicar ambas plantillas de transferencia antes de liquidar. #{errores_plantillas.to_sentence}"
        end
        plantilla_info = readiness.fetch(pierna.to_sym)
        raise ErrorOperacion, plantilla_info.fetch(:errores).to_sentence unless plantilla_info.fetch(:configurada)
        plantilla = PlantillaAsientoAutomatico.vigente(evento_key, fecha).lock.first!
        validar_plantilla_y_transito!(plantilla, pierna, banco, config.cuenta_contable_transito)

        monto_divisa = decimal_positivo!(origen.monto, 'El monto de transferencia')
        tasa = decimal_positivo!(origen.tasa, 'La tasa de transferencia')
        monto_funcional = decimal_positivo!(origen.monto_local, 'El monto funcional')
        raise ErrorOperacion, 'El importe funcional no coincide con el monto y la tasa registrados.' unless
          monto_funcional == (monto_divisa * tasa).round(6, BigDecimal::ROUND_HALF_UP)

        control_banco = validar_cuenta_banco!(banco, origen.divisa_id)
        [banco.cuenta_contable_id, control_banco.id, config.cuenta_contable_transito_id].compact.uniq.sort.each do |id|
          CuentaContable.lock.find(id)
        end
        control_transito = validar_cuenta_transito!(config.cuenta_contable_transito)
        rol_banco = pierna == 'salida' ? 'banco_origen' : 'banco_destino'
        es_moneda_funcional_snapshot = origen.es_moneda_funcional_snapshot
        unless [true, false].include?(es_moneda_funcional_snapshot)
          raise ErrorOperacion, 'No se puede liquidar esta transferencia: falta el snapshot histórico de moneda funcional. Guarde primero una actualización explícita de sus datos financieros.'
        end
        codigo_divisa = banco.divisa&.code.presence || banco.divisa&.simbolo.presence || banco.divisa&.nombre.presence
        raise ErrorOperacion, 'La divisa de la cuenta bancaria no tiene código o nombre para guardar su snapshot.' if codigo_divisa.blank?
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla,
          fecha: fecha,
          evento_key: evento_key,
          origen_type: 'Transferencia',
          origen_id: origen.id,
          revision: 1,
          importes: { total: monto_funcional },
          contexto: {
            transferencia: origen, cuenta_bancaria: banco, entidad: banco,
            evidencia_moneda_por_rol: {
              rol_banco => {
                divisa_id: origen.divisa_id,
                es_moneda_funcional_snapshot: es_moneda_funcional_snapshot,
                tasa_cambio_id: nil,
                divisa_codigo_snapshot: codigo_divisa,
                importe_divisa: monto_divisa.round(6, BigDecimal::ROUND_HALF_UP),
                tasa_aplicada: tasa.round(10, BigDecimal::ROUND_HALF_UP),
                fecha_tasa: origen.fecha_equivalente,
                fuente_tasa: 'snapshot_operativo'
              }
            }
          }
        )
        asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: actor.id,
          comentario: "Liquidación de #{pierna} de transferencia ##{origen.id}"
        )
        contabilizacion = contabilizacion_procesada!(evento_key, origen.id, propuesta, asiento)

        LiquidacionTransferencia.create!(
          transferencia: origen,
          pierna: pierna,
          request_key: request_key.to_s.strip,
          request_fingerprint: fingerprint,
          user: actor,
          fecha_liquidacion: fecha,
          monto_divisa: monto_divisa.round(6, BigDecimal::ROUND_HALF_UP),
          divisa_id: origen.divisa_id,
          tasa_aplicada: tasa.round(10, BigDecimal::ROUND_HALF_UP),
          monto_funcional: monto_funcional.round(6, BigDecimal::ROUND_HALF_UP),
          cuenta_bancaria: banco,
          cuenta_contable_banco: banco.cuenta_contable,
          cuenta_control_banco: control_banco,
          cuenta_contable_transito: config.cuenta_contable_transito,
          cuenta_control_transito: control_transito,
          configuracion_liquidacion_transferencia: config,
          politica_fecha_reversa_snapshot: config.politica_fecha_reversa,
          plantilla_key: plantilla.key,
          plantilla_version: plantilla.version,
          contabilizacion_automatica: contabilizacion,
          cabeza_asiento_contable: asiento
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotUnique
      replay = LiquidacionTransferencia.find_by(request_key: request_key.to_s.strip)
      raise ErrorOperacion, 'La liquidación concurrente ya fue registrada; vuelva a consultar su estado.' unless replay
      raise ErrorOperacion, 'La clave idempotente ya fue usada con otros datos.' unless replay.request_fingerprint == fingerprint_liquidacion(transferencia, pierna, parse_fecha!(fecha_liquidacion), request_key, actor)
      replay
    rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    def revertir!(liquidacion:, motivo:, evidencia_reverso_bancario:, request_key:, actor:)
      validar_actor_y_clave!(actor, request_key)
      motivo = motivo.to_s.strip
      evidencia = evidencia_reverso_bancario.to_s.strip
      raise ErrorOperacion, 'El motivo es obligatorio (máximo 500 caracteres).' if motivo.blank? || motivo.length > 500
      raise ErrorOperacion, 'Debe indicar la referencia de la reversa bancaria (máximo 500 caracteres).' if evidencia.blank? || evidencia.length > 500

      LiquidacionTransferencia.transaction do
        AdvisoryLock.acquire!("#{LOCK_KEY}:#{liquidacion.transferencia_id}")
        transferencia = Transferencia.lock.find(liquidacion.transferencia_id)
        liquidacion = LiquidacionTransferencia.lock.includes(:contabilizacion_automatica, :cabeza_asiento_contable).find(liquidacion.id)
        existente = ReversionLiquidacionTransferencia.lock.find_by(request_key: request_key.to_s.strip)
        if existente
          fingerprint = fingerprint_reversion(liquidacion, motivo, evidencia, request_key, actor, existente.fecha_efectiva)
          raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise ErrorOperacion, 'Esta pierna ya tiene una reversa contable.' if liquidacion.reversion.present?
        raise ErrorOperacion, 'La transferencia debe seguir activa para registrar su reversa.' unless transferencia.estado?
        fecha = fecha_reversa!(liquidacion)
        fingerprint = fingerprint_reversion(liquidacion, motivo, evidencia, request_key, actor, fecha)
        PeriodoFiscal.with_open_period_for!(fecha)
        original, evento_original = validar_asiento_original!(liquidacion)
        reverso, evento_reverso = crear_asiento_reverso!(liquidacion, original, fecha, motivo, actor)
        ReversionLiquidacionTransferencia.create!(
          liquidacion_transferencia: liquidacion,
          request_key: request_key.to_s.strip,
          request_fingerprint: fingerprint,
          motivo: motivo,
          evidencia_reverso_bancario: evidencia,
          fecha_efectiva: fecha,
          user: actor,
          contabilizacion_automatica: evento_reverso,
          cabeza_asiento_contable: reverso
        )
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotFound
      raise ErrorOperacion, 'No existe la liquidación que se intenta revertir.'
    rescue ActiveRecord::RecordNotUnique
      replay = ReversionLiquidacionTransferencia.find_by(request_key: request_key.to_s.strip)
      raise ErrorOperacion, 'La reversa concurrente ya fue registrada; vuelva a consultar su estado.' unless replay
      fingerprint = fingerprint_reversion(liquidacion, motivo, evidencia, request_key, actor, replay.fecha_efectiva)
      raise ErrorOperacion, 'La clave de reversa ya fue utilizada con otros datos.' unless replay.request_fingerprint == fingerprint
      replay
    rescue PeriodoFiscal::PeriodoCerradoError, Contabilidad::AsientosAutomaticos::ErrorPersistencia => error
      raise ErrorOperacion, error.message
    end

    private

    def bancos_propios!(transferencia)
      origen = transferencia.cuenta_bancaria_origen
      destino = transferencia.cuenta_bancaria_destino
      unless origen && destino && transferencia.nombre_banco_tercero.blank? && transferencia.cuenta_bancaria_tercero.blank?
        raise ErrorOperacion, 'Solo se admiten transferencias entre dos cuentas bancarias propias.'
      end
      raise ErrorOperacion, 'La transferencia debe estar activa.' unless transferencia.estado?
      raise ErrorOperacion, 'Las cuentas de origen y destino deben ser distintas.' if origen.id == destino.id
      { origen: origen, destino: destino }
    end

    def diagnosticos_transferencia(transferencia)
      errores = []
      begin
        bancos = bancos_propios!(transferencia)
        if transferencia.liquidaciones_transferencias.joins(:reversion).exists?
          errores << 'La transferencia ya tiene una pierna revertida y no admite nuevas liquidaciones.'
        end
        [bancos[:origen], bancos[:destino]].each do |banco|
          errores << "La cuenta bancaria #{banco.id} está inactiva." unless banco.estado?
          errores << "La cuenta bancaria #{banco.id} no usa la divisa de la transferencia." unless banco.divisa_id == transferencia.divisa_id
          errores << "La cuenta bancaria #{banco.id} no tiene cuenta contable propia." if banco.cuenta_contable_id.blank?
        end
        errores << 'El monto de la transferencia debe ser positivo.' unless decimal(transferencia.monto).positive?
        errores << 'El monto funcional de la transferencia debe ser positivo.' unless decimal(transferencia.monto_local).positive?
      rescue ErrorOperacion => error
        errores << error.message
      end
      errores
    end

    def estado_transferencia(piernas)
      return 'pendiente' if piernas.empty?
      return 'revertida' if piernas.values.all?(&:revertida?)
      return 'liquidada' if piernas.size == 2 && piernas.values.none?(&:revertida?)
      'en_transito'
    end

    def serializar_liquidacion(liquidacion)
      return nil unless liquidacion
      {
        id: liquidacion.id, pierna: liquidacion.pierna, estado: liquidacion.revertida? ? 'revertida' : 'liquidada',
        fecha_liquidacion: liquidacion.fecha_liquidacion.iso8601, monto_divisa: liquidacion.monto_divisa,
        divisa_id: liquidacion.divisa_id, tasa_aplicada: liquidacion.tasa_aplicada, monto_funcional: liquidacion.monto_funcional,
        cuenta_bancaria: { id: liquidacion.cuenta_bancaria_id, descripcion: liquidacion.cuenta_bancaria&.descripcion },
        cuenta_contable_banco: cuenta_snapshot(liquidacion.cuenta_contable_banco),
        cuenta_contable_transito: cuenta_snapshot(liquidacion.cuenta_contable_transito),
        configuracion_version: liquidacion.configuracion_liquidacion_transferencia&.version,
        politica_fecha_reversa: liquidacion.politica_fecha_reversa_snapshot,
        contabilizacion_automatica_id: liquidacion.contabilizacion_automatica_id,
        cabeza_asiento_contable_id: liquidacion.cabeza_asiento_contable_id,
        reversion: liquidacion.reversion && {
          id: liquidacion.reversion.id, fecha_efectiva: liquidacion.reversion.fecha_efectiva.iso8601,
          motivo: liquidacion.reversion.motivo, evidencia_reverso_bancario: liquidacion.reversion.evidencia_reverso_bancario,
          contabilizacion_automatica_id: liquidacion.reversion.contabilizacion_automatica_id,
          cabeza_asiento_contable_id: liquidacion.reversion.cabeza_asiento_contable_id
        }
      }
    end

    def cuenta_snapshot(cuenta)
      cuenta && { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, cuenta_control_id: cuenta.cuenta_control_id }
    end

    def configuracion_para_pierna!(transferencia, fecha)
      existente = transferencia.liquidaciones_transferencias.order(:id).first
      config = existente&.configuracion_liquidacion_transferencia ||
        ::ConfiguracionLiquidacionTransferencia.where('publicada_at IS NOT NULL AND vigente_desde <= ?', fecha)
          .order(vigente_desde: :desc, version: :desc).lock.first
      raise ErrorOperacion, 'No existe una configuración de liquidación vigente para la fecha seleccionada.' unless config
      config.lock!
      raise ErrorOperacion, 'La cuenta de tránsito guardada ya no es elegible; corrija su estado antes de continuar.' unless config.cuenta_contable_transito.estado? && config.cuenta_contable_transito.cuenta_control&.estado?
      config
    end

    def validar_plantilla_y_transito!(plantilla, pierna, banco, transito)
      lineas = plantilla.lineas_plantillas_asientos_automaticos.to_a
      roles = lineas.group_by(&:rol_contable_semantico)
      roles_esperados = pierna == 'salida' ? %w[cuenta_transito banco_origen] : %w[banco_destino cuenta_transito]
      unless lineas.length == roles_esperados.length && roles.keys.compact.sort == roles_esperados.sort && roles.values.all?(&:one?)
        raise ErrorOperacion, 'La plantilla de transferencia debe tener una sola línea por cada rol bancario requerido.'
      end
      transito_linea = roles.fetch('cuenta_transito').first
      raise ErrorOperacion, 'La cuenta de tránsito de la plantilla no coincide con la configuración vigente/snapshot.' unless transito_linea.cuenta_contable_id == transito.id
      banco_linea = roles.fetch(pierna == 'salida' ? 'banco_origen' : 'banco_destino').first
      raise ErrorOperacion, 'La línea bancaria no utiliza el selector de cuenta bancaria esperado.' unless banco_linea.selector_tipo == 'cuenta_bancaria' && banco_linea.selector_key == (pierna == 'salida' ? 'banco_origen' : 'banco_destino')
      validar_cuenta_banco!(banco, banco.divisa_id)
    end

    def validar_cuentas_transito!(cuenta)
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise ErrorOperacion, 'La cuenta de tránsito debe ser una cuenta auxiliar activa de activo del grupo 1.'
      end
      control
    end

    def validar_cuenta_banco!(banco, divisa_id)
      raise ErrorOperacion, 'La cuenta bancaria debe estar activa y usar la misma divisa.' unless banco.estado? && banco.divisa_id == divisa_id
      cuenta = banco.cuenta_contable
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise ErrorOperacion, "La cuenta contable de la cuenta bancaria #{banco.id} debe ser un auxiliar activo de activo del grupo 1."
      end
      control
    end

    def validar_fecha_liquidacion!(transferencia, fecha)
      original = transferencia.fecha_equivalente&.to_date
      raise ErrorOperacion, 'La transferencia no tiene fecha efectiva registrada.' unless original
      raise ErrorOperacion, 'La fecha de liquidación no puede ser anterior a la transferencia.' if fecha < original
    end

    def validar_asiento_original!(liquidacion)
      evento = ContabilizacionAutomatica.lock.find_by(id: liquidacion.contabilizacion_automatica_id)
      asiento = CabezaAsientoContable.lock.find_by(id: liquidacion.cabeza_asiento_contable_id)
      unless evento&.procesada_historicamente? && evento.estado == 'procesada' && evento.cabeza_asiento_contable_id == asiento&.id &&
          evento.evento_key == EVENTOS.fetch(liquidacion.pierna) && evento.origen_type == 'Transferencia' &&
          evento.origen_id.to_s == liquidacion.transferencia_id.to_s && evento.fecha.to_date == liquidacion.fecha_liquidacion &&
          evento.plantilla_key == liquidacion.plantilla_key && evento.plantilla_version == liquidacion.plantilla_version
        raise ErrorOperacion, 'La liquidación no tiene el evento contable procesado exacto.'
      end
      unless asiento&.estado? && asiento.is_validated? && asiento.detalles_asientos_contables.exists?
        raise ErrorOperacion, 'El asiento de liquidación debe estar activo y validado.'
      end
      raise ErrorOperacion, 'La fecha efectiva del asiento no coincide con la liquidación.' unless asiento.fecha_equivalente&.to_date == liquidacion.fecha_liquidacion
      validar_detalles_liquidacion!(liquidacion, asiento)
      [asiento, evento]
    end

    def validar_detalles_liquidacion!(liquidacion, asiento)
      detalles = asiento.detalles_asientos_contables.order(:id).lock.to_a
      raise ErrorOperacion, 'El asiento de liquidación no coincide con la estructura exacta de la pierna.' unless detalles.length == 2
      banco = detalles.find { |detalle| detalle.rol_contable == (liquidacion.pierna == 'salida' ? 'banco_origen' : 'banco_destino') }
      transito = detalles.find { |detalle| detalle.rol_contable == 'cuenta_transito' }
      detalles_coinciden = [banco, transito].all? do |detalle|
        detalle && detalle.tercero_id.nil? && detalle.origen_type == 'Transferencia' && detalle.origen_id.to_s == liquidacion.transferencia_id.to_s &&
          detalle.entidad_type == 'CuentaBancaria' && detalle.entidad_id.to_s == liquidacion.cuenta_bancaria_id.to_s &&
          detalle.origen_detalle_type.nil? && detalle.origen_detalle_id.nil? &&
          decimal(detalle.valor_debito || detalle.valor_credito).round(6, BigDecimal::ROUND_HALF_UP) == decimal(liquidacion.monto_funcional)
      end
      unless banco && transito && banco.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_banco_id &&
          banco.cuenta_contable_control_id == liquidacion.cuenta_control_banco_id &&
          transito.cuenta_contable_auxiliar_id == liquidacion.cuenta_contable_transito_id &&
          transito.cuenta_contable_control_id == liquidacion.cuenta_control_transito_id &&
          detalles_coinciden
        raise ErrorOperacion, 'Las líneas del asiento no coinciden con las cuentas, roles e importe guardados en el snapshot de liquidación.'
      end
      lado_banco = liquidacion.pierna == 'salida' ? :valor_credito : :valor_debito
      lado_transito = liquidacion.pierna == 'salida' ? :valor_debito : :valor_credito
      raise ErrorOperacion, 'Los lados del asiento no corresponden a la pierna liquidada.' unless
        decimal(banco.public_send(lado_banco)).positive? && decimal(transito.public_send(lado_transito)).positive? &&
        decimal(banco.public_send(lado_banco)) == decimal(transito.public_send(lado_transito))
    end

    def fecha_reversa!(liquidacion)
      original = liquidacion.fecha_liquidacion
      case liquidacion.politica_fecha_reversa_snapshot
      when 'periodo_original'
        original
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
        raise ErrorOperacion, 'No se encontró un mes abierto posterior para la fecha de reversa.'
      else
        raise ErrorOperacion, 'La política de fecha de reversa guardada no es válida.'
      end
    end

    def crear_asiento_reverso!(liquidacion, original, fecha, motivo, actor)
      originales = original.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).to_a
      raise ErrorOperacion, 'El asiento original no tiene líneas para revertir.' if originales.empty?
      validar_evidencia_moneda_historica!(liquidacion, originales)
      lineas = originales.map.with_index do |detalle, index|
        validar_detalle_historico!(detalle)
        linea = { orden: index + 1, cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id,
          valor_debito: detalle.valor_credito, valor_credito: detalle.valor_debito,
          cuenta_comun: detalle.cuenta_comun, tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id,
          entidad_type: detalle.entidad_type, entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago,
          rol_contable: detalle.rol_contable, origen_type: 'LiquidacionTransferencia', origen_id: liquidacion.id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id }
        evidencia = detalle.evidencia_moneda_detalle_asiento
        if evidencia
          linea[:plantilla_linea_id] = evidencia.linea_plantilla_asiento_automatico_id
          linea[:evidencia_moneda] = {
            divisa_id: evidencia.divisa_id,
            es_moneda_funcional_snapshot: evidencia.es_moneda_funcional_snapshot,
            tasa_cambio_id: evidencia.tasa_cambio_id,
            divisa_codigo_snapshot: evidencia.divisa_codigo_snapshot,
            importe_divisa: evidencia.importe_divisa,
            tasa_aplicada: evidencia.tasa_aplicada,
            fecha_tasa: evidencia.fecha_tasa,
            fuente_tasa: 'reversa'
          }
        end
        linea
      end
      evento_key = "#{EVENTOS.fetch(liquidacion.pierna)}_reversion"
      identidad = { evento_key: evento_key, origen_type: 'LiquidacionTransferencia', origen_id: liquidacion.id, revision: 1 }
      propuesta = { **identidad, plantilla_key: liquidacion.plantilla_key, plantilla_version: liquidacion.plantilla_version,
        fecha: fecha, total_debito: originales.sum { |d| decimal(d.valor_credito) },
        total_credito: originales.sum { |d| decimal(d.valor_debito) }, lineas: lineas }
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
        propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Reversa de liquidación #{liquidacion.pierna} de transferencia ##{liquidacion.transferencia_id}: #{motivo}"
      )
      evento = contabilizacion_procesada!(evento_key, liquidacion.id, propuesta, asiento)
      [asiento, evento]
    end

    def validar_evidencia_moneda_historica!(liquidacion, detalles)
      rol_banco = liquidacion.pierna == 'salida' ? 'banco_origen' : 'banco_destino'
      lineas_bancarias = detalles.select do |detalle|
        detalle.rol_contable.to_s == rol_banco &&
          detalle.cuenta_contable_auxiliar_id.to_s == liquidacion.cuenta_contable_banco_id.to_s &&
          detalle.entidad_type == 'CuentaBancaria' && detalle.entidad_id.to_s == liquidacion.cuenta_bancaria_id.to_s
      end
      unless lineas_bancarias.one? && lineas_bancarias.first.evidencia_moneda_detalle_asiento.present?
        raise ErrorOperacion, 'No se puede revertir esta liquidación: la línea bancaria original no tiene evidencia monetaria histórica. No se reconstruye ni se infiere el snapshot.'
      end
    end

    def validar_detalle_historico!(detalle)
      auxiliar = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
      control = CuentaContable.find_by(id: detalle.cuenta_contable_control_id)
      unless auxiliar&.estado? && auxiliar.is_control == false && auxiliar.cuenta_control_id == control&.id && control&.estado? && control.is_control
        raise ErrorOperacion, 'Una cuenta histórica del asiento original ya no es válida para reversar; active o corrija el catálogo primero.'
      end
      raise ErrorOperacion, 'La línea histórica debe tener solo débito o crédito positivo.' unless
        (decimal(detalle.valor_debito).positive? && decimal(detalle.valor_credito).zero?) ||
        (decimal(detalle.valor_credito).positive? && decimal(detalle.valor_debito).zero?)
    end

    def contabilizacion_procesada!(evento_key, origen_id, propuesta, asiento)
      clave = propuesta.fetch(:idempotency_key)
      evento = ContabilizacionAutomatica.lock.find_by!(idempotency_key: clave)
      unless evento.estado == 'procesada' && evento.procesado_at.present? &&
          evento.evento_key == evento_key && evento.origen_type == (evento_key.end_with?('_reversion') ? 'LiquidacionTransferencia' : 'Transferencia') &&
          evento.origen_id.to_s == origen_id.to_s && evento.fingerprint == propuesta.fetch(:fingerprint) &&
          evento.cabeza_asiento_contable_id == asiento.id && asiento.estado? && asiento.is_validated?
        raise ErrorOperacion, 'El posting no quedó procesado con la identidad esperada.'
      end
      evento
    end

    def validar_actor_y_clave!(actor, request_key)
      raise ErrorOperacion, 'Debe iniciar sesión.' unless actor&.persisted?
      key = request_key.to_s.strip
      raise ErrorOperacion, 'La clave idempotente es obligatoria (máximo 200 caracteres).' if key.blank? || key.length > 200
    end

    def parse_fecha!(fecha)
      Date.iso8601(fecha.to_s)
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
      return BigDecimal('0') if value.nil?
      BigDecimal(value.to_s)
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'El importe de la transferencia no es numérico.'
    end

    def fingerprint_liquidacion(transferencia, pierna, fecha, request_key, actor)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        transfer_id: transferencia.id, leg: pierna, date: fecha, request_key: request_key.to_s.strip, actor_id: actor.id,
        monto: transferencia.monto, monto_local: transferencia.monto_local, tasa: transferencia.tasa,
        currency_id: transferencia.divisa_id, origin_bank_id: transferencia.cuenta_bancaria_origen_id,
        destination_bank_id: transferencia.cuenta_bancaria_destino_id
      })))
    end

    def fingerprint_reversion(liquidacion, motivo, evidencia, request_key, actor, fecha)
      Digest::SHA256.hexdigest(JSON.generate(Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar({
        liquidation_id: liquidacion.id, motivo: motivo, evidence: evidencia, request_key: request_key.to_s.strip,
        actor_id: actor.id, policy: liquidacion.politica_fecha_reversa_snapshot, date: fecha
      })))
    end
  end
end
