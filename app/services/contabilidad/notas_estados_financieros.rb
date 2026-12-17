require 'digest'
require 'json'

module Contabilidad
  class NotasEstadosFinancieros
    class Error < StandardError; end
    FILTROS = %i[desde hasta anterior_desde anterior_hasta].freeze

    def guardar!(atributos:, actor:)
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.persisted?
      filtros = atributos.slice(*FILTROS)
      NotaEstadoFinanciero.transaction(isolation: :repeatable_read) do
        clave = atributos[:clave].to_s
        AdvisoryLock.acquire!("nota-estado-financiero:#{clave}:#{filtros.values.join(':')}")
        estados = EstadosComparativos.new.consultar(**filtros)
        raise Error, 'Los estados tienen pendientes o diferencias; concílielos antes de aprobar una nota.' unless estados[:oficial]
        cuenta_id = atributos[:cuenta_contable_id].presence
        if cuenta_id && !CuentaContable.exists?(id: cuenta_id)
          raise Error, 'No existe la cuenta referenciada.'
        end
        version = NotaEstadoFinanciero.where(filtros.merge(clave: clave)).maximum(:version).to_i + 1
        snapshot = canonical(estados)
        NotaEstadoFinanciero.create!(filtros.merge(clave: clave, version: version, titulo: atributos[:titulo],
          contenido: atributos[:contenido], referencia: atributos[:referencia], cuenta_contable_id: cuenta_id,
          user: actor, estados_snapshot: snapshot, huella: huella(snapshot)))
      end
    rescue EstadosComparativos::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      raise Error, error.message
    end

    def estado(nota)
      filtros = FILTROS.to_h { |key| [key, nota.public_send(key).iso8601] }
      actual = canonical(EstadosComparativos.new.consultar(**filtros))
      { nota: nota, estados_modificados: huella(actual) != nota.huella }
    rescue EstadosComparativos::Error => error
      { nota: nota, estados_modificados: true, bloqueo_actual: error.message }
    end

    private

    def canonical(valor)
      JSON.parse(JSON.generate(AsientosAutomaticos::IdentidadEvento.canonicalizar(valor)))
    end

    def huella(valor)
      Digest::SHA256.hexdigest(JSON.generate(AsientosAutomaticos::IdentidadEvento.canonicalizar(valor)))
    end
  end
end
