require 'json'

# Estado autoritativo de `usa_mora` (configuración general de la empresa en Firebase). Ver docs/cobros-contrato.md.
#
# - Una sola fuente de verdad: el documento Empresas/<empresa>/general_configuration/app leído con FirebaseConfigurationService.
# - Solo `true`/`false` booleanos explícitos son un valor. Ausente, de otro tipo, error de red o credenciales => NoDisponible:
#   nunca se interpreta como habilitada ni como deshabilitada.
# - Caché de proceso con TTL corto, por empresa (nunca se comparte entre empresas); solo se guardan lecturas exitosas.
#   Se invalida explícitamente al guardar la configuración (FirebaseConfigurationService#update).
# - La empresa la define la instalación (ENV FIREBASE_EMPRESA_ID); el BE no tiene otra fuente autoritativa. La cabecera/parámetro
#   del cliente solo se usa para verificar coincidencia, nunca para elegir la configuración. Sin la variable => `empresa_no_configurada`.
# - Los fallos de lectura se cachean unos segundos (caché negativa) para no golpear Firebase en cada intento; tras ese TTL se reintenta.
# - La lectura de red se hace ANTES de abrir la transacción de cobro (nunca bajo locks).
# - El proveedor es inyectable (`proveedor=`) para pruebas: recibe empresa_id y devuelve true/false/nil.
class MoraConfiguracion
  CODIGO_NO_DISPONIBLE = 'configuracion_mora_no_disponible'.freeze
  CODIGO_DESHABILITADA = 'mora_deshabilitada'.freeze
  CODIGO_CAMBIO        = 'configuracion_mora_cambio'.freeze
  CODIGO_SIN_EMPRESA   = 'empresa_no_configurada'.freeze
  TTL                  = 15
  TTL_NEGATIVO         = 4
  EMPRESA_VALIDA       = /\A[a-zA-Z0-9_-]{1,128}\z/

  # Motivo del 503 (campo `motivo` de la respuesta; el HTTP y el `codigo` existentes no cambian) y si reintentar puede resolverlo.
  # Mensaje al usuario: sin variables, causas ni credenciales (el detalle tecnico solo va al log del servidor).
  MOTIVOS = {
    'empresa_no_configurada' => { reintentable: false, mensaje: 'El sistema de cobros no está configurado correctamente. Contacta al administrador.' },
    'empresa_no_corresponde' => { reintentable: false, mensaje: 'El sistema de cobros no está configurado correctamente. Contacta al administrador.' },
    'mora_no_definida'       => { reintentable: false, mensaje: 'La configuración de mora de la empresa no es válida. Contacta al administrador.' },
    'servicio_no_disponible' => { reintentable: true,  mensaje: 'No se pudo consultar la configuración de cobros. Intenta nuevamente en unos momentos.' }
  }.freeze

  class NoDisponible < StandardError
    attr_reader :codigo, :motivo

    def initialize(mensaje = nil, codigo: CODIGO_NO_DISPONIBLE, motivo: 'servicio_no_disponible')
      super(mensaje)
      @codigo = codigo
      @motivo = motivo
    end

    def reintentable?
      MOTIVOS.fetch(motivo)[:reintentable]
    end

    def mensaje_usuario
      MOTIVOS.fetch(motivo)[:mensaje]
    end
  end

  @cache  = {}
  @mutex  = Mutex.new
  @reloj  = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

  class << self
    attr_writer :proveedor, :reloj

    def proveedor
      @proveedor || method(:leer_firebase)
    end

    # Restaura proveedor y caché (pruebas).
    def reiniciar!
      @proveedor = nil
      @reloj = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      @mutex.synchronize { @cache.clear }
    end

    def invalidar(empresa_id = nil)
      @mutex.synchronize { empresa_id ? @cache.delete(empresa_id.to_s) : @cache.clear }
    end

    # Empresa de la instalación (FIREBASE_EMPRESA_ID). `solicitada` (cabecera del cliente) solo se compara: si difiere, se rechaza.
    def resolver_empresa(solicitada)
      fija = ENV['FIREBASE_EMPRESA_ID'].to_s.strip
      unless fija.match?(EMPRESA_VALIDA)
        raise NoDisponible.new('La instalación no tiene configurada la empresa (FIREBASE_EMPRESA_ID); contacte a soporte.', codigo: CODIGO_SIN_EMPRESA, motivo: 'empresa_no_configurada')
      end

      solicitada = solicitada.to_s.strip
      raise NoDisponible.new('La empresa de la solicitud no corresponde a esta instalación.', motivo: 'empresa_no_corresponde') if solicitada.present? && solicitada != fija

      fija
    end

    # true/false; lanza NoDisponible si no se puede determinar con certeza.
    def habilitada?(empresa_id)
      empresa = resolver_empresa(empresa_id)
      ahora = @reloj.call
      @mutex.synchronize do
        entrada = @cache[empresa]
        if entrada && entrada[:expira] > ahora
          raise NoDisponible.new(entrada[:error], motivo: entrada[:motivo]) if entrada[:error]

          return entrada[:valor]
        end
      end

      valor = begin
        proveedor.call(empresa)
      rescue FirebaseConfigurationService::ConfiguracionNoDefinida => e
        Rails.logger.error("Configuración de mora (#{empresa}): #{e.class}: #{e.message.to_s[0, 200]}")
        recordar_fallo(empresa, 'La configuración de mora no está definida para la empresa.', 'mora_no_definida')
      rescue StandardError => e
        Rails.logger.error("Configuración de mora (#{empresa}): #{e.class}: #{e.message.to_s[0, 200]}")
        recordar_fallo(empresa, 'No se pudo leer la configuración de mora.', 'servicio_no_disponible')
      end
      unless [true, false].include?(valor)
        Rails.logger.error("Configuración de mora (#{empresa}): el proveedor devolvió un valor no booleano (#{valor.class})")
        recordar_fallo(empresa, 'La configuración de mora no está definida para la empresa.', 'mora_no_definida')
      end

      @mutex.synchronize { @cache[empresa] = { valor: valor, expira: ahora + TTL } }
      valor
    end

    # Validación previa al cobro (sin transacción ni locks). nil si es válida o un Response de error controlado.
    def verificar_cobro(params, empresa_solicitada)
      habilitada = habilitada?(empresa_solicitada)
      informada = params[:usa_mora]
      # Cliente anterior al contrato (no envía usa_mora): solo es válido si la empresa no usa mora y el recibo no trae mora.
      return solicitud_sin_contrato(params, habilitada) if informada.nil?

      unless [true, false].include?(informada)
        Rails.logger.warn('Cobro rechazado: la solicitud no trae usa_mora booleano (contrato desactualizado).')
        return error(409, CobroValidator::CODIGO_CONTRATO, 'La solicitud usa un contrato de cobro desactualizado. Actualice la aplicación.')
      end
      if informada != habilitada
        return error(409, CODIGO_CAMBIO, 'La configuración de mora cambió. Revise los montos y confirme nuevamente.', usa_mora_servidor: habilitada)
      end
      return nil if habilitada
      return error(409, CODIGO_DESHABILITADA, 'La mora está deshabilitada: el recibo no puede incluir mora.') if mora_solicitada?(params)

      nil
    rescue NoDisponible => e
      error_no_disponible(e)
    end

    # true si la solicitud proviene de un cliente anterior al contrato y la empresa no usa mora (ya validada por verificar_cobro).
    def solicitud_legada?(params)
      params[:usa_mora].nil?
    end

    # Reporte: con mora deshabilitada no se acepta include_mora.
    def verificar_reporte(empresa_solicitada)
      return nil if habilitada?(empresa_solicitada)

      error(409, CODIGO_DESHABILITADA, 'La mora está deshabilitada: no se puede incluir mora en el reporte.')
    rescue NoDisponible => e
      error_no_disponible(e)
    end

    private

    # Caché negativa corta: el fallo no equivale a true/false, solo evita repetir la lectura inmediatamente.
    # El TTL corre desde que falla la lectura: con timeouts de varios segundos, contarlo desde antes de leer lo dejaba vencido de entrada.
    def recordar_fallo(empresa, mensaje, motivo)
      @mutex.synchronize { @cache[empresa] = { error: mensaje, motivo: motivo, expira: @reloj.call + TTL_NEGATIVO } }
      raise NoDisponible.new(mensaje, motivo: motivo)
    end

    def leer_firebase(empresa_id)
      # Empresas que nunca definieron `usa_mora` (documento de configuración existente sin la clave) no usan mora: igual que el FE
      # (`usa_mora === true`). Documento inexistente, valor no booleano o error de lectura siguen siendo NoDisponible.
      FirebaseConfigurationService.new.general_boolean(empresa_id, 'usa_mora', si_ausente: false)
    end

    def positivo?(valor)
      decimal = DetalleRecibo.monto_decimal(valor)
      !decimal.nil? && decimal.positive?
    end

    def mora_solicitada?(params)
      return true if positivo?(params[:mora])

      Array(params[:detalle_recibos]).any? do |d|
        next false unless d.respond_to?(:key?)

        positivo?(d[:mora]) || positivo?(d[:mora_aplicable]) || (d[:modo_mora].to_s == 'automatica' && positivo?(d[:porcentaje_mora]))
      end
    end

    def solicitud_sin_contrato(params, habilitada)
      if habilitada
        Rails.logger.warn('Cobro rechazado: la solicitud no trae usa_mora booleano (contrato desactualizado).')
        return error(409, CobroValidator::CODIGO_CONTRATO, 'La solicitud usa un contrato de cobro desactualizado. Actualice la aplicación.')
      end
      return error(409, CODIGO_DESHABILITADA, 'La mora está deshabilitada: el recibo no puede incluir mora.') if mora_solicitada?(params)

      nil
    end

    # 503: el mensaje al usuario no incluye detalles tecnicos (ver MOTIVOS); `motivo` y `reintentable` ayudan al cliente a decidir.
    def error_no_disponible(excepcion)
      Rails.logger.error("Configuración de mora no disponible (#{excepcion.codigo}/#{excepcion.motivo}): #{excepcion.message}")
      error(503, excepcion.codigo, excepcion.mensaje_usuario, motivo: excepcion.motivo, reintentable: excepcion.reintentable?)
    end

    def error(status, codigo, mensaje, extra = {})
      Response.new.tap do |res|
        res.add_msg(mensaje)
        res.set_status(HTTP_STATUS_CODE[status == 503 ? :service_unavailable : :conflict])
        res.set_data({ codigo: codigo, facturas: [] }.merge(extra))
      end
    end
  end
end
