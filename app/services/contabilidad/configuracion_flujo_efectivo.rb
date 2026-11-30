require 'set'

module Contabilidad
  class ConfiguracionFlujoEfectivo
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'configuracion-flujo-efectivo'.freeze
    FECHA_FORMATO = /\A\d{4}-\d{2}-\d{2}\z/.freeze
    MENSAJE_DIAGNOSTICO = 'Diagnóstico del mayor GL; no confirma conciliación ni liquidación bancaria.'.freeze

    def consultar(fecha:)
      fecha = normalizar_fecha!(fecha, 'fecha')
      ultima = ::ConfiguracionFlujoEfectivo.includes(cuentas_efectivo_configuradas: :cuenta_contable)
        .where('publicada_at IS NOT NULL').order(version: :desc).first
      configuracion = ::ConfiguracionFlujoEfectivo.includes(cuentas_efectivo_configuradas: :cuenta_contable)
        .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
        .order(vigente_desde: :desc, version: :desc).first

      {
        fecha: fecha.iso8601,
        ultima_vigente_desde: ultima&.vigente_desde&.iso8601,
        proxima_fecha_publicable: ultima ? (ultima.vigente_desde + 1.day).iso8601 : nil,
        ultima_configuracion: serializar(ultima),
        configuracion: serializar(configuracion),
        configurada: configuracion.present?,
        diagnosticos: configuracion ? [] : ['No existe una configuración de efectivo y equivalentes vigente para esta fecha.']
      }
    end

    def publicar!(atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para publicar la configuración.' unless actor

      fecha = normalizar_fecha!(atributos[:vigente_desde], 'vigente_desde')
      motivo = atributos[:motivo].to_s.strip
      raise ErrorOperacion, 'El motivo es obligatorio y no puede superar 500 caracteres.' if motivo.blank? || motivo.length > 500
      filas = normalizar_cuentas!(atributos[:cuentas])
      raise ErrorOperacion, 'Seleccione al menos una cuenta de efectivo o equivalentes.' if filas.empty?

      ::ConfiguracionFlujoEfectivo.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        ultima = ::ConfiguracionFlujoEfectivo.order(version: :desc).lock.first
        if ultima && fecha <= ultima.vigente_desde
          raise ErrorOperacion, 'La nueva fecha de vigencia debe ser posterior a la última configuración publicada.'
        end

        cuentas = validar_cuentas!(filas)
        validar_no_duplicar_ancestros!(cuentas)
        inactivas = cuentas.select { |cuenta| !cuenta.estado }
        if inactivas.any?
          labels = inactivas.map { |cuenta| "#{cuenta.codigo} - #{cuenta.descripcion}" }
          raise ErrorOperacion, "No se pueden agregar cuentas inactivas sin confirmación explícita; revise: #{labels.join(', ')}. Las versiones anteriores conservan sus cuentas históricas."
        end

        configuracion = ::ConfiguracionFlujoEfectivo.new(
          version: (ultima&.version || 0) + 1,
          vigente_desde: fecha,
          motivo: motivo,
          user_creacion: actor,
          publicada_at: Time.current
        )
        filas.each do |fila|
          configuracion.cuentas_efectivo_configuradas.build(
            cuenta_contable: cuentas.fetch(fila[:cuenta_contable_id]),
            clasificacion: fila[:clasificacion],
            restringida: fila[:restringida]
          )
        end
        configuracion.iniciar_publicacion!
        begin
          configuracion.save!
        ensure
          configuracion.finalizar_publicacion!
        end
        configuracion
      end
    rescue ActiveRecord::RecordNotUnique
      raise ErrorOperacion, 'La versión o fecha de vigencia ya fue publicada. Vuelva a cargar la configuración e intente con una fecha posterior.'
    end

    def diagnosticar(desde:, hasta:)
      fecha_desde = normalizar_fecha!(desde, 'desde')
      fecha_hasta = normalizar_fecha!(hasta, 'hasta')
      raise ErrorOperacion, 'La fecha desde no puede ser posterior a hasta.' if fecha_desde > fecha_hasta

      configuracion = ::ConfiguracionFlujoEfectivo.includes(cuentas_efectivo_configuradas: :cuenta_contable)
        .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha_hasta)
        .order(vigente_desde: :desc, version: :desc).first
      miembros = configuracion&.cuentas_efectivo_configuradas&.to_a || []
      ids_configurados = miembros.map(&:cuenta_contable_id).uniq
      bancos = CuentaBancaria.includes(:divisa, :cuenta_contable, :cuenta_contable_prima).to_a
      enlaces_banco = bancos.flat_map { |banco| enlaces_contables_bancarios(banco) }
      ids_consultados = (ids_configurados + enlaces_banco.map { |enlace| enlace[:cuenta].id }).uniq
      saldos = saldos_gl(ids_consultados, fecha_desde, fecha_hasta)
      miembros_por_id = miembros.index_by(&:cuenta_contable_id)

      cuentas = ids_configurados.map do |id|
        cuenta = miembros_por_id.fetch(id).cuenta_contable
        saldo = saldos[id] || saldo_cero
        {
          cuenta: serializar_cuenta(cuenta),
          clasificacion: miembros_por_id.fetch(id).clasificacion,
          restringida: miembros_por_id.fetch(id).restringida,
          debitos: decimal_string(saldo[:debitos]),
          creditos: decimal_string(saldo[:creditos]),
          neto_movimiento: decimal_string(saldo[:debitos] - saldo[:creditos]),
          ultima_fecha_posting: saldo[:ultima_fecha]&.iso8601,
          cuenta_activa: cuenta.estado
        }
      end

      bancos_agrupados = enlaces_banco.group_by { |enlace| enlace[:cuenta].id }
      cuentas_bancarias_no_incluidas = bancos_agrupados.filter_map do |cuenta_id, enlaces|
        next if ids_configurados.include?(cuenta_id)

        cuenta = enlaces.first[:cuenta]
        {
          cuenta_contable: serializar_cuenta(cuenta),
          cuentas_bancarias: enlaces.map { |enlace| serializar_enlace_bancario(enlace) },
          debitos: decimal_string(saldos.dig(cuenta_id, :debitos) || BigDecimal('0')),
          creditos: decimal_string(saldos.dig(cuenta_id, :creditos) || BigDecimal('0')),
          neto_movimiento: decimal_string((saldos.dig(cuenta_id, :debitos) || BigDecimal('0')) - (saldos.dig(cuenta_id, :creditos) || BigDecimal('0'))),
          cuenta_activa: cuenta.estado
        }
      end

      {
        filtros: { desde: fecha_desde.iso8601, hasta: fecha_hasta.iso8601 },
        configuracion_version: configuracion&.version,
        cuentas: cuentas,
        cuentas_bancarias_no_incluidas: cuentas_bancarias_no_incluidas,
        advertencias: advertencias(cuentas, enlaces_banco, ids_configurados, miembros_por_id, bancos_agrupados, saldos),
        alcance: MENSAJE_DIAGNOSTICO
      }
    end

    private

    def normalizar_fecha!(valor, nombre)
      texto = valor.to_s
      raise ErrorOperacion, "#{nombre} debe tener el formato YYYY-MM-DD." unless texto.match?(FECHA_FORMATO)

      Date.iso8601(texto)
    rescue Date::Error
      raise ErrorOperacion, "#{nombre} no es una fecha válida."
    end

    def normalizar_cuentas!(values)
      raise ErrorOperacion, 'cuentas debe ser una lista.' unless values.is_a?(Array)

      filas = values.map.with_index do |raw, index|
        item = raw.respond_to?(:to_h) ? raw.to_h.symbolize_keys : nil
        raise ErrorOperacion, "La cuenta en la posición #{index + 1} no es válida." unless item

        id = Integer(item[:cuenta_contable_id].to_s, 10)
        raise ErrorOperacion, 'El identificador de cuenta debe ser positivo.' unless id.positive?
        clasificacion = item[:clasificacion].to_s
        raise ErrorOperacion, 'La clasificación debe ser efectivo o equivalente.' unless CuentaEfectivoConfigurada::CLASIFICACIONES.include?(clasificacion)
        unless item[:restringida] == true || item[:restringida] == false
          raise ErrorOperacion, 'Debe indicar restringida como verdadero o falso para cada cuenta.'
        end

        { cuenta_contable_id: id, clasificacion: clasificacion, restringida: item[:restringida] }
      rescue ArgumentError, TypeError
        raise ErrorOperacion, "El identificador de cuenta en la posición #{index + 1} no es válido."
      end
      raise ErrorOperacion, 'No se permiten cuentas repetidas en una versión.' unless filas.map { |fila| fila[:cuenta_contable_id] }.uniq.length == filas.length

      filas
    end

    def validar_cuentas!(filas)
      ids = filas.map { |fila| fila[:cuenta_contable_id] }
      cuentas = CuentaContable.where(id: ids).order(:id).lock.index_by(&:id)
      raise ErrorOperacion, 'Una o más cuentas no existen.' unless cuentas.length == ids.length
      cuentas.each_value do |cuenta|
        unless cuenta.tipo == 'R' && !cuenta.is_control
          raise ErrorOperacion, "La cuenta #{cuenta.codigo} debe ser real (tipo R) y auxiliar; no se admiten controles ni cuentas nominales."
        end
      end
      cuentas
    end

    def validar_no_duplicar_ancestros!(cuentas)
      ids = cuentas.keys.to_set
      cuentas.each_value do |cuenta|
        actual = cuenta.cuenta_control
        visitados = Set.new([cuenta.id])
        while actual
          raise ErrorOperacion, 'La jerarquía de cuentas contiene un ciclo.' unless visitados.add?(actual.id)
          raise ErrorOperacion, 'No seleccione a la vez una cuenta y otra cuenta descendiente.' if ids.include?(actual.id)

          actual = actual.cuenta_control
        end
      end
    end

    def saldos_gl(cuenta_ids, desde, hasta)
      return {} if cuenta_ids.empty?

      rows = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta_ids)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: desde..hasta })
        .group(:cuenta_contable_auxiliar_id)
        .pluck(
          :cuenta_contable_auxiliar_id,
          Arel.sql('COALESCE(SUM(COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito::numeric, 0)), 0)'),
          Arel.sql('COALESCE(SUM(COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito::numeric, 0)), 0)'),
          Arel.sql('MAX(cabezas_asientos_contables.fecha_equivalente)')
        )
      rows.each_with_object({}) do |(id, debitos, creditos, ultima_fecha), memo|
        memo[id] = { debitos: BigDecimal(debitos.to_s), creditos: BigDecimal(creditos.to_s), ultima_fecha: ultima_fecha }
      end
    end

    def saldo_cero
      { debitos: BigDecimal('0'), creditos: BigDecimal('0'), ultima_fecha: nil }
    end

    def decimal_string(value)
      format('%.6f', BigDecimal(value.to_s))
    end

    def enlaces_contables_bancarios(banco)
      enlaces = []
      enlaces << { banco: banco, cuenta: banco.cuenta_contable, rol: 'principal' } if banco.cuenta_contable
      enlaces << { banco: banco, cuenta: banco.cuenta_contable_prima, rol: 'extranjera' } if banco.cuenta_contable_prima
      enlaces
    end

    def advertencias(cuentas, enlaces_banco, ids_configurados, miembros, bancos_agrupados, saldos)
      mensajes = []
      cuentas.each do |fila|
        id = fila.dig(:cuenta, :id)
        mensajes << "La cuenta #{fila.dig(:cuenta, :codigo)} está restringida; su tratamiento operativo aún no está configurado." if miembros[id]&.restringida
        mensajes << "La cuenta #{fila.dig(:cuenta, :codigo)} está inactiva y conserva movimientos en el rango." if !fila[:cuenta_activa] && (BigDecimal(fila[:debitos]) != 0 || BigDecimal(fila[:creditos]) != 0)
        mensajes << "La cuenta #{fila.dig(:cuenta, :codigo)} no tiene movimientos en el rango consultado." if fila[:ultima_fecha_posting].nil?
      end
      enlaces_banco.each do |enlace|
        next if ids_configurados.include?(enlace[:cuenta].id)

        mensajes << "La cuenta bancaria #{enlace[:banco].descripcion} enlaza #{enlace[:cuenta].codigo}, que no fue seleccionada explícitamente."
        saldo = saldos[enlace[:cuenta].id] || saldo_cero
        if !enlace[:cuenta].estado && (saldo[:debitos].nonzero? || saldo[:creditos].nonzero?)
          mensajes << "La cuenta bancaria enlazada #{enlace[:cuenta].codigo} está inactiva y tuvo movimientos en el rango."
        end
      end
      bancos_agrupados.each do |cuenta_id, enlaces|
        next unless enlaces.length > 1

        codigo = enlaces.first[:cuenta].codigo
        mensajes << "#{enlaces.length} enlaces bancarios comparten la cuenta GL #{codigo}; el diagnóstico la suma una sola vez."
      end
      enlaces_banco.each do |enlace|
        next unless enlace[:banco].is_nacional == false

        mensajes << "La cuenta GL #{enlace[:cuenta].codigo} está enlazada a una cuenta bancaria extranjera (#{enlace[:banco].divisa&.nombre}). No se realiza conversión ni conciliación."
      end
      mensajes.uniq
    end

    def serializar(configuracion)
      return nil unless configuracion

      {
        id: configuracion.id,
        version: configuracion.version,
        vigente_desde: configuracion.vigente_desde.iso8601,
        motivo: configuracion.motivo,
        publicada_at: configuracion.publicada_at,
        user_creacion_id: configuracion.user_creacion_id,
        cuentas: configuracion.cuentas_efectivo_configuradas.map do |fila|
          {
            cuenta_contable: serializar_cuenta(fila.cuenta_contable),
            clasificacion: fila.clasificacion,
            restringida: fila.restringida
          }
        end
      }
    end

    def serializar_cuenta(cuenta)
      {
        id: cuenta.id,
        codigo: cuenta.codigo,
        descripcion: cuenta.descripcion,
        label: cuenta.label,
        estado: cuenta.estado
      }
    end

    def serializar_enlace_bancario(enlace)
      {
        descripcion: enlace[:banco].descripcion,
        divisa: enlace[:banco].divisa&.nombre,
        is_nacional: enlace[:banco].is_nacional,
        rol: enlace[:rol]
      }
    end
  end
end
