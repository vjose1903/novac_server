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

  class NoDisponible < StandardError
    attr_reader :codigo

    def initialize(mensaje = nil, codigo: CODIGO_NO_DISPONIBLE)
      super(mensaje)
      @codigo = codigo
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
        raise NoDisponible.new('La instalación no tiene configurada la empresa (FIREBASE_EMPRESA_ID); contacte a soporte.', codigo: CODIGO_SIN_EMPRESA)
      end

      solicitada = solicitada.to_s.strip
      raise NoDisponible, 'La empresa de la solicitud no corresponde a esta instalación.' if solicitada.present? && solicitada != fija

      fija
    end

    # true/false; lanza NoDisponible si no se puede determinar con certeza.
    def habilitada?(empresa_id)
      empresa = resolver_empresa(empresa_id)
      ahora = @reloj.call
      @mutex.synchronize do
        entrada = @cache[empresa]
        if entrada && entrada[:expira] > ahora
          raise NoDisponible, entrada[:error] if entrada[:error]

          return entrada[:valor]
        end
      end

      valor = begin
        proveedor.call(empresa)
      rescue StandardError => e
        Rails.logger.error("Configuración de mora (#{empresa}): #{e.class}")
        recordar_fallo(empresa, ahora, 'No se pudo leer la configuración de mora.')
      end
      recordar_fallo(empresa, ahora, 'La configuración de mora no está definida para la empresa.') unless [true, false].include?(valor)

      @mutex.synchronize { @cache[empresa] = { valor: valor, expira: ahora + TTL } }
      valor
    end

    # Validación previa al cobro (sin transacción ni locks). nil si es válida o un Response de error controlado.
    def verificar_cobro(params, empresa_solicitada)
      habilitada = habilitada?(empresa_solicitada)
      informada = params[:usa_mora]
      unless [true, false].include?(informada)
        return error(409, CobroValidator::CODIGO_CONTRATO, 'La solicitud usa un contrato de cobro desactualizado: falta usa_mora. Actualice la aplicación.')
      end
      if informada != habilitada
        return error(409, CODIGO_CAMBIO, 'La configuración de mora cambió. Revise los montos y confirme nuevamente.', usa_mora_servidor: habilitada)
      end
      return nil if habilitada
      return error(409, CODIGO_DESHABILITADA, 'La mora está deshabilitada: el recibo no puede incluir mora.') if mora_solicitada?(params)

      nil
    rescue NoDisponible => e
      error(503, e.codigo, "#{e.message} Intente de nuevo; no se registró el cobro.")
    end

    # Reporte: con mora deshabilitada no se acepta include_mora.
    def verificar_reporte(empresa_solicitada)
      return nil if habilitada?(empresa_solicitada)

      error(409, CODIGO_DESHABILITADA, 'La mora está deshabilitada: no se puede incluir mora en el reporte.')
    rescue NoDisponible => e
      error(503, e.codigo, "#{e.message} Intente de nuevo; no se generó el reporte.")
    end

    private

    # Caché negativa corta: el fallo no equivale a true/false, solo evita repetir la lectura inmediatamente.
    def recordar_fallo(empresa, ahora, mensaje)
      @mutex.synchronize { @cache[empresa] = { error: mensaje, expira: ahora + TTL_NEGATIVO } }
      raise NoDisponible, mensaje
    end

    def leer_firebase(empresa_id)
      FirebaseConfigurationService.new.general_boolean(empresa_id, 'usa_mora')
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

    def error(status, codigo, mensaje, extra = {})
      Response.new.tap do |res|
        res.add_msg(mensaje)
        res.set_status(HTTP_STATUS_CODE[status == 503 ? :service_unavailable : :conflict])
        res.set_data({ codigo: codigo, facturas: [] }.merge(extra))
      end
    end
  end
end
