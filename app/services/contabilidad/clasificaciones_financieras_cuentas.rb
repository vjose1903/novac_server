require 'set'

module Contabilidad
  class ClasificacionesFinancierasCuentas
    class ErrorOperacion < StandardError; end

    FECHA_FORMATO = /\A\d{4}-\d{2}-\d{2}\z/.freeze

    def consultar(fecha:)
      fecha = normalizar_fecha!(fecha)
      cuentas = CuentaContable.includes(:cuenta_control).order(:codigo, :id).to_a
      ids = cuentas.map(&:id)
      historico = ClasificacionFinancieraCuenta.where(cuenta_contable_id: ids)
        .where('vigente_desde <= ?', fecha)
        .order(vigente_desde: :desc, id: :desc)
        .group_by(&:cuenta_contable_id)

      serializadas = cuentas.map do |cuenta|
        resuelta = resolver(cuenta, historico)
        {
          id: cuenta.id,
          codigo: cuenta.codigo,
          descripcion: cuenta.descripcion,
          nivel: cuenta.nivel,
          is_control: cuenta.is_control,
          estado: cuenta.estado,
          tipo: cuenta.tipo,
          clasificacion: serializar_resolucion(resuelta)
        }
      end

      faltantes = serializadas.select do |cuenta|
        clasificacion = cuenta[:clasificacion]
        next false if cuenta[:is_control] || !cuenta[:estado]

        dimensiones = case cuenta[:tipo]
        when 'N'
          ['estado_resultados'] if clasificacion&.dig(:estado_resultados, :categoria).nil?
        when 'R'
          ['balance'] if clasificacion&.dig(:balance, :categoria).nil?
        else
          ['tipo_financiero_no_soportado']
        end
        cuenta.merge(dimensiones_faltantes: dimensiones) if dimensiones.present?
      end
      {
        fecha: fecha.iso8601,
        cuentas: serializadas,
        diagnostico: { auxiliares_sin_clasificacion: faltantes }
      }
    end

    # Resuelve la categoría vigente de una cuenta sin recorrer todo el catálogo.
    def categoria_resultados(cuenta:, fecha:)
      fecha = normalizar_fecha!(fecha)
      ids = []
      actual = cuenta
      while actual
        raise ErrorOperacion, 'La jerarquía de cuentas contiene un ciclo.' if ids.include?(actual.id)
        ids << actual.id
        actual = actual.cuenta_control
      end
      opciones = ClasificacionFinancieraCuenta.where(cuenta_contable_id: ids)
        .where('vigente_desde <= ?', fecha).order(vigente_desde: :desc, id: :desc).group_by(&:cuenta_contable_id)
      resolver_dimension(cuenta, opciones, :estado_resultados_categoria)
    end

    def guardar!(atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para registrar una clasificación.' unless actor

      cuenta_id = entero_positivo!(atributos[:cuenta_contable_id], 'cuenta_contable_id')
      fecha = normalizar_fecha!(atributos[:vigente_desde])
      resultados = atributos[:estado_resultados_categoria].presence
      balance = atributos[:balance_categoria].presence
      motivo = atributos[:motivo].to_s.strip
      confirmar_reinterpretacion = atributos[:confirmar_reinterpretacion_historica]
      unless confirmar_reinterpretacion.nil? || confirmar_reinterpretacion == true || confirmar_reinterpretacion == false
        raise ErrorOperacion, 'La confirmación de reinterpretación histórica debe ser verdadera o falsa.'
      end
      confirmar_reinterpretacion = confirmar_reinterpretacion == true
      raise ErrorOperacion, 'Indique al menos una dimensión; use “heredar” para dejar de sobrescribirla y continuar la herencia.' if resultados.blank? && balance.blank?
      raise ErrorOperacion, 'La categoría de Estado de Resultados no es válida.' if resultados.present? && !ClasificacionFinancieraCuenta::ESTADO_RESULTADOS_CATEGORIAS.include?(resultados)
      raise ErrorOperacion, 'La categoría de Balance no es válida.' if balance.present? && !ClasificacionFinancieraCuenta::BALANCE_CATEGORIAS.include?(balance)
      raise ErrorOperacion, 'El motivo es obligatorio y no puede superar 500 caracteres.' if motivo.blank? || motivo.length > 500

      ClasificacionFinancieraCuenta.transaction do
        Contabilidad::AdvisoryLock.acquire!('clasificacion-financiera-cuentas')
        cuenta = CuentaContable.find_by(id: cuenta_id)
        raise ErrorOperacion, 'La cuenta contable no existe.' unless cuenta
        validar_dimension_por_tipo!(cuenta, resultados, balance)

        ids_afectados = ids_subarbol(cuenta.id)
        CuentaContable.where(id: ids_afectados).order(:id).lock.load
        if ClasificacionFinancieraCuenta.exists?(cuenta_contable_id: cuenta.id, vigente_desde: fecha)
          raise ErrorOperacion, 'Ya existe una clasificación para esta cuenta y fecha. Registre otra fecha de vigencia.'
        end
        reinterpretacion_historica = bloquear_si_reinterpreta_asientos!(
          ids_afectados, fecha, confirmar: confirmar_reinterpretacion
        )

        ClasificacionFinancieraCuenta.create!(
          cuenta_contable: cuenta,
          vigente_desde: fecha,
          estado_resultados_categoria: resultados,
          balance_categoria: balance,
          reinterpretacion_historica: reinterpretacion_historica,
          actor: actor,
          motivo: motivo
        )
      end
    rescue ActiveRecord::RecordNotUnique
      raise ErrorOperacion, 'Ya existe una clasificación para esta cuenta y fecha.'
    end

    def guardar_default!(cuenta:, declaracion:)
      categoria_resultados = declaracion&.fetch(:estado_resultados_categoria, nil)
      categoria_balance = declaracion&.fetch(:balance_categoria, nil)
      return if categoria_resultados.blank? && categoria_balance.blank?

      attrs = {
        cuenta_contable: cuenta,
        vigente_desde: ClasificacionFinancieraCuenta::FECHA_BASE_DEFAULT
      }
      clasificacion = ClasificacionFinancieraCuenta.find_by(attrs)
      return clasificacion if clasificacion

      ClasificacionFinancieraCuenta.create!(
        **attrs,
        estado_resultados_categoria: categoria_resultados,
        balance_categoria: categoria_balance,
        actor: nil,
        motivo: 'Clasificación declarativa del catálogo estándar.'
      )
    end

    private

    def normalizar_fecha!(valor)
      texto = valor.to_s
      raise ErrorOperacion, 'La fecha debe tener el formato YYYY-MM-DD.' unless texto.match?(FECHA_FORMATO)

      Date.iso8601(texto)
    rescue Date::Error
      raise ErrorOperacion, 'La fecha no es válida.'
    end

    def entero_positivo!(valor, nombre)
      numero = Integer(valor, 10)
      raise ErrorOperacion, "#{nombre} debe ser un entero positivo." unless numero.positive?
      numero
    rescue ArgumentError, TypeError
      raise ErrorOperacion, "#{nombre} debe ser un entero positivo."
    end

    def validar_dimension_por_tipo!(cuenta, resultados, balance)
      case cuenta.tipo
      when 'N'
        return if resultados.present? && balance.blank?
        raise ErrorOperacion, 'Las cuentas nominales (tipo N) requieren una categoría de Estado de Resultados y no admiten una categoría de Balance.'
      when 'R'
        return if balance.present? && resultados.blank?
        raise ErrorOperacion, 'Las cuentas reales (tipo R) requieren una categoría de Balance y no admiten una categoría de Estado de Resultados.'
      else
        raise ErrorOperacion, "El tipo financiero '#{cuenta.tipo}' no está soportado para clasificaciones."
      end
    end

    def resolver(cuenta, clasificaciones)
      {
        estado_resultados: resolver_dimension(cuenta, clasificaciones, :estado_resultados_categoria),
        balance: resolver_dimension(cuenta, clasificaciones, :balance_categoria)
      }
    end

    def resolver_dimension(cuenta, clasificaciones, atributo)
      visitados = Set.new
      actual = cuenta
      while actual
        raise ErrorOperacion, 'La jerarquía de cuentas contiene un ciclo.' unless visitados.add?(actual.id)

        opciones = clasificaciones[actual.id] || []
        raise ErrorOperacion, "Hay más de una clasificación vigente para la cuenta #{actual.codigo}." if opciones.length > 1 && opciones[0].vigente_desde == opciones[1].vigente_desde
        clasificacion = opciones.find { |opcion| opcion.public_send(atributo).present? }
        if clasificacion
          categoria = clasificacion.public_send(atributo)
          if categoria != 'heredar'
            return {
              categoria: categoria,
              cuenta_clasificacion_id: actual.id,
              cuenta_clasificacion_codigo: actual.codigo,
              vigente_desde: clasificacion.vigente_desde.iso8601,
              reinterpretacion_historica: clasificacion.reinterpretacion_historica
            }
          end
        end

        actual = actual.cuenta_control
      end
      nil
    end

    def serializar_resolucion(resuelta)
      return nil if resuelta[:estado_resultados].nil? && resuelta[:balance].nil?
      resuelta
    end

    def ids_subarbol(cuenta_id)
      sql = CuentaContable.sanitize_sql_array([<<~SQL.squish, cuenta_id])
        WITH RECURSIVE cuentas(id) AS (
          SELECT id FROM cuentas_contables WHERE id = ?
          UNION
          SELECT hija.id FROM cuentas_contables hija
          INNER JOIN cuentas padre ON hija.cuenta_control_id = padre.id
        )
        SELECT id FROM cuentas
      SQL
      CuentaContable.connection.select_values(sql).map(&:to_i)
    end

    def bloquear_si_reinterpreta_asientos!(cuenta_ids, fecha, confirmar:)
      asientos_validados = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta_ids)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
      if asientos_validados.where(cabezas_asientos_contables: { fecha_equivalente: nil }).exists?
        raise ErrorOperacion, 'La clasificación no puede guardarse mientras existan asientos validados sin fecha para esta cuenta o sus descendientes; complete o reconcilie esas fechas primero.'
      end
      afectaria_asientos = asientos_validados
        .where('cabezas_asientos_contables.fecha_equivalente >= ?', fecha).exists?
      if afectaria_asientos && !confirmar
        raise ErrorOperacion, 'La fecha de vigencia reinterpretaría asientos ya contabilizados para esta cuenta o sus descendientes. Confirme explícitamente la reinterpretación histórica o use una fecha posterior.'
      end

      afectaria_asientos
    end
  end
end
