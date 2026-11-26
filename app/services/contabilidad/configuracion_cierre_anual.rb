module Contabilidad
  class ConfiguracionCierreAnual
    SINGLETON_LOCK_KEY = 'configuracion_cierre_anual_principal'.freeze

    def opciones
      cuentas = CuentaContable.where(estado: true, is_control: false).order(:codigo)
      {
        cuentas_puente: serializar_cuentas(cuentas.where(tipo: TipoGrupo.real)),
        cuentas_acumulacion: serializar_cuentas(cuentas.where(tipo: TipoGrupo.real)),
        cuentas_nominales: serializar_cuentas(cuentas.where(tipo: TipoGrupo.nominal))
      }
    end

    def diagnosticos(configuracion)
      return ['No se ha registrado la configuración de cierre anual.'] unless configuracion

      configuracion.valid?
      configuracion.errors.full_messages
    end

    def guardar!(atributos:, actor:)
      campos_requeridos = %i[cuenta_puente_id cuenta_acumulacion_id alcance_cuentas_nominales]
      faltantes = campos_requeridos.select { |campo| atributos[campo].blank? }
      if faltantes.any?
        raise ArgumentError, "Faltan campos obligatorios: #{faltantes.join(', ')}."
      end

      cuenta_puente_id = atributos[:cuenta_puente_id]
      cuenta_acumulacion_id = atributos[:cuenta_acumulacion_id]
      alcance = atributos[:alcance_cuentas_nominales]
      ids_nominales = normalizar_ids(atributos[:cuentas_nominales_ids])

      ConfiguracionCierreAnual.transaction do
        Contabilidad::AdvisoryLock.acquire!(SINGLETON_LOCK_KEY)
        configuracion = ConfiguracionCierreAnual.find_or_initialize_by(singleton_key: 'principal')
        configuracion.assign_attributes(
          cuenta_puente_id: cuenta_puente_id,
          cuenta_acumulacion_id: cuenta_acumulacion_id,
          alcance_cuentas_nominales: alcance,
          user_actualizacion: actor
        )
        if alcance != 'seleccion_manual' && ids_nominales.any?
          raise ArgumentError, 'No envíe cuentas seleccionadas cuando el alcance incluye todas las cuentas nominales.'
        end
        cuentas = if alcance == 'seleccion_manual'
          CuentaContable.where(id: ids_nominales, estado: true, is_control: false, tipo: TipoGrupo.nominal).order(:id).to_a
        else
          []
        end
        if cuentas.length != ids_nominales.length && alcance == 'seleccion_manual'
          configuracion.errors.add(:cuentas_nominales, 'incluye cuentas inexistentes, inactivas o que no son nominales auxiliares.')
          raise ActiveRecord::RecordInvalid, configuracion
        end

        configuracion.cuentas_nominales_cierre_anual = cuentas.map do |cuenta|
          CuentaNominalCierreAnual.new(cuenta_contable: cuenta)
        end
        configuracion.save!
        configuracion
      end
    end

    def serializar(configuracion)
      return nil unless configuracion

      {
        id: configuracion.id,
        cuenta_puente: serializar_cuenta(configuracion.cuenta_puente),
        cuenta_acumulacion: serializar_cuenta(configuracion.cuenta_acumulacion),
        alcance_cuentas_nominales: configuracion.alcance_cuentas_nominales,
        cuentas_nominales: configuracion.cuentas_nominales.order(:codigo).map { |cuenta| serializar_cuenta(cuenta) },
        actualizado_por_id: configuracion.user_actualizacion_id,
        updated_at: configuracion.updated_at
      }
    end

    private

    def normalizar_ids(values)
      ids = Array(values).reject(&:blank?).map do |value|
        Integer(value.to_s, 10)
      rescue TypeError, ArgumentError
        raise ArgumentError, 'Las cuentas nominales seleccionadas no son válidas.'
      end
      raise ArgumentError, 'No se permiten cuentas nominales duplicadas.' unless ids.uniq.length == ids.length
      ids
    end

    def serializar_cuentas(cuentas)
      cuentas.includes(:grupo_cuenta).map { |cuenta| serializar_cuenta(cuenta) }
    end

    def serializar_cuenta(cuenta)
      { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion, label: cuenta.label }
    end
  end
end
