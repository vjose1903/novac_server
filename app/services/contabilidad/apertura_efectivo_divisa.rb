require 'bigdecimal'

module Contabilidad
  class AperturaEfectivoDivisa
    class ErrorOperacion < StandardError; end
    PREFIJO_ASIENTO = 'APERTURA EFECTIVO FX:'.freeze
    FUENTE_TASA = 'manual'.freeze

    def mostrar(periodo_fiscal_id: nil)
      apertura = ::AperturaEfectivoDivisa.where(estado: %w[borrador aprobada])
        .includes(:periodo_fiscal, :configuracion_flujo_efectivo, detalles: :divisa).order(id: :desc).first
      if apertura
        periodo = apertura.periodo_fiscal
      elsif periodo_fiscal_id.present?
        periodo = obtener_periodo!(periodo_fiscal_id, require_open: true)
      else
        return {
          periodos: PeriodoFiscal.where(estado: true, is_open: true).order(fecha_inicio: :desc)
            .map { |item| { id: item.id, fecha_inicio: item.fecha_inicio, fecha_cierre: item.fecha_cierre } },
          apertura: nil, apertura_aprobada: false, cobertura_efe_habilitada: false
        }
      end
      {
        periodo_fiscal: { id: periodo.id, fecha_inicio: periodo.fecha_inicio, fecha_cierre: periodo.fecha_cierre },
        configuracion_version: apertura&.configuracion_flujo_efectivo&.version || configuracion_vigente(periodo.fecha_inicio)&.version,
        cuentas_efectivo: if apertura&.estado == 'aprobada'
          apertura.detalles.map { |detalle| { id: detalle.cuenta_contable_id, codigo: detalle.cuenta_codigo_snapshot, descripcion: detalle.cuenta_descripcion_snapshot } }.uniq { |cuenta| cuenta[:id] }
        elsif apertura
          apertura.configuracion_flujo_efectivo.cuentas_efectivo_configuradas.includes(:cuenta_contable).map(&:cuenta_contable)
            .select { |cuenta| cuenta.estado && cuenta.tipo == 'R' && !cuenta.is_control }
            .map { |cuenta| { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion } }
        else
          cuentas_efectivo_vigentes!(periodo.fecha_inicio).map { |cuenta| { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion } }
        end,
        apertura: serializar_apertura(apertura),
        apertura_aprobada: apertura&.estado == 'aprobada',
        cobertura_efe_habilitada: false,
        limitacion_efe: 'La apertura alimenta el EFE FX cuando está aprobada; el reporte verifica además los movimientos GL y los cierres históricos de cada auxiliar y divisa.'
      }
    end

    def candidatos(periodo_fiscal_id:)
      periodo = obtener_periodo!(periodo_fiscal_id, require_open: true)
      cuentas = cuentas_efectivo_vigentes!(periodo.fecha_inicio)
      cuentas_por_id = cuentas.index_by(&:id)
      borrador = ::AperturaEfectivoDivisa.find_by(estado: 'borrador')
      usados = ::AperturaEfectivoDivisaDetalle.where(liberada_at: nil)
        .where.not(apertura_efectivo_divisa_id: borrador&.id).pluck(:detalle_asiento_contable_id)
      filas = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuentas_por_id.keys)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, tipo: AsientoContable.manual })
        .where('cabezas_asientos_contables.fecha_equivalente < ?', periodo.fecha_inicio)
        .where('UPPER(TRIM(cabezas_asientos_contables.comentario)) LIKE ?', "#{PREFIJO_ASIENTO}%")
        .includes(:cuenta_contable_auxiliar, :evidencia_moneda_detalle_asiento, :cabeza_asiento_contable)
        .order('cabezas_asientos_contables.fecha_equivalente DESC, cabezas_asientos_contables.id DESC, detalles_asientos_contables.id DESC')
        .to_a

      grupos_elegibles = filas.group_by { |detalle| [detalle.cabeza_asiento_contable_id, detalle.cuenta_contable_auxiliar_id] }
        .filter_map do |clave, lineas|
          next if lineas.any? { |linea| usados.include?(linea.id) }
          next unless lineas.all? { |linea| linea.valor_debito.to_d.positive? && linea.valor_credito.to_d.zero? }

          cuenta = cuentas_por_id[clave.last]
          next unless cuenta && lineas.all? { |linea| linea_apertura_elegible?(linea, periodo, cuenta) }

          clave
        end

      {
        lineas: filas.filter_map do |detalle|
          cuenta = cuentas_por_id[detalle.cuenta_contable_auxiliar_id]
          next unless grupos_elegibles.include?([detalle.cabeza_asiento_contable_id, detalle.cuenta_contable_auxiliar_id])

          serializar_candidato(detalle, cuenta)
        end,
        instruccion: "Solo se admiten asientos manuales con comentario iniciado por '#{PREFIJO_ASIENTO}' y fecha anterior al inicio fiscal, sin movimientos previos/posteriores de esa cuenta. Debe incluir todas las líneas débito positivas del mismo asiento y cuenta; si el grupo contiene un crédito u otra línea no elegible, no se puede capturar parcialmente."
      }
    end

    def crear!(atributos:, actor:)
      ::AperturaEfectivoDivisa.transaction do
        clave = texto_requerido(atributos[:request_key], 'La clave de solicitud es obligatoria.')
        existente = apertura_por_clave(clave)
        next resolver_reintento!(existente, atributos) if existente

        periodo = obtener_periodo!(atributos[:periodo_fiscal_id], lock: true, require_open: true)
        # El lock del período serializa creaciones concurrentes sobre el mismo corte.
        # Releer después del lock permite responder como replay al segundo request.
        existente = apertura_por_clave(clave)
        next resolver_reintento!(existente, atributos) if existente

        raise ErrorOperacion, 'La posición inicial de efectivo FX ya fue aprobada para la instalación; no se permite registrar otra.' if ::AperturaEfectivoDivisa.exists?(estado: 'aprobada')
        raise ErrorOperacion, 'Ya existe un borrador de posición inicial FX; actualícelo en lugar de crear otro.' if ::AperturaEfectivoDivisa.exists?(estado: 'borrador')
        PeriodoFiscal.with_open_period_for!(periodo.fecha_inicio)
        filas = normalizar_detalles!(atributos[:detalles], periodo)

        config = configuracion_vigente(periodo.fecha_inicio)
        raise ErrorOperacion, 'No hay una configuración de efectivo publicada vigente al inicio del período.' unless config
        apertura = ::AperturaEfectivoDivisa.create!(periodo_fiscal: periodo, configuracion_flujo_efectivo: config,
          estado: 'borrador', request_key: clave, user_creador: actor)
        asignar_detalles!(apertura, filas)
        apertura
      end
    rescue ActiveRecord::RecordNotUnique
      # Cubre el caso concurrente con la misma clave pero distinto período/lock.
      existente = apertura_por_clave(clave)
      raise unless existente
      resolver_reintento!(existente, atributos)
    end

    def actualizar!(apertura:, atributos:, actor:)
      ::AperturaEfectivoDivisa.transaction do
        apertura.lock!
        raise ErrorOperacion, 'Solo se puede editar un borrador de apertura.' unless apertura.estado == 'borrador'
        if atributos[:request_key].present? && atributos[:request_key].to_s != apertura.request_key
          raise ErrorOperacion, 'No se puede cambiar la clave de creación del borrador.'
        end
        periodo = obtener_periodo!(apertura.periodo_fiscal_id, lock: true)
        configuracion = configuracion_vigente(periodo.fecha_inicio)
        raise ErrorOperacion, 'La configuración EFE vigente cambió; no se puede modificar este borrador con otra versión.' if configuracion&.id != apertura.configuracion_flujo_efectivo_id
        filas = normalizar_detalles!(atributos[:detalles], periodo)
        apertura.detalles.destroy_all
        asignar_detalles!(apertura, filas)
        apertura.user_actualizador = actor
        apertura.save!
        apertura
      end
    end

    def aprobar!(apertura:, request_key:, actor:)
      ::AperturaEfectivoDivisa.transaction do
        apertura.lock!
        clave = texto_requerido(request_key, 'La clave de aprobación es obligatoria.')
        if apertura.estado == 'aprobada'
          next apertura if apertura.approval_request_key == clave
          raise ErrorOperacion, 'La apertura ya fue aprobada con otra clave de solicitud.'
        end
        raise ErrorOperacion, 'El usuario debe estar autenticado.' unless actor
        raise ErrorOperacion, 'Debe registrar al menos una posición de efectivo en moneda extranjera.' if apertura.detalles.empty?
        raise ErrorOperacion, 'Ya existe otra posición inicial de efectivo FX aprobada para la instalación.' if ::AperturaEfectivoDivisa.where(estado: 'aprobada').where.not(id: apertura.id).exists?

        periodo = obtener_periodo!(apertura.periodo_fiscal_id, lock: true)
        PeriodoFiscal.with_open_period_for!(periodo.fecha_inicio)
        configuracion = configuracion_vigente(periodo.fecha_inicio)
        raise ErrorOperacion, 'La configuración EFE del período cambió; actualice el borrador antes de aprobar.' if configuracion&.id != apertura.configuracion_flujo_efectivo_id
        filas = normalizar_detalles!(apertura.detalles.map do |detalle|
          {
            detalle_asiento_contable_id: detalle.detalle_asiento_contable_id,
            divisa_id: detalle.divisa_id,
            unidades: detalle.unidades,
            tasa_aplicada: detalle.tasa_aplicada,
            fecha_tasa: detalle.fecha_tasa
          }
        end, periodo)
        apertura.detalles.destroy_all
        asignar_detalles!(apertura, filas)
        apertura.update!(estado: 'aprobada', user_aprobador: actor, aprobada_at: Time.current, approval_request_key: clave)
        apertura
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise ErrorOperacion, error.message
    end

    def descartar!(apertura:, request_key:, motivo:, actor:)
      ::AperturaEfectivoDivisa.transaction do
        apertura.lock!
        clave = texto_requerido(request_key, 'La clave de descarte es obligatoria.')
        razon = texto_requerido(motivo, 'Debe indicar el motivo por el que descarta el borrador.')
        raise ErrorOperacion, 'El motivo de descarte no puede superar 500 caracteres.' if razon.length > 500
        if apertura.estado == 'descartada'
          next apertura if apertura.discard_request_key == clave
          raise ErrorOperacion, 'El borrador ya fue descartado con otra clave de solicitud.'
        end
        raise ErrorOperacion, 'Solo se puede descartar un borrador de posición inicial FX.' unless apertura.estado == 'borrador'
        raise ErrorOperacion, 'El usuario debe estar autenticado.' unless actor

        descartada_at = Time.current
        apertura.detalles.order(:id).lock.each { |detalle| detalle.update!(liberada_at: descartada_at) }
        apertura.update!(
          estado: 'descartada', user_descartador: actor, descartada_at: descartada_at,
          discard_request_key: clave, motivo_descarte: razon
        )
        apertura
      end
    end

    def serializar_apertura(apertura)
      return nil unless apertura

      {
        id: apertura.id, estado: apertura.estado, periodo_fiscal_id: apertura.periodo_fiscal_id,
        configuracion_flujo_efectivo_id: apertura.configuracion_flujo_efectivo_id,
        request_key: apertura.request_key, approval_request_key: apertura.approval_request_key,
        discard_request_key: apertura.discard_request_key, motivo_descarte: apertura.motivo_descarte,
        usuario_creador_id: apertura.user_creador_id, usuario_actualizador_id: apertura.user_actualizador_id,
        usuario_aprobador_id: apertura.user_aprobador_id, aprobada_at: apertura.aprobada_at,
        usuario_descartador_id: apertura.user_descartador_id, descartada_at: apertura.descartada_at,
        detalles: apertura.detalles.order(:id).map do |detalle|
          {
            id: detalle.id, detalle_asiento_contable_id: detalle.detalle_asiento_contable_id,
            liberada_at: detalle.liberada_at,
            fecha_gl: detalle.fecha_gl_snapshot,
            cuenta: { id: detalle.cuenta_contable_id, codigo: detalle.cuenta_codigo_snapshot, descripcion: detalle.cuenta_descripcion_snapshot },
            divisa_id: detalle.divisa_id, divisa_codigo_snapshot: detalle.divisa_codigo_snapshot,
            unidades: detalle.unidades.to_s('F'), tasa_aplicada: detalle.tasa_aplicada.to_s('F'),
            fecha_tasa: detalle.fecha_tasa, fuente_tasa: detalle.fuente_tasa,
            importe_funcional: detalle.importe_funcional.to_s('F')
          }
        end
      }
    end

    private

    def obtener_periodo!(id, lock: false, require_open: false)
      raise ErrorOperacion, 'Debe seleccionar un período fiscal.' if id.blank?
      periodo = PeriodoFiscal.where(estado: true).find_by(id: id)
      raise ErrorOperacion, 'El período fiscal no existe o no está activo.' unless periodo
      raise ErrorOperacion, 'El período fiscal no está abierto.' if require_open && !periodo.is_open
      periodo.lock! if lock
      periodo
    end

    def configuracion_vigente(fecha)
      ::ConfiguracionFlujoEfectivo.where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
        .order(vigente_desde: :desc, version: :desc).first
    end

    def cuentas_efectivo_vigentes!(fecha)
      configuracion = configuracion_vigente(fecha)
      raise ErrorOperacion, 'No hay una configuración de efectivo publicada vigente al inicio del período.' unless configuracion
      cuentas = configuracion.cuentas_efectivo_configuradas.includes(:cuenta_contable).map(&:cuenta_contable)
      raise ErrorOperacion, 'No hay cuentas de efectivo o equivalentes configuradas para el período.' if cuentas.empty?
      cuentas = cuentas.select { |cuenta| cuenta.estado && cuenta.tipo == 'R' && !cuenta.is_control }
      raise ErrorOperacion, 'La configuración no tiene auxiliares reales de efectivo activos.' if cuentas.empty?
      cuentas
    end

    def normalizar_detalles!(detalles, periodo)
      raise ErrorOperacion, 'Debe enviar las posiciones de efectivo.' unless detalles.is_a?(Array)
      raise ErrorOperacion, 'No se permiten posiciones duplicadas.' unless detalles.map { |fila| valor(fila, :detalle_asiento_contable_id).to_s }.uniq.length == detalles.length

      configuracion = configuracion_vigente(periodo.fecha_inicio)
      raise ErrorOperacion, 'No hay configuración de efectivo vigente.' unless configuracion
      cuentas = configuracion.cuentas_efectivo_configuradas.includes(:cuenta_contable).map(&:cuenta_contable)
        .select { |cuenta| cuenta.estado && cuenta.tipo == 'R' && !cuenta.is_control }.index_by(&:id)
      gl_por_id = detalles.index_with do |fila|
        DetalleAsientoContable.includes(:cabeza_asiento_contable).find_by(id: entero(valor(fila, :detalle_asiento_contable_id)) )
      end
      raise ErrorOperacion, 'Una línea GL seleccionada no existe.' if gl_por_id.values.any?(&:nil?)
      ids_cabeza = gl_por_id.values.map(&:cabeza_asiento_contable_id).uniq.sort
      CabezaAsientoContable.where(id: ids_cabeza).order(:id).lock.to_a
      ids_cuenta = gl_por_id.values.map(&:cuenta_contable_auxiliar_id).uniq.sort
      ids_cuenta.each { |id| Contabilidad::AdvisoryLock.acquire!("#{Contabilidad::ConciliacionBancariaLock::LOCK_PREFIX}:#{id}") }
      gl_por_id = DetalleAsientoContable.includes(:cuenta_contable_auxiliar, :cabeza_asiento_contable, :evidencia_moneda_detalle_asiento)
        .where(id: gl_por_id.values.map(&:id)).order(:cabeza_asiento_contable_id, :id).lock.to_a.index_by(&:id)
      unless gl_por_id.values.map(&:cuenta_contable_auxiliar_id).uniq.sort == ids_cuenta
        raise ErrorOperacion, 'La cuenta de una línea GL cambió durante la captura; vuelva a cargar los candidatos.'
      end
      posiciones = detalles.map do |fila|
        gl = gl_por_id[entero(valor(fila, :detalle_asiento_contable_id))]
        cuenta = cuentas[gl.cuenta_contable_auxiliar_id]
        raise ErrorOperacion, 'La cuenta de la línea GL no está configurada como efectivo o equivalente para el período.' unless cuenta
        raise ErrorOperacion, 'La cuenta GL debe permanecer activa y ser una auxiliar real.' unless cuenta.estado && cuenta.tipo == 'R' && !cuenta.is_control
        raise ErrorOperacion, 'La línea GL debe pertenecer a un asiento manual activo y validado.' unless gl.cabeza_asiento_contable.estado && gl.cabeza_asiento_contable.is_validated && gl.cabeza_asiento_contable.tipo == AsientoContable.manual
        raise ErrorOperacion, 'La fecha de la línea de apertura debe ser anterior al inicio del período fiscal.' unless gl.cabeza_asiento_contable.fecha_equivalente.to_date < periodo.fecha_inicio
        comentario = gl.cabeza_asiento_contable.comentario.to_s.strip.upcase
        raise ErrorOperacion, "El comentario del asiento debe iniciar con '#{PREFIJO_ASIENTO}'." unless comentario.start_with?(PREFIJO_ASIENTO)
        raise ErrorOperacion, 'La línea GL debe ser un débito de apertura con valor positivo.' unless gl.valor_debito.to_d.positive? && gl.valor_credito.to_d.zero?
        raise ErrorOperacion, 'La cuenta tuvo otros movimientos desde la línea seleccionada hasta el inicio fiscal.' if movimientos_posteriores(gl, periodo).exists?
        raise ErrorOperacion, 'La cuenta ya tenía historia GL anterior a la línea seleccionada; no se puede probar que represente el saldo completo.' if historia_antes_de(gl).exists?

        divisa = Divisa.find_by(id: entero(valor(fila, :divisa_id)), estado: true)
        raise ErrorOperacion, 'Debe seleccionar una divisa extranjera activa.' unless divisa && !divisa.is_principal
        validar_divisa_bancaria!(cuenta, divisa)
        unidades = decimal_positivo(valor(fila, :unidades), 'Las unidades en moneda extranjera deben ser positivas.', 6)
        tasa = decimal_positivo(valor(fila, :tasa_aplicada), 'La tasa debe ser positiva.', 10)
        fecha_tasa = parsear_fecha(valor(fila, :fecha_tasa))
        raise ErrorOperacion, 'La tasa debe corresponder a la fecha de corte inicial del período fiscal.' unless fecha_tasa == periodo.fecha_inicio
        importe = (unidades * tasa).round(6, BigDecimal::ROUND_HALF_UP)
        raise ErrorOperacion, 'La conversión en moneda funcional no coincide con el débito GL seleccionado.' unless importe == gl.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP)
        validar_evidencia_existente!(gl, divisa, unidades, tasa, fecha_tasa)

        { detalle_asiento_contable: gl, cuenta_contable: cuenta, divisa: divisa, unidades: unidades,
          tasa_aplicada: tasa, fecha_tasa: fecha_tasa, importe_funcional: importe }
      rescue ArgumentError, TypeError
        raise ErrorOperacion, 'Las posiciones contienen un identificador o importe inválido.'
      end

      validar_captura_completa!(posiciones, periodo, cuentas)
      posiciones
    end

    def validar_captura_completa!(posiciones, periodo, cuentas)
      if posiciones.group_by { |item| [item[:cuenta_contable].id, item[:divisa].id] }.any? { |_clave, grupo| grupo.length > 1 }
        raise ErrorOperacion, 'No puede asignar la misma divisa a más de una línea GL de la misma cuenta.'
      end

      posiciones.group_by do |item|
        [item[:detalle_asiento_contable].cabeza_asiento_contable_id, item[:cuenta_contable].id]
      end.each do |(asiento_id, cuenta_id), grupo|
        seleccionadas = grupo.map { |item| item[:detalle_asiento_contable].id }.sort
        lineas_asiento = DetalleAsientoContable.where(cabeza_asiento_contable_id: asiento_id,
          cuenta_contable_auxiliar_id: cuenta_id).order(:id).lock.to_a
        lineas_asiento_ids = lineas_asiento.map(&:id).sort
        unless seleccionadas == lineas_asiento_ids
          faltantes = lineas_asiento_ids - seleccionadas
          raise ErrorOperacion, "Debe incluir todas las líneas GL de la cuenta en el asiento de apertura #{asiento_id}; faltan: #{faltantes.join(', ')}."
        end

        unless lineas_asiento.all? { |linea| linea.valor_debito.to_d.positive? && linea.valor_credito.to_d.zero? }
          raise ErrorOperacion, "El asiento de apertura #{asiento_id} contiene otra línea de la misma cuenta que no es un débito positivo; no se admite una posición parcial."
        end

        cuenta = cuentas[cuenta_id]
        unless cuenta && lineas_asiento.all? { |linea| linea_apertura_elegible?(linea, periodo, cuenta) }
          raise ErrorOperacion, "Todas las líneas de la cuenta en el asiento de apertura #{asiento_id} deben ser elegibles y quedar incluidas en la posición inicial."
        end
      end
    end

    def movimientos_posteriores(gl, periodo)
      DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: gl.cuenta_contable_auxiliar_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
        .where.not(cabeza_asiento_contable_id: gl.cabeza_asiento_contable_id)
        .where('cabezas_asientos_contables.fecha_equivalente >= ? AND cabezas_asientos_contables.fecha_equivalente < ?', gl.cabeza_asiento_contable.fecha_equivalente, periodo.fecha_inicio)
    end

    def historia_antes_de(gl)
      DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: gl.cuenta_contable_auxiliar_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
        .where('cabezas_asientos_contables.fecha_equivalente < ?', gl.cabeza_asiento_contable.fecha_equivalente)
    end

    def validar_divisa_bancaria!(cuenta, divisa)
      bancos = CuentaBancaria.where(cuenta_contable_id: cuenta.id).or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta.id))
      return unless bancos.exists?
      compatible = bancos.where(cuenta_contable_id: cuenta.id, divisa_id: divisa.id).exists?
      raise ErrorOperacion, 'La divisa no coincide con la cuenta bancaria vinculada al auxiliar.' unless compatible
    end

    def validar_evidencia_existente!(gl, divisa, unidades, tasa, fecha)
      evidencia = gl.evidencia_moneda_detalle_asiento
      return unless evidencia
      coincide = evidencia.divisa_id == divisa.id && evidencia.importe_divisa.to_d == unidades &&
        evidencia.tasa_aplicada.to_d == tasa && evidencia.fecha_tasa.to_date == fecha &&
        evidencia.divisa_codigo_snapshot.to_s == divisa.code.to_s && evidencia.es_moneda_funcional_snapshot == false &&
        evidencia.fuente_tasa == FUENTE_TASA &&
        (evidencia.importe_divisa.to_d * evidencia.tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP) == gl.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      raise ErrorOperacion, 'La evidencia monetaria guardada en la línea GL no coincide con esta posición.' unless coincide
    end

    def asignar_detalles!(apertura, filas)
      filas.each do |fila|
        apertura.detalles.create!(
          detalle_asiento_contable: fila[:detalle_asiento_contable], cuenta_contable: fila[:cuenta_contable],
          divisa: fila[:divisa], divisa_codigo_snapshot: fila[:divisa].code,
          cuenta_codigo_snapshot: fila[:cuenta_contable].codigo,
          cuenta_descripcion_snapshot: fila[:cuenta_contable].descripcion,
          fecha_gl_snapshot: fila[:detalle_asiento_contable].cabeza_asiento_contable.fecha_equivalente,
          unidades: fila[:unidades], tasa_aplicada: fila[:tasa_aplicada], fecha_tasa: fila[:fecha_tasa],
          fuente_tasa: FUENTE_TASA, importe_funcional: fila[:importe_funcional]
        )
      end
    end

    def serializar_candidato(detalle, cuenta)
      {
        detalle_asiento_contable_id: detalle.id,
        fecha_gl: detalle.cabeza_asiento_contable.fecha_equivalente,
        asiento_id: detalle.cabeza_asiento_contable_id,
        comentario: detalle.cabeza_asiento_contable.comentario,
        cuenta: { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion },
        importe_funcional: detalle.valor_debito.to_s,
        evidencia_moneda: detalle.evidencia_moneda_detalle_asiento&.as_json(only: %i[divisa_id importe_divisa tasa_aplicada fecha_tasa fuente_tasa divisa_codigo_snapshot])
      }
    end

    def linea_apertura_elegible?(detalle, periodo, cuenta)
      detalle.cabeza_asiento_contable.fecha_equivalente.to_date < periodo.fecha_inicio &&
        detalle.valor_debito.to_d.positive? && detalle.valor_credito.to_d.zero? &&
        movimientos_posteriores(detalle, periodo).empty? && historia_antes_de(detalle).empty? &&
        cuenta.tipo == 'R' && !cuenta.is_control && evidencia_compatible_con_corte?(detalle, periodo)
    end

    def evidencia_compatible_con_corte?(detalle, periodo)
      evidencia = detalle.evidencia_moneda_detalle_asiento
      return true unless evidencia

      divisa = Divisa.find_by(id: evidencia.divisa_id, estado: true)
      divisa.present? && !divisa.is_principal && evidencia.fuente_tasa == FUENTE_TASA &&
        evidencia.fecha_tasa.to_date == periodo.fecha_inicio &&
        evidencia.divisa_codigo_snapshot.to_s == divisa.code.to_s &&
        evidencia.es_moneda_funcional_snapshot == false &&
        evidencia.importe_divisa.to_d.positive? && evidencia.tasa_aplicada.to_d.positive? &&
        (evidencia.importe_divisa.to_d * evidencia.tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP) == detalle.valor_debito.to_d.round(6, BigDecimal::ROUND_HALF_UP)
    rescue ArgumentError, TypeError, NoMethodError
      false
    end

    def texto_requerido(value, message)
      texto = value.to_s.strip
      raise ErrorOperacion, message if texto.blank?
      texto
    end

    def entero(value)
      Integer(value.to_s, 10)
    end

    def decimal_positivo(value, message, escala)
      numero = BigDecimal(value.to_s)
      maximo = { 6 => BigDecimal('999999999999999999999999.999999'), 10 => BigDecimal('9999999999.9999999999') }.fetch(escala)
      raise ErrorOperacion, message unless numero.finite? && numero.positive? && numero <= maximo && numero.round(escala, BigDecimal::ROUND_HALF_UP) == numero
      numero
    end

    def parsear_fecha(value)
      Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'La fecha de la tasa no tiene un formato válido.'
    end

    def valor(hash, key)
      hash.respond_to?(:key?) && hash.key?(key) ? hash[key] : hash[key.to_s]
    end

    def fingerprint(periodo_id, filas)
      datos = filas.map do |fila|
        [valor(fila, :detalle_asiento_contable_id) || fila[:detalle_asiento_contable]&.id,
         valor(fila, :divisa_id) || fila[:divisa]&.id,
         valor(fila, :unidades) || fila[:unidades], valor(fila, :tasa_aplicada) || fila[:tasa_aplicada],
         valor(fila, :fecha_tasa) || fila[:fecha_tasa]].map(&:to_s)
      end.sort
      periodo_normalizado = begin
        Integer(periodo_id)
      rescue ArgumentError, TypeError
        nil
      end
      Digest::SHA256.hexdigest([periodo_normalizado, datos].to_json)
    end

    def apertura_por_clave(clave)
      ::AperturaEfectivoDivisa.includes(:detalles).find_by(request_key: clave)
    end

    def resolver_reintento!(existente, atributos)
      existente.lock!
      raise ErrorOperacion, 'La clave de solicitud pertenece a una posición inicial descartada.' if existente.estado == 'descartada'
      return existente if fingerprint(existente.periodo_fiscal_id, existente.detalles) ==
        fingerprint(atributos[:periodo_fiscal_id], atributos[:detalles])

      raise ErrorOperacion, 'La clave de solicitud ya se usó con datos distintos.'
    end
  end
end
