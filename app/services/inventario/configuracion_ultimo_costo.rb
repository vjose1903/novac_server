module Inventario
  class ConfiguracionUltimoCosto
    class Error < StandardError; end
    class Conflicto < Error; end

    CAMPOS = %i[vigente_desde motivo tratamiento_transitoria fuente sin_fuente cuenta_transitoria_id cuenta_costo_ventas_id diferencias reversas cierre].freeze
    LOCK_KEY = 'inventario-politica-ultimo-costo'.freeze

    def mostrar
      historial = PoliticaUltimoCosto.order(version: :desc).map { |politica| serializar(politica) }
      {
        actual: historial.first, historial: historial, opciones: PoliticaUltimoCosto::OPCIONES,
        cuentas_transitorias: cuentas(2), cuentas_costo_ventas: cuentas(5),
        capacidad_operativa: UltimoCosto.habilitado?
      }
    end

    def publicar!(atributos:, actor:)
      raise Error, 'Debe iniciar sesión.' unless actor
      desconocidos = atributos.keys.map(&:to_sym) - CAMPOS - [:expected_version]
      raise Error, 'La solicitud contiene campos desconocidos.' if desconocidos.any?
      version = Integer(atributos[:expected_version].to_s, 10)
      fecha = Date.iso8601(atributos[:vigente_desde].to_s)
      PoliticaUltimoCosto.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        anterior = PoliticaUltimoCosto.order(version: :desc).first
        raise Conflicto, 'La política cambió. Recargue antes de guardar.' unless version == (anterior&.version || 0)
        raise Error, 'La vigencia no puede ser anterior a hoy ni a la última versión.' if fecha < Date.current || (anterior && fecha <= anterior.vigente_desde)

        # Bloquear cuentas y controles durante la publicación; la operación futura
        # deberá volver a validar sus condiciones al aplicar la política.
        ids = %i[cuenta_transitoria_id cuenta_costo_ventas_id].map { |campo| atributos[campo] }
        cuentas_bloqueadas = CuentaContable.where(id: ids).order(:id).lock.to_a
        CuentaContable.where(id: cuentas_bloqueadas.map(&:cuenta_control_id).compact).order(:id).lock.load
        GrupoCuenta.where(id: cuentas_bloqueadas.map(&:grupo_cuenta_id)).order(:id).lock.load
        snapshot = %i[cuenta_transitoria_id cuenta_costo_ventas_id].to_h do |campo|
          cuenta = cuentas_bloqueadas.find { |c| c.id.to_s == atributos[campo].to_s }
          [campo.to_s, cuenta && { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion,
            grupo: cuenta.grupo_cuenta&.grupo, origen: cuenta.origen, tipo: cuenta.tipo }]
        end
        PoliticaUltimoCosto.create!(atributos.slice(*CAMPOS).merge(version: version + 1,
          vigente_desde: fecha, actor: actor, cuentas_snapshot: snapshot))
      end
    rescue ArgumentError, TypeError
      raise Error, 'La versión esperada o la fecha de vigencia no es válida.'
    rescue ActiveRecord::RecordNotUnique
      raise Conflicto, 'La política cambió. Recargue antes de guardar.'
    end

    private

    def serializar(p)
      p.attributes.symbolize_keys.slice(*CAMPOS, :id, :version, :created_at, :actor_id, :cuentas_snapshot)
    end

    def cuentas(grupo)
      CuentaContable.where(estado: true, tipo: (grupo == 2 ? 'R' : 'N'), is_control: false, origen: (grupo == 2 ? 'C' : 'D'))
        .includes(:cuenta_control, :grupo_cuenta).order(:codigo).filter_map do |cuenta|
          next unless PoliticaUltimoCosto.cuenta_elegible?(cuenta, grupo)
          { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label }
        end
    end
  end
end
