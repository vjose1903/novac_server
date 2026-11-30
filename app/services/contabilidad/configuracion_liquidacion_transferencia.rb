module Contabilidad
  class ConfiguracionLiquidacionTransferencia
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'configuracion-liquidacion-transferencias'.freeze
    FECHA_FORMATO = /\A\d{4}-\d{2}-\d{2}\z/.freeze
    PLANTILLAS = {
      salida: 'transferencia_salida',
      entrada: 'transferencia_entrada'
    }.freeze
    POLITICAS = [
      { value: 'periodo_original', label: 'Reversar en el período original', example: 'Si la liquidación fue en un período abierto, el asiento de reversa usa la fecha original. Si está cerrado, debe reabrirlo antes.' },
      { value: 'siguiente_periodo_abierto', label: 'Reversar en el siguiente período abierto', example: 'El asiento se fecha en el primer día abierto posterior a la liquidación, sin modificar el período histórico.' }
    ].freeze

    def consultar(fecha:)
      fecha = normalizar_fecha!(fecha)
      ultima = ::ConfiguracionLiquidacionTransferencia.includes(:cuenta_contable_transito)
        .where('publicada_at IS NOT NULL').order(version: :desc).first
      efectiva = ::ConfiguracionLiquidacionTransferencia.includes(:cuenta_contable_transito)
        .where('publicada_at IS NOT NULL AND vigente_desde <= ?', fecha)
        .order(vigente_desde: :desc, version: :desc).first

      {
        fecha: fecha.iso8601,
        configuracion: serializar(efectiva),
        ultima_configuracion: serializar(ultima),
        ultima_vigente_desde: ultima&.vigente_desde&.iso8601,
        proxima_fecha_publicable: ultima ? (ultima.vigente_desde + 1.day).iso8601 : nil,
        configurada: efectiva.present?,
        opciones: {
          politicas_fecha_reversa: POLITICAS,
          cuentas_transito: serializar_cuentas_transito
        },
        plantillas: readiness(efectiva, fecha)
      }
    end

    def publicar!(atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para publicar la configuración.' unless actor&.persisted?

      fecha = normalizar_fecha!(atributos[:vigente_desde])
      motivo = atributos[:motivo].to_s.strip
      raise ErrorOperacion, 'El motivo es obligatorio y no puede superar 500 caracteres.' if motivo.blank? || motivo.length > 500
      politica = atributos[:politica_fecha_reversa].to_s
      raise ErrorOperacion, 'Seleccione una política válida para la fecha de reversa.' unless ::ConfiguracionLiquidacionTransferencia::POLITICAS_FECHA_REVERSA.include?(politica)
      cuenta_id = entero_positivo!(atributos[:cuenta_contable_transito_id], 'cuenta_contable_transito_id')

      ::ConfiguracionLiquidacionTransferencia.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        ultima = ::ConfiguracionLiquidacionTransferencia.order(version: :desc).lock.first
        if ultima && fecha <= ultima.vigente_desde
          raise ErrorOperacion, 'La nueva vigencia debe ser posterior a la última versión publicada.'
        end

        cuenta = CuentaContable.lock.find_by(id: cuenta_id)
        raise ErrorOperacion, 'La cuenta de tránsito no existe.' unless cuenta
        configuracion = ::ConfiguracionLiquidacionTransferencia.create!(
          version: (ultima&.version || 0) + 1,
          vigente_desde: fecha,
          motivo: motivo,
          cuenta_contable_transito: cuenta,
          politica_fecha_reversa: politica,
          user_creacion: actor,
          publicada_at: Time.current
        )
        configuracion
      end
    rescue ActiveRecord::RecordNotUnique
      raise ErrorOperacion, 'La versión o fecha ya fue publicada. Vuelva a cargar la configuración e intente con una fecha posterior.'
    end

    def readiness(configuracion, fecha)
      PLANTILLAS.transform_values do |key|
        plantillas = PlantillaAsientoAutomatico.vigente(key, fecha).includes(:lineas_plantillas_asientos_automaticos).to_a
        errores = if plantillas.empty?
          ['No existe una plantilla publicada y vigente.']
        elsif plantillas.length > 1
          ['Hay más de una plantilla vigente para este evento.']
        else
          plantilla = plantillas.first
          begin
            plantilla.validar_completa!
            validar_cuenta_transito_de_plantilla!(plantilla, configuracion) if configuracion
            []
          rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ErrorOperacion => error
            Array(error.respond_to?(:errores) ? error.errores : error.message)
          end
        end
        plantilla = plantillas.one? ? plantillas.first : nil
        { key: key, configurada: errores.empty? && configuracion.present?, errores: errores,
          version: plantilla&.version, vigente_desde: plantilla&.vigente_desde, vigente_hasta: plantilla&.vigente_hasta }
      end
    end

    def validar_cuenta_transito_de_plantilla!(plantilla, configuracion)
      linea = plantilla.lineas_plantillas_asientos_automaticos.find { |item| item.rol_contable_semantico == 'cuenta_transito' }
      unless linea&.cuenta_contable_id == configuracion.cuenta_contable_transito_id
        raise ErrorOperacion, "La plantilla #{plantilla.key} debe usar como cuenta fija la cuenta de tránsito de la versión #{configuracion.version}."
      end
    end

    private

    def normalizar_fecha!(value)
      text = value.to_s
      raise ErrorOperacion, 'La fecha debe tener el formato YYYY-MM-DD.' unless text.match?(FECHA_FORMATO)
      Date.iso8601(text)
    rescue Date::Error
      raise ErrorOperacion, 'La fecha no es válida.'
    end

    def entero_positivo!(value, name)
      number = Integer(value.to_s, 10)
      raise ErrorOperacion, "#{name} debe ser un entero positivo." unless number.positive?
      number
    rescue ArgumentError, TypeError
      raise ErrorOperacion, "#{name} debe ser un entero positivo."
    end

    def serializar(configuracion)
      return nil unless configuracion

      {
        id: configuracion.id,
        version: configuracion.version,
        vigente_desde: configuracion.vigente_desde.iso8601,
        motivo: configuracion.motivo,
        cuenta_transito: serializar_cuenta(configuracion.cuenta_contable_transito),
        politica_fecha_reversa: configuracion.politica_fecha_reversa,
        publicada_at: configuracion.publicada_at,
        user_creacion_id: configuracion.user_creacion_id
      }
    end

    def serializar_cuentas_transito
      CuentaContable.joins(:grupo_cuenta)
        .where(estado: true, is_control: false, tipo: 'R', origen: 'D')
        .where(grupos_de_cuentas: { estado: true, grupo: 1 })
        .includes(:grupo_cuenta, :cuenta_control).order(:codigo).filter_map do |cuenta|
          control = cuenta.cuenta_control
          next unless control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
          next unless cuenta.cuenta_control_id == control.id

          serializar_cuenta(cuenta)
        end
    end

    def serializar_cuenta(cuenta)
      return nil unless cuenta

      { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label }
    end
  end
end
