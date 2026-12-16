module Contabilidad
  class ConfiguracionCierreAnual
    SINGLETON_LOCK_KEY = 'configuracion_cierre_anual_principal'.freeze
    POLITICAS = {
      fecha_reverso: [
        { value: 'periodo_original', label: 'Reabrir el período original y registrar allí el reverso.', example: 'Al cerrar 2025, se reabre diciembre y el reverso se fecha el 31/12/2025.' },
        { value: 'siguiente_periodo_abierto', label: 'Registrar un ajuste en el primer período abierto posterior, sin reabrir el ejercicio histórico.', example: 'Si enero de 2027 es el siguiente período abierto, el ajuste se registra el 01/01/2027 y 2025 permanece cerrado.' }
      ],
      tratamiento_dimensiones: [
        { value: 'por_entidad', label: 'Conservar `entidad_type` e `entidad_id` en cada línea y en su reverso.', example: 'Si dos clientes comparten una cuenta, el cierre y su reverso mantienen cada saldo ligado al mismo cliente.' },
        { value: 'consolidado', label: 'Agrupar por cuenta y dejar vacíos `entidad_type` e `entidad_id`.', example: 'Los saldos de dos entidades que comparten una cuenta se presentan juntos en una línea consolidada.' }
      ],
      nominal_inactiva: [
        { value: 'incluir_saldo', label: 'Con alcance total, incluir cuentas nominales inactivas o sin estado que conserven saldo.', example: 'En Todas las cuentas nominales, una cuenta de ingreso inactiva o con estado desconocido y saldo se incluye en el cierre.' },
        { value: 'bloquear_con_saldo', label: 'Con alcance total, detener el cierre si una cuenta nominal inactiva o sin estado tiene saldo distinto de cero.', example: 'En Todas las cuentas nominales, el sistema identifica cuentas inactivas o con estado desconocido para resolverlas antes del cierre.' }
      ]
    }.freeze
    POLICY_FIELDS = %i[fecha_reverso tratamiento_dimensiones nominal_inactiva].freeze

    def opciones
      cuentas = CuentaContable.where(estado: true, is_control: false).order(:codigo)
      {
        cuentas_puente: serializar_cuentas(cuentas.where(tipo: TipoGrupo.real)),
        cuentas_acumulacion: serializar_cuentas(cuentas.where(tipo: TipoGrupo.real)),
        cuentas_nominales: serializar_cuentas(cuentas.where(tipo: TipoGrupo.nominal)),
        politicas: POLITICAS
      }
    end

    def diagnosticos(configuracion)
      return ['No se ha registrado la configuración de cierre anual.'] unless configuracion

      configuracion.valid?
      configuracion.errors.full_messages + POLICY_FIELDS.filter_map do |field|
        "Debe seleccionar una política para #{field.to_s.humanize.downcase}." if configuracion.public_send(field).blank?
      end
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

      ::ConfiguracionCierreAnual.transaction do
        Contabilidad::AdvisoryLock.acquire!(SINGLETON_LOCK_KEY)
        configuracion = ::ConfiguracionCierreAnual.find_or_initialize_by(singleton_key: 'principal')
        if configuracion.new_record?
          missing_policies = POLICY_FIELDS.select { |field| atributos[field].blank? }
          if missing_policies.any?
            raise ArgumentError, "Al crear la configuración debe indicar: #{missing_policies.join(', ')}."
          end
        else
          missing_policies = POLICY_FIELDS.select do |field|
            atributos[field].blank? && configuracion.public_send(field).blank?
          end
          if missing_policies.any?
            raise ArgumentError, "Debe indicar las políticas pendientes: #{missing_policies.join(', ')}."
          end
          blank_policy = POLICY_FIELDS.select { |field| atributos.key?(field) && atributos[field].blank? }
          if blank_policy.any?
            raise ArgumentError, "No se pueden quitar políticas ya configuradas: #{blank_policy.join(', ')}."
          end
        end

        configuracion.assign_attributes(
          cuenta_puente_id: cuenta_puente_id,
          cuenta_acumulacion_id: cuenta_acumulacion_id,
          alcance_cuentas_nominales: alcance,
          user_actualizacion: actor
        )
        POLICY_FIELDS.each do |field|
          configuracion.public_send("#{field}=", atributos[field]) if atributos.key?(field)
        end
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
        fecha_reverso: configuracion.fecha_reverso,
        tratamiento_dimensiones: configuracion.tratamiento_dimensiones,
        nominal_inactiva: configuracion.nominal_inactiva,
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
