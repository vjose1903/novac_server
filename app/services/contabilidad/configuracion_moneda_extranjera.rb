module Contabilidad
  class ConfiguracionMonedaExtranjera
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'configuracion-moneda-extranjera'.freeze
    FUENTES_TASA = ::PoliticaMonedaExtranjera::FUENTES_TASA
    FECHA_FORMATO = /\A\d{4}-\d{2}-\d{2}\z/.freeze

    def consultar(fecha:)
      fecha = normalizar_fecha!(fecha, 'fecha')
      publicada = ::ConfiguracionMonedaExtranjera.where.not(publicada_at: nil)
      ultima = publicada.order(version: :desc).first
      vigente = publicada.where('vigente_desde <= ?', fecha).order(vigente_desde: :desc, version: :desc).first

      {
        fecha: fecha.iso8601,
        ultima_vigente_desde: ultima&.vigente_desde&.iso8601,
        proxima_fecha_publicable: ultima ? (ultima.vigente_desde + 1.day).iso8601 : nil,
        configuracion: serializar(ultima),
        configuracion_vigente: serializar(vigente),
        configurada: diagnosticos_completitud(ultima).empty?,
        diagnosticos: diagnosticos_completitud(ultima),
        opciones: opciones
      }
    end

    def publicar!(atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para publicar la configuración FX.' unless actor

      vigente_desde = normalizar_fecha!(atributos[:vigente_desde], 'vigente_desde')
      motivo = atributos[:motivo].to_s.strip
      raise ErrorOperacion, 'El motivo es obligatorio y no puede superar 500 caracteres.' if motivo.blank? || motivo.length > 500

      recibo = atributos[:recibo_ingreso].respond_to?(:to_h) ? atributos[:recibo_ingreso].to_h.symbolize_keys : {}
      fuente_recibo = normalizar_fuente!(recibo[:fuente_tasa], 'recibo_ingreso')
      cuenta_ganancia_id = normalizar_id!(recibo[:cuenta_ganancia_realizada_id], 'cuenta_ganancia_realizada_id')
      cuenta_perdida_id = normalizar_id!(recibo[:cuenta_perdida_realizada_id], 'cuenta_perdida_realizada_id')
      raise ErrorOperacion, 'Las cuentas de ganancia y pérdida realizada deben ser distintas.' if cuenta_ganancia_id == cuenta_perdida_id

      ::ConfiguracionMonedaExtranjera.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        configuraciones = ::ConfiguracionMonedaExtranjera.order(:id).lock.to_a
        borradores = configuraciones.select { |configuracion| configuracion.publicada_at.nil? }
        if borradores.any?
          raise ErrorOperacion, 'Hay una configuración FX en borrador sin publicar. Resuélvala antes de crear otra versión.'
        end

        ultima = configuraciones.max_by { |configuracion| [configuracion.version, configuracion.id] }
        if ultima && vigente_desde <= ultima.vigente_desde
          raise ErrorOperacion, 'La nueva fecha de vigencia debe ser posterior a la última versión FX publicada.'
        end

        politica_venta = ultima&.politicas_monedas_extranjeras&.find { |item| item.evento_key == 'factura_venta' }
        fuente_venta = resolver_fuente_venta!(atributos, politica_venta)
        cuentas = validar_cuentas_realizadas!(cuenta_ganancia_id, cuenta_perdida_id)

        configuracion = ::ConfiguracionMonedaExtranjera.new(
          version: (configuraciones.map(&:version).max || 0) + 1,
          vigente_desde: vigente_desde,
          motivo: motivo,
          user_creacion: actor,
          publicada_at: Time.current
        )
        configuracion.politicas_monedas_extranjeras.build(
          evento_key: 'factura_venta',
          fuente_tasa: fuente_venta
        )
        configuracion.politicas_monedas_extranjeras.build(
          evento_key: 'recibo_ingreso',
          fuente_tasa: fuente_recibo,
          cuenta_ganancia_realizada: cuentas.fetch(cuenta_ganancia_id),
          cuenta_perdida_realizada: cuentas.fetch(cuenta_perdida_id)
        )

        configuracion.iniciar_publicacion!
        begin
          configuracion.save!
        ensure
          configuracion.finalizar_publicacion!
        end
        configuracion
      end
    rescue ActiveRecord::RecordNotUnique
      raise ErrorOperacion, 'La versión o fecha de vigencia FX ya existe; vuelva a cargar la configuración.'
    end

    def serializar(configuracion)
      return nil unless configuracion

      politicas = configuracion.politicas_monedas_extranjeras.index_by(&:evento_key)
      venta = politicas['factura_venta']
      recibo = politicas['recibo_ingreso']
      {
        id: configuracion.id,
        version: configuracion.version,
        vigente_desde: configuracion.vigente_desde.iso8601,
        publicada_at: configuracion.publicada_at&.iso8601,
        motivo: configuracion.motivo,
        politicas: {
          factura_venta: venta && { evento_key: venta.evento_key, fuente_tasa: venta.fuente_tasa },
          recibo_ingreso: recibo && {
            evento_key: recibo.evento_key,
            fuente_tasa: recibo.fuente_tasa,
            cuenta_ganancia_realizada: serializar_cuenta(recibo.cuenta_ganancia_realizada),
            cuenta_perdida_realizada: serializar_cuenta(recibo.cuenta_perdida_realizada)
          }
        }
      }
    end

    private

    def opciones
      cuentas = ::CuentaContable.where(estado: true, is_control: false, tipo: TipoGrupo.nominal)
        .includes(:grupo_cuenta).order(:codigo).map { |cuenta| serializar_cuenta(cuenta) }
      {
        fuentes_tasa: FUENTES_TASA.map { |fuente| { value: fuente, label: fuente.humanize } },
        cuentas_ganancia_realizada: cuentas,
        cuentas_perdida_realizada: cuentas
      }
    end

    def diagnosticos_completitud(configuracion)
      return ['No existe una configuración FX publicada.'] unless configuracion

      politicas = configuracion.politicas_monedas_extranjeras.index_by(&:evento_key)
      missing = ::PoliticaMonedaExtranjera::EVENTOS - politicas.keys
      missing.map { |evento| "La configuración FX no tiene una política publicada para #{evento}." } +
        politicas.values.flat_map do |politica|
          politica.valid?
          politica.errors.full_messages
        end
    end

    def validar_cuentas_realizadas!(ganancia_id, perdida_id)
      cuentas = ::CuentaContable.where(id: [ganancia_id, perdida_id]).order(:id).lock.to_a
      por_id = cuentas.index_by(&:id)
      [ganancia_id, perdida_id].each do |id|
        cuenta = por_id[id]
        unless cuenta && cuenta.estado == true && cuenta.is_control == false && cuenta.tipo == TipoGrupo.nominal
          raise ErrorOperacion, 'Las cuentas de ganancia y pérdida deben existir, estar activas y ser auxiliares nominales posteables.'
        end
      end
      por_id
    end

    def resolver_fuente_venta!(atributos, politica_venta)
      solicitada = atributos[:factura_venta_fuente_tasa].presence
      if politica_venta
        if solicitada.present? && solicitada != politica_venta.fuente_tasa
          raise ErrorOperacion, 'La fuente de tasa publicada para factura_venta es inmutable y no se puede cambiar desde la configuración de recibos.'
        end
        return politica_venta.fuente_tasa
      end

      raise ErrorOperacion, 'La primera versión debe especificar explícitamente factura_venta_fuente_tasa.' unless solicitada.present?
      normalizar_fuente!(solicitada, 'factura_venta')
    end

    def normalizar_fuente!(value, evento)
      fuente = value.to_s
      raise ErrorOperacion, "Debe seleccionar una fuente de tasa válida para #{evento}." unless FUENTES_TASA.include?(fuente)

      fuente
    end

    def normalizar_id!(value, campo)
      id = Integer(value.to_s, 10)
      raise ErrorOperacion, "#{campo} debe ser un identificador positivo." unless id.positive?

      id
    rescue TypeError, ArgumentError
      raise ErrorOperacion, "#{campo} debe ser un identificador entero válido."
    end

    def normalizar_fecha!(value, campo)
      texto = value.to_s
      raise ErrorOperacion, "#{campo} debe usar el formato YYYY-MM-DD." unless FECHA_FORMATO.match?(texto)

      Date.iso8601(texto)
    rescue ArgumentError
      raise ErrorOperacion, "#{campo} no es una fecha válida."
    end

    def serializar_cuenta(cuenta)
      return nil unless cuenta

      { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label }
    end
  end
end
