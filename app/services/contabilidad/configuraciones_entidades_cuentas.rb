module Contabilidad
  class ConfiguracionesEntidadesCuentas
    class ErrorOperacion < StandardError
      attr_reader :errores

      def initialize(errores)
        @errores = Array(errores)
        super(@errores.join(' '))
      end
    end

    AGRUPACIONES = {
      'individual' => :has_individual,
      'categoria' => :has_categoria,
      'sub_categoria' => :has_sub_categoria
    }.freeze
    FLAGS_BOOLEANOS = %i[has_comun has_individual has_categoria has_sub_categoria].freeze

    # Advisory lock serializa altas manuales sin imponer un índice sobre las filas
    # históricas, que incluyen configuraciones con is_nacional NULL.
    def crear!(atributos:)
      datos = atributos.to_h.symbolize_keys
      reglas = buscar_reglas!(datos)
      is_nacional = resolver_is_nacional!(datos, reglas)
      regla = reglas.find { |config| config[:is_nacional] == is_nacional }
      validar_flags!(datos)
      cuenta = validar_cuenta_raiz!(datos[:cuenta_contable_id])
      agrupacion_default = datos[:agrupacion_default]
      unless agrupacion_default.present? && AGRUPACIONES.key?(agrupacion_default.to_s) && datos[AGRUPACIONES[agrupacion_default.to_s]]
        raise ErrorOperacion, ['La agrupación por defecto debe estar habilitada en esta configuración.']
      end

      entidad = regla.fetch(:entidad)
      key = regla.fetch(:key)
      ConfiguracionEntidadCuenta.transaction do
        llave = construir_llave_natural(entidad, key, is_nacional, reglas)
        Contabilidad::AdvisoryLock.acquire!("configuracion-entidad-cuenta:#{llave}")
        scope = ConfiguracionEntidadCuenta.where(entidad: entidad, key: key)
        existe = if multimoneda?(reglas)
          if scope.where(is_nacional: nil).exists?
            raise ErrorOperacion, ['Existe una configuración multimoneda histórica sin is_nacional; debe revisarse antes de agregar variantes.']
          end
          scope.where(is_nacional: is_nacional).exists?
        else
          scope.exists?
        end
        if existe
          raise ErrorOperacion, ['Ya existe una configuración contable para esta entidad y clave.']
        end

        ConfiguracionEntidadCuenta.create!(
          descripcion: datos[:descripcion].presence || regla.fetch(:descripcion),
          entidad: entidad,
          key: key,
          is_nacional: is_nacional,
          cuenta_contable: cuenta,
          has_comun: datos[:has_comun],
          has_individual: datos[:has_individual],
          has_categoria: datos[:has_categoria],
          has_sub_categoria: datos[:has_sub_categoria],
          agrupacion_default: agrupacion_default
        )
      end
    end

    private

    def buscar_reglas!(datos)
      entidad = datos[:entidad].to_s
      key = datos[:key].to_s
      reglas = G_CONFIG_ENTIDAD_CUENTA.select { |regla| regla[:entidad].to_s == entidad && regla[:key].to_s == key }
      raise ErrorOperacion, ['La entidad y clave no corresponden a una configuración contable permitida.'] if reglas.empty?

      reglas
    end

    def resolver_is_nacional!(datos, reglas)
      valores_permitidos = reglas.map { |regla| regla[:is_nacional] }.uniq
      valor = datos[:is_nacional]
      if valores_permitidos.length > 1
        unless [true, false].include?(valor) && valores_permitidos.include?(valor)
          raise ErrorOperacion, ['is_nacional debe coincidir con una variante permitida para esta entidad y clave.']
        end
        return valor
      end

      esperado = valores_permitidos.first
      if datos.key?(:is_nacional) && (![true, false].include?(valor) || valor != esperado)
        raise ErrorOperacion, ['is_nacional debe coincidir con una variante permitida para esta entidad y clave.']
      end

      esperado
    end

    def validar_flags!(datos)
      invalidos = FLAGS_BOOLEANOS.reject { |flag| [true, false].include?(datos[flag]) }
      raise ErrorOperacion, ['Las opciones de agrupación deben ser booleanas.'] if invalidos.any?
      raise ErrorOperacion, ['Debe habilitar al menos una agrupación: individual, categoría o subcategoría.'] unless
        %i[has_individual has_categoria has_sub_categoria].any? { |flag| datos[flag] }
    end

    def validar_cuenta_raiz!(id)
      cuenta = CuentaContable.find_by(id: id)
      unless cuenta&.estado && cuenta.is_control && cuenta.cuenta_control_id.nil?
        raise ErrorOperacion, ['Debe seleccionar una cuenta raíz activa de control.']
      end

      cuenta
    end

    def multimoneda?(reglas)
      valores = reglas.map { |regla| regla[:is_nacional] }.uniq
      valores.include?(false) && valores.include?(true)
    end

    def construir_llave_natural(entidad, key, is_nacional, reglas)
      componentes = [entidad, key]
      componentes << is_nacional if multimoneda?(reglas)
      componentes.join(':')
    end
  end
end
