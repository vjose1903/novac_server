module Contabilidad
  module AsientosAutomaticos
    class CuentaResolver
      MODELOS_POR_ENTIDAD = {
        'articulo' => 'Articulo',
        'cliente' => 'Cliente',
        'suplidor' => 'Suplidor',
        'user' => 'User',
        'cuenta_bancaria' => 'CuentaBancaria'
      }.freeze

      def resolver(linea, contexto)
        cuenta, entidad_cuenta = case linea.selector_tipo
        when 'cuenta_fija'
          [linea.cuenta_contable, nil]
        when 'entidad_configurada'
          resolver_entidad(linea, contexto)
        else
          raise CuentaNoResueltaError, "Selector de cuenta desconocido: #{linea.selector_tipo}."
        end

        unless cuenta&.estado && !cuenta.is_control && cuenta.cuenta_control_id.present?
          raise CuentaNoResueltaError, "No se resolvió una cuenta auxiliar activa para la línea #{linea.orden}."
        end

        { cuenta: cuenta, entidad_cuenta: entidad_cuenta }
      end

      private

      def resolver_entidad(linea, contexto)
        entidad = contexto[:entidad] || contexto['entidad']
        nombre_modelo = MODELOS_POR_ENTIDAD[linea.selector_entidad]
        modelo_esperado = nombre_modelo.constantize if nombre_modelo
        unless entidad && modelo_esperado && entidad.is_a?(modelo_esperado)
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere una entidad #{linea.selector_entidad}."
        end

        configuracion = linea.configuracion_entidad_cuenta
        entidad_cuenta = EntidadCuentaContable.find_by(
          configuracion_entidad_cuenta_id: configuracion.id,
          origen_entidad: entidad
        )
        unless entidad_cuenta&.cuenta_contable_id.present?
          raise CuentaNoResueltaError, "No existe una cuenta configurada para #{linea.selector_entidad} (#{linea.selector_key})."
        end

        [entidad_cuenta.cuenta_contable, entidad_cuenta]
      end
    end
  end
end
