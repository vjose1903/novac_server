require 'bigdecimal'
require 'digest'
require 'json'

module Contabilidad
  class CierreAnual
    MESES = Mes::NUMBERS.sort_by { |_nombre, numero| numero }.map { |nombre, _numero| nombre.to_s }.freeze
    EVENTOS_PENDIENTES = %w[pendiente procesando fallida].freeze

    class ErrorCierre < StandardError; end

    def ejecutar(periodo_id:, accion:, actor:, motivo:, request_key:)
      @accion = accion.to_s
      @motivo = motivo.to_s.strip.presence
      @request_key = request_key.to_s.strip
      @actor = actor
      validar_solicitud!

      ActiveRecord::Base.transaction(requires_new: true) do
        Inventario::Ledger.lock! if @accion == 'close_year'
        AdvisoryLock.acquire!('periodo-fiscal-transicion-mensual')
        periodos = PeriodoFiscal.order(:id).lock.to_a
        periodo = periodos.find { |item| item.id.to_s == periodo_id.to_s }
        raise ActiveRecord::RecordNotFound, 'No se encontró el período fiscal.' unless periodo

        detalles = DetallePeriodoFiscal.where(periodo_fiscal_id: periodos.map(&:id)).order(:periodo_fiscal_id).lock.to_a.index_by(&:periodo_fiscal_id)
        detalle = detalles[periodo.id]
        raise ErrorCierre, 'El período fiscal no tiene su detalle mensual.' unless detalle

        existente = ::CierreAnual.lock.find_by(periodo_fiscal_id: periodo.id, request_key: @request_key)
        if existente
          validar_reintento!(existente)
          next existente
        end

        configuracion = ::ConfiguracionCierreAnual.lock.find_by(singleton_key: 'principal')
        if @accion == 'close_year'
          cerrar_ejercicio!(periodo, detalle, configuracion)
        else
          revertir_cierre!(periodo, detalle, periodos, detalles, configuracion)
        end
      end
    rescue ActiveRecord::RecordInvalid => error
      raise ErrorCierre, error.record.errors.full_messages.join(' ').presence || error.message
    end

    private

    def validar_solicitud!
      raise ErrorCierre, 'La acción anual solicitada no es válida.' unless ::CierreAnual::ACCIONES.include?(@accion)
      raise ErrorCierre, 'Debe indicar un motivo para la operación anual.' if @motivo.blank?
      raise ErrorCierre, 'Debe indicar una clave de solicitud para evitar duplicados.' if @request_key.blank? || @request_key.length > 200
      raise ErrorCierre, 'El usuario de auditoría no es válido.' unless @actor&.persisted?
    end

    def cerrar_ejercicio!(periodo, detalle, configuracion)
      validar_ejercicio_activo!(periodo)
      raise ErrorCierre, 'El ejercicio anual ya está cerrado.' unless periodo.is_open == true
      unless periodo.rango_anual_calendario?
        raise ErrorCierre, 'El ejercicio anual debe cubrir enero a diciembre del mismo año.'
      end
      validar_meses_cerrados!(detalle)
      begin
        Inventario::ControlCierreFaltantes.new.verificar!(fecha_corte: periodo.fecha_cierre)
      rescue Inventario::ControlCierreFaltantes::Error => error
        raise ErrorCierre, error.message
      end
      validar_actividad_pendiente!(periodo)
      validar_configuracion!(configuracion)

      fecha = periodo.fecha_cierre
      raise ErrorCierre, 'El período fiscal no tiene fecha de cierre.' unless fecha
      validar_saldo_acumulado_puente!(configuracion.cuenta_puente, fecha)
      cuentas, lineas_nominales, lineas_acumulacion = generar_lineas_cierre(periodo, configuracion)
      snapshot = snapshot_configuracion(configuracion, cuentas)
      operacion = crear_operacion!(periodo, snapshot, nil, fecha)
      crear_asiento!(periodo, fecha, operacion, 'cierre_nominal', lineas_nominales, 'Cierre de cuentas nominales') if lineas_nominales.any?
      crear_asiento!(periodo, fecha, operacion, 'cierre_acumulacion', lineas_acumulacion, 'Transferencia del resultado anual') if lineas_acumulacion.any?

      periodo.update!(is_open: false, fecha_cerrado: Time.current, usuario_cerrador_id: @actor.id)
      operacion.completar!(estado: 'cerrado')
      operacion
    end

    def revertir_cierre!(periodo, detalle, periodos, detalles, configuracion)
      validar_ejercicio_activo!(periodo, permitir_cerrado: true)
      cierre = cierre_vigente!(periodo)
      politica = cierre.configuracion_snapshot.fetch('fecha_reverso')

      if @accion == 'reopen_year'
        unless politica == 'periodo_original'
          raise ErrorCierre, 'Esta configuración mantiene cerrado el ejercicio original. Use la acción reversar cierre y registrar ajuste.'
        end
        validar_actividad_posterior!(periodo)
        reabrir_ejercicio!(periodo, detalle, cierre)
        fecha = periodo.fecha_cierre
        destino = periodo
      else
        raise ErrorCierre, 'El ajuste inverso solo puede registrarse para un ejercicio anual cerrado.' unless periodo.is_open == false
        unless politica == 'siguiente_periodo_abierto'
          raise ErrorCierre, 'Esta configuración requiere reabrir el período original. Use la acción de reabrir ejercicio.'
        end
        destino, detalle_destino, fecha = primer_mes_abierto_posterior!(periodo, periodos, detalles)
        raise ErrorCierre, 'El primer mes abierto posterior no está disponible.' unless destino && detalle_destino && fecha
      end

      snapshot = cierre.configuracion_snapshot.deep_dup
      operacion = crear_operacion!(periodo, snapshot, cierre, fecha)
      crear_asiento_inverso!(destino, fecha, cierre, operacion)
      operacion.completar!(estado: @accion == 'reopen_year' ? 'reabierto' : 'ajuste_registrado')
      operacion
    end

    def validar_ejercicio_activo!(periodo, permitir_cerrado: false)
      raise ErrorCierre, 'El período fiscal no está activo.' unless periodo.estado == true
      return if permitir_cerrado && periodo.is_open == false
      raise ErrorCierre, 'El ejercicio fiscal no está abierto.' unless periodo.is_open == true

      posterior_abierto = PeriodoFiscal.where(estado: true, is_open: true)
        .where('fecha_inicio > ?', periodo.fecha_inicio).exists?
      raise ErrorCierre, 'No se puede operar sobre un ejercicio anterior mientras haya otro ejercicio posterior abierto.' if posterior_abierto
    end

    def validar_meses_cerrados!(detalle)
      pendientes = MESES.select { |mes| detalle[mes] != false }
      raise ErrorCierre, 'No se puede cerrar el ejercicio hasta cerrar los 12 meses.' if pendientes.any?
    end

    def validar_actividad_pendiente!(periodo)
      raise ErrorCierre, 'El período fiscal debe tener un rango válido de fechas.' unless periodo.fecha_inicio && periodo.fecha_cierre && periodo.fecha_inicio <= periodo.fecha_cierre
      if ::ReemplazoFiscalElectronico.where(estado: 'pendiente', fecha_contable: periodo.fecha_inicio..periodo.fecha_cierre).exists?
        raise ErrorCierre, 'No se puede cerrar el ejercicio: hay reemplazos fiscales pendientes.'
      end
      if ::ReconocimientoVentaElectronica.where(estado: 'pendiente', fecha_contable: periodo.fecha_inicio..periodo.fecha_cierre).exists?
        raise ErrorCierre, 'No se puede cerrar el ejercicio: hay ventas electrónicas pendientes de reconocimiento contable.'
      end

      if ReservaNotaCreditoVentaFx.pendientes(fecha_desde: periodo.fecha_inicio, fecha_hasta: periodo.fecha_cierre).exists?
        raise ErrorCierre, 'No se puede cerrar el ejercicio: hay notas de crédito FX pendientes de confirmación o aplicación fiscal.'
      end
      if ReservaNotaCreditoElectronicaLocal.where(estado: 'pendiente', fecha_contable: periodo.fecha_inicio..periodo.fecha_cierre).exists?
        raise ErrorCierre, 'No se puede cerrar el ejercicio: hay notas electrónicas locales pendientes.'
      end

      no_validados = CabezaAsientoContable.where(
        periodo_fiscal_id: periodo.id,
        estado: true,
        fecha_equivalente: periodo.fecha_inicio..periodo.fecha_cierre
      ).where('cabezas_asientos_contables.is_validated IS DISTINCT FROM TRUE').exists?
      raise ErrorCierre, 'No se puede cerrar el ejercicio: hay asientos contables sin validar.' if no_validados

      pendientes = ContabilizacionAutomatica.where(
        fecha: periodo.fecha_inicio..periodo.fecha_cierre,
        estado: EVENTOS_PENDIENTES
      ).exists?
      raise ErrorCierre, 'No se puede cerrar el ejercicio: hay contabilizaciones automáticas pendientes, en proceso o fallidas.' if pendientes
    end

    def validar_configuracion!(configuracion)
      raise ErrorCierre, 'Falta configurar el cierre anual antes de cerrar el ejercicio.' unless configuracion

      if configuracion.alcance_cuentas_nominales == 'seleccion_manual'
        invalidas = configuracion.cuentas_nominales.select do |cuenta|
          !cuenta.estado || cuenta.tipo != TipoGrupo.nominal || cuenta.is_control
        end
        if invalidas.any?
          codigos = invalidas.map(&:codigo).join(', ')
          raise ErrorCierre, "La selección manual contiene cuentas nominales inactivas o inválidas: #{codigos}. Actualice la configuración antes de cerrar."
        end
      end

      diagnosticos = Contabilidad::ConfiguracionCierreAnual.new.diagnosticos(configuracion)
      raise ErrorCierre, "La configuración de cierre anual está incompleta: #{diagnosticos.join(' ')}" if diagnosticos.any?

      unless configuracion.fecha_reverso.present? && configuracion.tratamiento_dimensiones.present? && configuracion.nominal_inactiva.present?
        raise ErrorCierre, 'Debe seleccionar todas las políticas del cierre anual.'
      end
    end

    def cierre_vigente!(periodo)
      cierre = ::CierreAnual.where(periodo_fiscal_id: periodo.id, accion: 'close_year', estado: 'cerrado').order(generacion: :desc).first
      raise ErrorCierre, 'No existe un cierre anual completado que se pueda revertir.' unless cierre
      if ::CierreAnual.exists?(reversa_de_id: cierre.id)
        raise ErrorCierre, 'Este cierre anual ya fue revertido o ajustado.'
      end
      cierre
    end

    def reabrir_ejercicio!(periodo, detalle, cierre)
      raise ErrorCierre, 'El ejercicio ya está abierto.' unless periodo.is_open == false
      validar_ultimo_ejercicio!(periodo)
      mes_cierre = Mes::Label.byNumber(periodo.fecha_cierre.month)
      raise ErrorCierre, 'El mes de cierre del ejercicio no está cerrado.' unless detalle[mes_cierre] == false
      raise ErrorCierre, 'Debe indicar una fecha de cierre anual.' unless periodo.fecha_cierre

      periodo.update!(is_open: true, fecha_cerrado: nil, usuario_cerrador_id: nil)
      detalle[mes_cierre] = true
      detalle.save!
    end

    def validar_ultimo_ejercicio!(periodo)
      otro_abierto = PeriodoFiscal.where(estado: true, is_open: true).where.not(id: periodo.id).exists?
      raise ErrorCierre, 'No se puede reabrir un ejercicio mientras otro ejercicio esté abierto.' if otro_abierto
      posterior_abierto = PeriodoFiscal.where(estado: true, is_open: true).where('fecha_inicio > ?', periodo.fecha_inicio).exists?
      raise ErrorCierre, 'No se puede reabrir un ejercicio anterior mientras exista un período posterior activo.' if posterior_abierto
      validar_actividad_posterior!(periodo)
    end

    def primer_mes_abierto_posterior!(periodo, periodos, detalles)
      candidatos = periodos.select do |item|
        item.id != periodo.id && item.estado == true && item.is_open == true &&
          periodo.fecha_cierre && item.fecha_inicio && item.fecha_inicio > periodo.fecha_cierre
      end
      unless candidatos.one?
        raise ErrorCierre, 'Debe existir exactamente un ejercicio posterior abierto para registrar el ajuste inverso.'
      end

      destino = candidatos.first
      detalle = detalles[destino.id]
      raise ErrorCierre, 'El ejercicio posterior abierto no tiene detalle mensual.' unless detalle

      meses_abiertos = MESES.select { |mes| detalle[mes] == true }
      unless meses_abiertos.one?
        raise ErrorCierre, 'El ejercicio destino debe tener exactamente un mes abierto y una secuencia mensual válida.'
      end

      indice_abierto = MESES.index(meses_abiertos.first)
      meses_previos = MESES[0...indice_abierto]
      meses_posteriores = MESES[(indice_abierto + 1)..]
      unless meses_previos.all? { |mes| detalle[mes] == false } && meses_posteriores.all? { |mes| detalle[mes].nil? }
        raise ErrorCierre, 'La secuencia de meses del ejercicio destino es inconsistente; cierre los meses previos en orden y deje los posteriores pendientes.'
      end

      numero = Mes::Number.byLabel(meses_abiertos.first)
      fechas_inicio_mes = inicios_de_mes_completo(destino).select { |fecha| fecha.month == numero }
      unless fechas_inicio_mes.one?
        raise ErrorCierre, 'El mes abierto del ejercicio destino debe estar completo dentro del rango del período fiscal.'
      end

      [destino, detalle, fechas_inicio_mes.first]
    end

    def validar_actividad_posterior!(periodo)
      posteriores = PeriodoFiscal.where('fecha_inicio > ?', periodo.fecha_inicio).select(:id)
      ids = posteriores.map(&:id)
      return if ids.empty?

      hay_asientos = CabezaAsientoContable.where(periodo_fiscal_id: ids).exists?
      hay_cierres = ::CierreAnual.where(periodo_fiscal_id: ids).exists?
      return unless hay_asientos || hay_cierres

      raise ErrorCierre, 'No se puede reabrir este ejercicio: existe actividad contable o un cierre anual en un período posterior. Revierta o regularice primero el período posterior.'
    end

    def inicios_de_mes_completo(periodo)
      return [] unless periodo.fecha_inicio && periodo.fecha_cierre && periodo.fecha_inicio <= periodo.fecha_cierre

      fechas = []
      cursor = Date.new(periodo.fecha_inicio.year, periodo.fecha_inicio.month, 1)
      while cursor <= periodo.fecha_cierre
        fechas << cursor if cursor >= periodo.fecha_inicio && cursor.end_of_month <= periodo.fecha_cierre
        cursor = cursor.next_month
      end
      fechas
    end

    def generar_lineas_cierre(periodo, configuracion)
      alcance_manual = configuracion.alcance_cuentas_nominales == 'seleccion_manual'
      cuentas_nominales = if alcance_manual
        configuracion.cuentas_nominales.to_a
      else
        CuentaContable.where(tipo: TipoGrupo.nominal, is_control: false, estado: true).order(:id).to_a
      end
      cuentas_nominales = cuentas_nominales.reject { |cuenta| [configuracion.cuenta_puente_id, configuracion.cuenta_acumulacion_id].include?(cuenta.id) }
      validar_saldos_fuera_de_seleccion_manual!(periodo, configuracion, cuentas_nominales) if alcance_manual
      saldos = saldos_por_cuenta(periodo, cuentas_nominales, configuracion.tratamiento_dimensiones)

      inactivas = if alcance_manual
        []
      else
        CuentaContable.where(tipo: TipoGrupo.nominal, is_control: false, estado: [false, nil])
          .where.not(id: [configuracion.cuenta_puente_id, configuracion.cuenta_acumulacion_id]).order(:id).to_a
      end
      saldos_inactivos = saldos_por_cuenta(periodo, inactivas, configuracion.tratamiento_dimensiones)
      cuentas_inactivas_con_saldo = saldos_inactivos.select { |_clave, saldo| !saldo[:neto].zero? }
      if configuracion.nominal_inactiva == 'bloquear_con_saldo' && cuentas_inactivas_con_saldo.any?
        codigos = cuentas_inactivas_con_saldo.map { |clave, _saldo| inactivas.find { |cuenta| cuenta.id == clave.first }&.codigo }.compact.uniq.join(', ')
        raise ErrorCierre, "No se puede cerrar: hay cuentas nominales inactivas con saldo (cuentas: #{codigos})."
      end
      if configuracion.nominal_inactiva == 'incluir_saldo'
        cuentas_por_id = inactivas.index_by(&:id)
        cuentas_inactivas_con_saldo.each { |clave, _saldo| cuentas_nominales << cuentas_por_id[clave.first] }
        saldos.merge!(cuentas_inactivas_con_saldo)
      end

      lineas_nominales = []
      lineas_acumulacion = []
      cuentas_procesadas = {}
      neto_total = BigDecimal('0')
      saldos.each do |clave, saldo|
        cuenta_id, entidad_type, entidad_id = clave
        cuenta = cuentas_nominales.find { |item| item.id == cuenta_id } || CuentaContable.find_by(id: cuenta_id)
        next unless cuenta
        neto = saldo[:neto]
        next if neto.zero?
        raise ErrorCierre, "La cuenta nominal #{cuenta.codigo} tiene atribución de entidad incompleta." if entidad_type.present? != entidad_id.present?
        cuentas_procesadas[cuenta_id] = cuenta

        monto = neto.abs
        if neto.positive?
          lineas_nominales << linea(cuenta, 'credito', monto, entidad_type, entidad_id, saldo[:cuenta_comun])
          lineas_nominales << linea(configuracion.cuenta_puente, 'debito', monto, nil, nil)
        else
          lineas_nominales << linea(cuenta, 'debito', monto, entidad_type, entidad_id, saldo[:cuenta_comun])
          lineas_nominales << linea(configuracion.cuenta_puente, 'credito', monto, nil, nil)
        end
        neto_total += neto
      end

      unless neto_total.zero?
        monto = neto_total.abs
        if neto_total.positive?
          lineas_acumulacion << linea(configuracion.cuenta_puente, 'credito', monto, nil, nil)
          lineas_acumulacion << linea(configuracion.cuenta_acumulacion, 'debito', monto, nil, nil)
        else
          lineas_acumulacion << linea(configuracion.cuenta_puente, 'debito', monto, nil, nil)
          lineas_acumulacion << linea(configuracion.cuenta_acumulacion, 'credito', monto, nil, nil)
        end
      end

      [cuentas_procesadas.values, lineas_nominales, lineas_acumulacion]
    end

    def validar_saldos_fuera_de_seleccion_manual!(periodo, configuracion, cuentas_seleccionadas)
      ids_excluidos = cuentas_seleccionadas.map(&:id) + [configuracion.cuenta_puente_id, configuracion.cuenta_acumulacion_id]
      cuentas_fuera = CuentaContable.where(tipo: TipoGrupo.nominal, is_control: false)
        .where.not(id: ids_excluidos).order(:codigo, :id).to_a
      saldos_fuera = saldos_por_cuenta(periodo, cuentas_fuera, configuracion.tratamiento_dimensiones)
      cuentas_con_saldo_ids = saldos_fuera.select { |_clave, saldo| !saldo[:neto].zero? }.keys.map(&:first).uniq
      return if cuentas_con_saldo_ids.empty?

      cuentas = cuentas_fuera.index_by(&:id)
      descripciones = cuentas_con_saldo_ids.filter_map do |id|
        cuenta = cuentas[id]
        "#{cuenta.codigo} - #{cuenta.descripcion}" if cuenta
      end
      resumen = descripciones.first(8).join('; ')
      resumen += "; y #{descripciones.length - 8} más" if descripciones.length > 8
      raise ErrorCierre, "No se puede cerrar con selección manual: hay saldos en cuentas nominales fuera de la selección (#{resumen}). Amplíe la selección o regularice esos saldos."
    end

    def validar_saldo_acumulado_puente!(cuenta, fecha_corte)
      raise ErrorCierre, 'La cuenta puente configurada no existe.' unless cuenta

      movimientos = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: cuenta.id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true })
        .where('cabezas_asientos_contables.fecha_equivalente <= ?', fecha_corte)
      importe_neto = Arel.sql(<<~SQL.squish)
        COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito::numeric, 0::numeric)
        - COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito::numeric, 0::numeric)
      SQL
      saldo = importe_contable(movimientos.sum(importe_neto))
      raise ErrorCierre, 'La cuenta puente contiene importes no finitos.' unless saldo.finite?
      return if saldo.zero?

      raise ErrorCierre, "La cuenta puente #{cuenta.codigo} - #{cuenta.descripcion} tiene un saldo acumulado de #{saldo.to_s('F')}. Regularice ese saldo o elija una cuenta puente vacía antes de cerrar."
    end

    def importe_contable(valor)
      valor.nil? ? BigDecimal('0') : BigDecimal(valor.to_s)
    end

    def saldos_por_cuenta(periodo, cuentas, politica_dimensiones)
      ids = cuentas.map(&:id)
      return {} if ids.empty?

      detalles = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: ids)
        .where(cabezas_asientos_contables: {
          periodo_fiscal_id: periodo.id,
          estado: true,
          is_validated: true
        })
        .where(cabezas_asientos_contables: { fecha_equivalente: periodo.fecha_inicio..periodo.fecha_cierre })
        .to_a

      detalles.each_with_object(Hash.new do |hash, key|
        hash[key] = { debito: BigDecimal('0'), credito: BigDecimal('0'), neto: BigDecimal('0'), cuenta_comun: false }
      end) do |detalle, saldos|
        entidad_type, entidad_id = if politica_dimensiones == 'por_entidad'
          [detalle.entidad_type, detalle.entidad_id]
        else
          [nil, nil]
        end
        clave = [detalle.cuenta_contable_auxiliar_id, entidad_type, entidad_id]
        debito = detalle.valor_debito.nil? ? BigDecimal('0') : BigDecimal(detalle.valor_debito.to_s)
        credito = detalle.valor_credito.nil? ? BigDecimal('0') : BigDecimal(detalle.valor_credito.to_s)
        raise ErrorCierre, 'El diario contiene importes no finitos.' unless debito.finite? && credito.finite?
        saldos[clave][:debito] += debito
        saldos[clave][:credito] += credito
        saldos[clave][:neto] += debito - credito
        saldos[clave][:cuenta_comun] ||= detalle.cuenta_comun == true
      end
    end

    def linea(cuenta, lado, monto, entidad_type, entidad_id, cuenta_comun = false)
      control = cuenta.cuenta_control
      raise ErrorCierre, "La cuenta #{cuenta.codigo} no tiene una cuenta control." unless control&.estado && control.is_control

      {
        cuenta_contable_auxiliar_id: cuenta.id,
        cuenta_contable_control_id: control.id,
        valor_debito: lado == 'debito' ? monto : nil,
        valor_credito: lado == 'credito' ? monto : nil,
        cuenta_comun: cuenta_comun,
        entidad_type: entidad_type,
        entidad_id: entidad_id
      }
    end

    def crear_asiento!(periodo, fecha, operacion, tipo_operacion, lineas, descripcion)
      crear_asiento_desde_lineas!(periodo, fecha, operacion, tipo_operacion, lineas, descripcion)
    end

    def crear_asiento_inverso!(destino, fecha, cierre, operacion)
      asientos = cierre.asientos_cierre.includes(:detalles_asientos_contables).order(:id).to_a
      asientos.each do |original|
        lineas = original.detalles_asientos_contables.map do |detalle|
          {
            cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
            cuenta_contable_control_id: detalle.cuenta_contable_control_id,
            valor_debito: detalle.valor_credito,
            valor_credito: detalle.valor_debito,
            cuenta_comun: detalle.cuenta_comun,
            tercero_type: detalle.tercero_type,
            tercero_id: detalle.tercero_id,
            entidad_type: detalle.entidad_type,
            entidad_id: detalle.entidad_id,
            origen_detalle_type: 'DetalleAsientoContable',
            origen_detalle_id: detalle.id
          }
        end
        operacion_original = original.operacion_cierre_anual.to_s.delete_prefix('cierre_')
        tipo_reverso = "reverso_#{operacion_original}"
        crear_asiento_desde_lineas!(destino, fecha, operacion, tipo_reverso, lineas, "Reverso de cierre anual #{cierre.id}") if lineas.any?
      end
    end

    def crear_asiento_desde_lineas!(periodo, fecha, operacion, tipo_operacion, lineas, descripcion)
      return if lineas.empty?
      raise ErrorCierre, 'La fecha del asiento está fuera del período destino.' unless fecha.between?(periodo.fecha_inicio, periodo.fecha_cierre)

      asiento = CabezaAsientoContable.new(
        usuario_creador_id: @actor.id,
        periodo_fiscal_id: periodo.id,
        fecha_equivalente: fecha,
        comentario: "#{descripcion}: #{@motivo}"[0, 255],
        tipo: AsientoContable.cierre_anual,
        estado: true,
        cierre_anual: operacion,
        operacion_cierre_anual: tipo_operacion
      )
      asiento.get_sequence
      detalles = lineas.map do |linea|
        cuenta = CuentaContable.find_by(id: linea[:cuenta_contable_auxiliar_id])
        raise ErrorCierre, 'Una cuenta del cierre ya no existe.' unless cuenta
        control_id = linea[:cuenta_contable_control_id] || cuenta.cuenta_control_id
        control = CuentaContable.find_by(id: control_id, is_control: true)
        raise ErrorCierre, "La cuenta control histórica #{control_id} ya no existe o no es control." unless control
        detalle = DetalleAsientoContable.new(
          cabeza_asiento_contable: asiento,
          cuenta_contable_auxiliar_id: cuenta.id,
          cuenta_contable_control_id: control.id,
          valor_debito: linea[:valor_debito],
          valor_credito: linea[:valor_credito],
          cuenta_comun: linea[:cuenta_comun] == true,
          tercero_type: linea[:tercero_type],
          tercero_id: linea[:tercero_id],
          origen_type: 'CierreAnual',
          origen_id: operacion.id,
          origen_detalle_type: linea[:origen_detalle_type],
          origen_detalle_id: linea[:origen_detalle_id],
          entidad_type: linea[:entidad_type],
          entidad_id: linea[:entidad_id]
        )
        detalle.valid?
        detalle.otras_validaciones({})
        raise ErrorCierre, detalle.errors.full_messages.join(' ') if detalle.errors.any?
        detalle
      end
      asiento.detalles_asientos_contables = detalles
      balance = asiento.validate_detalles_amount(detalles)
      raise ErrorCierre, balance.get_msgs.join(' ') unless balance.status_valid
      raise ErrorCierre, asiento.errors.full_messages.join(' ') unless asiento.valid?

      asiento.save!
      asiento
    end

    def snapshot_configuracion(configuracion, cuentas)
      {
        configuracion_id: configuracion.id,
        cuenta_puente: serializar_cuenta(configuracion.cuenta_puente),
        cuenta_acumulacion: serializar_cuenta(configuracion.cuenta_acumulacion),
        alcance_cuentas_nominales: configuracion.alcance_cuentas_nominales,
        cuentas_nominales_seleccionadas: configuracion.cuentas_nominales.order(:id).map { |cuenta| serializar_cuenta(cuenta) },
        cuentas_nominales_procesadas: cuentas.compact.uniq(&:id).map { |cuenta| serializar_cuenta(cuenta) },
        fecha_reverso: configuracion.fecha_reverso,
        tratamiento_dimensiones: configuracion.tratamiento_dimensiones,
        nominal_inactiva: configuracion.nominal_inactiva
      }
    end

    def serializar_cuenta(cuenta)
      { id: cuenta.id, codigo: cuenta.codigo, descripcion: cuenta.descripcion }
    end

    def crear_operacion!(periodo, snapshot, reversa_de, fecha)
      generation = ::CierreAnual.where(periodo_fiscal_id: periodo.id).maximum(:generacion).to_i + 1
      ::CierreAnual.create!(
        periodo_fiscal: periodo,
        actor: @actor,
        reversa_de: reversa_de,
        generacion: generation,
        request_key: @request_key,
        request_fingerprint: fingerprint_solicitud(periodo, snapshot),
        accion: @accion,
        estado: 'procesando',
        motivo: @motivo,
        configuracion_snapshot: snapshot,
        fecha_aplicacion: fecha
      )
    end

    def fingerprint_solicitud(periodo, snapshot)
      Digest::SHA256.hexdigest(JSON.generate(canonicalizar({
        accion: @accion,
        periodo_id: periodo.id,
        actor_id: @actor.id,
        motivo: @motivo,
        configuracion: snapshot
      })))
    end

    def validar_reintento!(existente)
      fingerprint = Digest::SHA256.hexdigest(JSON.generate(canonicalizar({
        accion: @accion,
        periodo_id: existente.periodo_fiscal_id,
        actor_id: @actor.id,
        motivo: @motivo,
        configuracion: existente.configuracion_snapshot
      })))
      unless existente.request_fingerprint == fingerprint && existente.completada?
        raise ErrorCierre, 'La clave de solicitud ya fue utilizada con otra operación o no se completó.'
      end
    end

    def canonicalizar(valor)
      case valor
      when Hash
        valor.keys.sort_by(&:to_s).each_with_object({}) do |clave, resultado|
          resultado[clave.to_s] = canonicalizar(valor[clave])
        end
      when Array
        valor.map { |item| canonicalizar(item) }
      else
        valor
      end
    end
  end
end
