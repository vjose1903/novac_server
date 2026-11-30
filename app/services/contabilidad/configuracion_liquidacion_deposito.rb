module Contabilidad
  class ConfiguracionLiquidacionDeposito
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'configuracion-liquidacion-depositos'.freeze
    FECHA_FORMATO = /\A\d{4}-\d{2}-\d{2}\z/.freeze
    EVENTOS = {
      'traslado_caja' => 'deposito_traslado_caja',
      'cobro_vinculado' => 'deposito_cobro_vinculado',
      'otro' => 'deposito_otro'
    }.freeze
    TIPOS = [
      { value: 'traslado_caja', label: 'Traslado de caja', disponible: true, bloqueado: false, diagnostico: nil },
      { value: 'cobro_vinculado', label: 'Cobro vinculado a recibo', disponible: false, bloqueado: true,
        diagnostico: 'Pendiente: el sistema no conserva una relación verificable entre recibo contabilizado y cuenta histórica de fondos.' },
      { value: 'otro', label: 'Otro origen', disponible: true, bloqueado: false, diagnostico: nil }
    ].freeze
    MODOS = [
      { value: 'cuenta_fija', label: 'Cuenta fija de la configuración', tipos_origen: ['traslado_caja'] },
      { value: 'cuenta_origen_vinculada', label: 'Cuenta histórica del recibo', tipos_origen: ['cobro_vinculado'] },
      { value: 'seleccion_documento', label: 'Seleccionar una cuenta al registrar', tipos_origen: ['otro'] }
    ].freeze
    POLITICAS = [
      { value: 'periodo_original', label: 'Período original', example: 'La reversa usa la fecha de la liquidación y requiere que ese período esté abierto.' },
      { value: 'siguiente_periodo_abierto', label: 'Siguiente período abierto', example: 'La reversa se fecha al primer día de un período abierto posterior a la liquidación.' }
    ].freeze

    def consultar(fecha:)
      fecha = parse_fecha!(fecha)
      ultima = ::ConfiguracionLiquidacionDeposito.includes(origenes: :cuenta_contable)
        .where.not(publicada_at: nil).order(version: :desc).first
      efectiva = ::ConfiguracionLiquidacionDeposito.includes(origenes: :cuenta_contable)
        .where('publicada_at IS NOT NULL AND vigente_desde <= ?', fecha)
        .order(vigente_desde: :desc, version: :desc).first
      readiness_por_tipo = readiness(efectiva, fecha)
      readiness_por_evento = readiness_por_tipo.each_with_object({}) do |(tipo, estado), resultado|
        resultado[EVENTOS.fetch(tipo)] = estado
      end
      {
        fecha: fecha.iso8601,
        configuracion: serializar_configuracion(efectiva),
        ultima_configuracion: serializar_configuracion(ultima),
        ultima_vigente_desde: ultima&.vigente_desde&.iso8601,
        proxima_fecha_publicable: ultima ? (ultima.vigente_desde + 1.day).iso8601 : nil,
        configurada: efectiva.present?,
        opciones: { tipos_origen: TIPOS, modos_contrapartida: MODOS, politicas_fecha_reversa: POLITICAS,
          cuentas_auxiliares: serializar_cuentas_auxiliares },
        plantillas: {
          por_tipo_origen: readiness_por_tipo,
          por_evento: readiness_por_evento
        }
      }
    end

    def publicar!(atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para publicar la configuración.' unless actor&.persisted?
      fecha = parse_fecha!(atributos[:vigente_desde])
      motivo = atributos[:motivo].to_s.strip
      raise ErrorOperacion, 'El motivo es obligatorio y no puede superar 500 caracteres.' if motivo.blank? || motivo.length > 500
      politica = atributos[:politica_fecha_reversa].to_s
      raise ErrorOperacion, 'Seleccione una política válida para la fecha de reversa.' unless ::ConfiguracionLiquidacionDeposito::POLITICAS_FECHA_REVERSA.include?(politica)
      origenes = Array(atributos[:origenes]).map { |item| item.to_h.symbolize_keys }
      raise ErrorOperacion, 'Debe enviar los tres tipos de origen sin duplicados.' unless
        origenes.map { |item| item[:tipo_origen].to_s }.sort == ::OrigenConfiguracionLiquidacionDeposito::TIPOS.sort

      ::ConfiguracionLiquidacionDeposito.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        ultima = ::ConfiguracionLiquidacionDeposito.order(version: :desc).lock.first
        if ultima && fecha <= ultima.vigente_desde
          raise ErrorOperacion, 'La nueva vigencia debe ser posterior a la última versión publicada.'
        end
        config = ::ConfiguracionLiquidacionDeposito.new(
          version: (ultima&.version || 0) + 1, vigente_desde: fecha, motivo: motivo,
          politica_fecha_reversa: politica, user_creacion: actor, publicada_at: nil
        )
        config.save!(validate: false)
        origenes.each do |item|
          habilitado = normalizar_booleano!(item[:habilitado])
          tipo_origen = item[:tipo_origen].to_s
          modo_contrapartida = item[:modo_contrapartida].to_s
          unless ::OrigenConfiguracionLiquidacionDeposito::TIPOS.include?(tipo_origen) &&
              ::OrigenConfiguracionLiquidacionDeposito::MODOS_POR_TIPO.fetch(tipo_origen).include?(modo_contrapartida)
            raise ErrorOperacion, 'Cada tipo de origen debe incluir un modo de contrapartida compatible.'
          end
          config.origenes.create!(
            tipo_origen: tipo_origen,
            habilitado: habilitado,
            modo_contrapartida: modo_contrapartida,
            cuenta_contable_id: item[:cuenta_contable_id]
          )
        end
        config.publicada_at = Time.current
        config.save!
        config
      end
    rescue ActiveRecord::RecordNotUnique
      raise ErrorOperacion, 'La versión o fecha ya fue publicada. Vuelva a cargar la configuración.'
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorOperacion, error.record.errors.full_messages.to_sentence
    end

    def readiness(configuracion, fecha)
      EVENTOS.each_with_object({}) do |(tipo_origen, event_key), resultado|
        plantillas = PlantillaAsientoAutomatico.vigente(event_key, fecha).includes(:lineas_plantillas_asientos_automaticos).to_a
        errores = if plantillas.empty?
          ['No existe una plantilla publicada y vigente.']
        elsif plantillas.length > 1
          ['Hay más de una plantilla vigente para este origen.']
        else
          begin
            plantillas.first.validar_completa!
            []
          rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError => error
            error.errores
          end
        end
        plantilla = plantillas.one? ? plantillas.first : nil
        origen = configuracion&.origenes&.find { |item| item.tipo_origen == tipo_origen }
        if event_key == EVENTOS['cobro_vinculado']
          errores << TIPOS.find { |item| item[:value] == 'cobro_vinculado' }[:diagnostico]
        elsif !origen&.habilitado?
          errores << 'Este tipo de origen no está habilitado en la configuración vigente.'
        end
        resultado[tipo_origen] = { key: event_key, configurada: errores.empty? && origen&.habilitado? && event_key != EVENTOS['cobro_vinculado'],
          errores: errores.compact.uniq, version: plantilla&.version, vigente_desde: plantilla&.vigente_desde,
          vigente_hasta: plantilla&.vigente_hasta }
      end
    end

    private

    def parse_fecha!(value)
      text = value.to_s
      raise ErrorOperacion, 'La fecha debe tener formato YYYY-MM-DD.' unless text.match?(FECHA_FORMATO)
      Date.iso8601(text)
    rescue Date::Error
      raise ErrorOperacion, 'La fecha no es válida.'
    end

    def serializar_configuracion(config)
      return nil unless config
      {
        id: config.id, version: config.version, vigente_desde: config.vigente_desde.iso8601,
        motivo: config.motivo, politica_fecha_reversa: config.politica_fecha_reversa,
        user_creacion_id: config.user_creacion_id, publicada_at: config.publicada_at,
        origenes: config.origenes.map do |origen|
          { tipo_origen: origen.tipo_origen, habilitado: origen.habilitado?,
            modo_contrapartida: origen.modo_contrapartida, cuenta_contable: serializar_cuenta(origen.cuenta_contable) }
        end
      }
    end

    def serializar_cuentas_auxiliares
      CuentaContable.where(estado: true, tipo: 'R', is_control: false).includes(:cuenta_control, :grupo_cuenta).order(:codigo).filter_map do |cuenta|
        control = cuenta.cuenta_control
        next unless control&.estado? && control.is_control? && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        serializar_cuenta(cuenta)
      end
    end

    def serializar_cuenta(cuenta)
      cuenta && { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label,
        tipo: cuenta.tipo, origen: cuenta.origen, grupo: cuenta.grupo_cuenta&.grupo }
    end

    def normalizar_booleano!(value)
      return true if value == true || value.to_s == 'true'
      return false if value == false || value.to_s == 'false'

      raise ErrorOperacion, 'Cada origen debe indicar explícitamente si se habilita o deshabilita.'
    end
  end
end
