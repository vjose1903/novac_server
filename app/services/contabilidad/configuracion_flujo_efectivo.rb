require 'set'

module Contabilidad
  class ConfiguracionFlujoEfectivo
    class ErrorOperacion < StandardError; end

    LOCK_KEY = 'configuracion-flujo-efectivo'.freeze
    FECHA_FORMATO = /\A\d{4}-\d{2}-\d{2}\z/.freeze
    MENSAJE_DIAGNOSTICO = 'Diagnóstico del mayor GL; no confirma conciliación ni liquidación bancaria.'.freeze
    POLITICAS_REQUERIDAS = PoliticaFlujoEfectivo::REQUERIDAS
    REVERSAS_SELECTORES = {
      ['ReversionReciboIngreso', 'recibo_ingreso_reversion'] => %w[recibo_ingreso],
      ['ReversionPagoContable', 'pago_suplidor_contable_reversa'] => %w[pago_suplidor_cheque],
      ['ReversionPagoContable', 'pago_suplidor_local_mixto_reversa'] => %w[pago_suplidor_local_mixto],
      ['PagoFactura', 'pago_suplidor_fx_reversa'] => %w[pago_suplidor_fx],
      ['ReversionLiquidacionTarjeta', 'reversa_liquidacion_tarjeta'] => %w[liquidacion_tarjeta],
      ['DiferenciaCuadreCaja', 'reversa_cuadre_caja_diferencia'] => %w[cuadre_caja_diferencia],
      ['LiquidacionContableCheque', 'liquidacion_suplidor_cheque_reversion'] => %w[liquidacion_suplidor_cheque],
      ['LiquidacionDeposito', 'deposito_liquidacion_reversion'] => %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro],
      ['Nota', 'nota_credito_venta_reversion'] => %w[nota_credito_venta],
      ['Nota', 'nota_credito_venta_contado_reversion'] => %w[nota_credito_venta_contado],
      ['Nota', 'nota_debito_venta_reversion'] => %w[nota_debito_venta],
      ['ReversionAjusteCobroContable', 'reversa_descuento_cobro_cliente'] => %w[descuento_cobro_cliente],
      ['NotaCreditoCompra', 'nota_credito_compra_fx_reversa'] => %w[nota_credito_compra_fx],
      ['NotaCreditoCompra', 'nota_credito_compra_local_reversa'] => %w[nota_credito_compra_local],
      **LineaPlantillaAsientoAutomatico::EVENTOS_ANTICIPO.to_h { |evento| [['ReversionAnticipoContable', "reversa_#{evento}"], [evento]] },
      **LineaPlantillaAsientoAutomatico::REGLAS_RETENCION.keys.to_h { |evento| [['ReversionRetencionAplicadaContable', "reversa_#{evento}"], [evento]] }
    }.freeze

    def consultar(fecha:)
      fecha = normalizar_fecha!(fecha, 'fecha')
      ultima = ::ConfiguracionFlujoEfectivo.includes(:politicas_flujo_efectivo, :reglas_flujo_efectivo, cuentas_efectivo_configuradas: :cuenta_contable)
        .where('publicada_at IS NOT NULL').order(version: :desc).first
      configuracion = ::ConfiguracionFlujoEfectivo.includes(:politicas_flujo_efectivo, :reglas_flujo_efectivo, cuentas_efectivo_configuradas: :cuenta_contable)
        .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha)
        .order(vigente_desde: :desc, version: :desc).first

      {
        fecha: fecha.iso8601,
        ultima_vigente_desde: ultima&.vigente_desde&.iso8601,
        proxima_fecha_publicable: ultima ? (ultima.vigente_desde + 1.day).iso8601 : nil,
        ultima_configuracion: serializar(ultima),
        configuracion: serializar(configuracion),
        configurada: configuracion.present?,
        diagnosticos: configuracion ? diagnosticos_completitud(configuracion) : ['No existe una configuración de efectivo y equivalentes vigente para esta fecha.'],
        completitud_estructural: configuracion ? { completa: diagnosticos_completitud(configuracion).empty?, diagnosticos: diagnosticos_completitud(configuracion) } : { completa: false, diagnosticos: ['No existe una configuración vigente.'] },
        cobertura_rango: { estado: 'pendiente', mensaje: 'La cobertura exacta por movimiento se consulta en GET /reportes_contables/estado_flujo_efectivo/cobertura.' },
        habilita_efe_oficial: habilita_efe_oficial?(configuracion),
        opciones_catalogo: opciones_catalogo
      }
    end

    def publicar!(atributos:, actor:)
      raise ErrorOperacion, 'Debe iniciar sesión para publicar la configuración.' unless actor

      fecha = normalizar_fecha!(atributos[:vigente_desde], 'vigente_desde')
      motivo = atributos[:motivo].to_s.strip
      raise ErrorOperacion, 'El motivo es obligatorio y no puede superar 500 caracteres.' if motivo.blank? || motivo.length > 500
      metodo = atributos[:metodo].to_s.presence
      raise ErrorOperacion, 'El método debe ser directo o indirecto.' if metodo.present? && !%w[directo indirecto].include?(metodo)
      filas = normalizar_cuentas!(atributos[:cuentas] || [])
      politicas = normalizar_politicas!(atributos[:politicas] || [], metodo)
      reglas = normalizar_reglas!(atributos[:reglas] || [], metodo, politicas)

      ::ConfiguracionFlujoEfectivo.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        ultima = ::ConfiguracionFlujoEfectivo.order(version: :desc).lock.first
        if ultima && fecha <= ultima.vigente_desde
          raise ErrorOperacion, 'La nueva fecha de vigencia debe ser posterior a la última configuración publicada.'
        end

        ids_cuentas_efectivo = filas.map { |fila| fila[:cuenta_contable_id] }
        ids_cuentas_reglas = reglas.filter_map { |fila| fila[:cuenta_contable_id] }
        ids_bases_nominales = politicas.filter_map do |fila|
          fila[:cuenta_contable_id] if fila[:politica] == 'base_ajuste_indirecto' && fila[:opcion] == 'otro_resultado'
        end
        cuentas = validar_cuentas!(ids_cuentas_efectivo + ids_cuentas_reglas + ids_bases_nominales)
        validar_tipo_cuenta!(cuentas, ids_cuentas_efectivo, 'R', 'Las cuentas de efectivo y equivalentes deben ser reales (tipo R) y auxiliares.')
        validar_tipos_cuenta!(cuentas, ids_cuentas_reglas, %w[R N], 'Las cuentas de ajuste indirecto deben ser reales o nominales y auxiliares.')
        validar_clases_ajuste!(reglas, cuentas, ids_cuentas_efectivo)
        validar_tipo_cuenta!(cuentas, ids_bases_nominales, 'N', 'La cuenta base de otro_resultado debe ser nominal (tipo N) y auxiliar.')
        raise ErrorOperacion, 'Una cuenta de efectivo o equivalente no puede usarse también como ajuste indirecto.' if (ids_cuentas_efectivo & ids_cuentas_reglas).any?
        raise ErrorOperacion, 'La cuenta base de otro_resultado no puede repetirse como ajuste indirecto.' if (ids_bases_nominales & ids_cuentas_reglas).any?
        cuentas_seleccionadas = (ids_cuentas_efectivo + ids_cuentas_reglas + ids_bases_nominales).uniq.index_with { |id| cuentas.fetch(id) }
        validar_no_duplicar_ancestros!(cuentas_seleccionadas)
        validar_asociaciones_indirectas!(metodo, politicas, reglas)

        configuracion = ::ConfiguracionFlujoEfectivo.new(
          version: (ultima&.version || 0) + 1,
          vigente_desde: fecha,
          motivo: motivo,
          user_creacion: actor,
          metodo: metodo,
          publicada_at: Time.current
        )
        filas.each do |fila|
          configuracion.cuentas_efectivo_configuradas.build(
            cuenta_contable: cuentas.fetch(fila[:cuenta_contable_id]),
            clasificacion: fila[:clasificacion],
            restringida: fila[:restringida]
          )
        end
        politicas.each do |fila|
          cuenta = fila[:cuenta_contable_id] && cuentas.fetch(fila[:cuenta_contable_id])
          configuracion.politicas_flujo_efectivo.build(fila.merge(cuenta_contable: cuenta))
        end
        reglas.each do |fila|
          cuenta = fila[:cuenta_contable_id] && cuentas.fetch(fila[:cuenta_contable_id])
          configuracion.reglas_flujo_efectivo.build(fila.merge(cuenta_contable: cuenta))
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

      configuraciones = ::ConfiguracionFlujoEfectivo.where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha_hasta)
        .order(vigente_desde: :asc, version: :asc).to_a
      configuracion = configuraciones.select { |item| item.vigente_desde <= fecha_desde }.max_by { |item| [item.vigente_desde, item.version] }
      raise ErrorOperacion, 'No existe una configuración vigente al inicio del rango; se bloquea el diagnóstico para evitar aplicar una versión parcial.' unless configuracion
      cambios_en_rango = configuraciones.select { |item| item.vigente_desde > fecha_desde && item.vigente_desde <= fecha_hasta }
      if cambios_en_rango.any?
        raise ErrorOperacion, 'La configuración de efectivo y equivalentes cambia dentro del rango; no se presentan cifras parciales. Divida el rango por versión.'
      end
      configuracion = ::ConfiguracionFlujoEfectivo.includes(cuentas_efectivo_configuradas: :cuenta_contable)
        .where('vigente_desde <= ? AND publicada_at IS NOT NULL', fecha_hasta)
        .find(configuracion.id)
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

    def selector_evento_disponible?(fuente:, evento:, rol:, plantilla_key:, plantilla_version:)
      opciones_selectores_evento.any? do |item|
        item.values_at(:fuente, :evento, :rol, :plantilla_key, :plantilla_version) ==
          [fuente, evento, rol, plantilla_key, plantilla_version]
      end
    end

    private

    def normalizar_politicas!(values, metodo)
      raise ErrorOperacion, 'politicas debe ser una lista.' unless values.is_a?(Array)
      filas = values.map do |raw|
        item = raw.respond_to?(:to_h) ? raw.to_h.symbolize_keys : nil
        raise ErrorOperacion, 'Una política de efectivo no es válida.' unless item
        politica = item[:politica].to_s
        opcion = item[:opcion].to_s
        raise ErrorOperacion, "La opción #{opcion} no es válida para #{politica}." unless PoliticaFlujoEfectivo::OPCIONES.fetch(politica, []).include?(opcion)
        cuenta_id = item[:cuenta_contable_id].presence&.to_i
        tratamiento_base = item[:tratamiento_base].presence
        sin_cuenta_devengada = item.key?(:sin_cuenta_devengada) ? item[:sin_cuenta_devengada] : nil
        confirma_sin_impacto_resultado = item.key?(:confirma_sin_impacto_resultado) ? item[:confirma_sin_impacto_resultado] : nil
        if PoliticaFlujoEfectivo::CLASIFICABLES.include?(politica)
          if metodo == 'directo' && (tratamiento_base.present? || !sin_cuenta_devengada.nil? || !confirma_sin_impacto_resultado.nil?)
            raise ErrorOperacion, 'tratamiento_base, sin_cuenta_devengada y confirma_sin_impacto_resultado solo aplican al método indirecto.'
          end
          if tratamiento_base.present? && !PoliticaFlujoEfectivo::TRATAMIENTOS_BASE.include?(tratamiento_base)
            raise ErrorOperacion, "El tratamiento base de #{politica} no es válido."
          end
          unless sin_cuenta_devengada.nil? || [true, false].include?(sin_cuenta_devengada)
            raise ErrorOperacion, "sin_cuenta_devengada de #{politica} debe ser booleano."
          end
          unless confirma_sin_impacto_resultado.nil? || [true, false].include?(confirma_sin_impacto_resultado)
            raise ErrorOperacion, "confirma_sin_impacto_resultado de #{politica} debe ser booleano."
          end
          if tratamiento_base != 'no_incluido_en_resultado' && !confirma_sin_impacto_resultado.nil?
            raise ErrorOperacion, "confirma_sin_impacto_resultado solo aplica cuando #{politica} usa no_incluido_en_resultado."
          end
        elsif tratamiento_base.present? || !sin_cuenta_devengada.nil? || !confirma_sin_impacto_resultado.nil?
          raise ErrorOperacion, 'tratamiento_base, sin_cuenta_devengada y confirma_sin_impacto_resultado solo aplican a políticas de intereses y dividendos.'
        end
        if politica == 'base_ajuste_indirecto'
          raise ErrorOperacion, 'La política base_ajuste_indirecto solo aplica al método indirecto.' if metodo == 'directo'
          if opcion == 'otro_resultado'
            raise ErrorOperacion, 'otro_resultado requiere rubro y cuenta auxiliar activa.' if item[:etiqueta].to_s.strip.blank? || cuenta_id.blank?
          end
        elsif item[:etiqueta].present? || cuenta_id.present?
          raise ErrorOperacion, 'etiqueta y cuenta_contable_id solo aplican a base_ajuste_indirecto/otro_resultado.'
        end
        { politica: politica, opcion: opcion, etiqueta: item[:etiqueta].to_s.strip.presence,
          cuenta_contable_id: cuenta_id, tratamiento_base: tratamiento_base,
          sin_cuenta_devengada: sin_cuenta_devengada,
          confirma_sin_impacto_resultado: confirma_sin_impacto_resultado }
      end
      ids = filas.map { |fila| fila[:politica] }
      extra = ids - POLITICAS_REQUERIDAS
      raise ErrorOperacion, "Políticas desconocidas o duplicadas: #{extra.join(', ')}." if extra.any? || ids.uniq.length != ids.length
      filas
    end

    def normalizar_reglas!(values, metodo, politicas)
      raise ErrorOperacion, 'reglas debe ser una lista.' unless values.is_a?(Array)
      politica_transferencias = politicas.find { |fila| fila[:politica] == 'transferencias_propias' }&.fetch(:opcion)
      selectores = opciones_selectores_evento.map do |item|
        item.values_at(:fuente, :evento, :rol, :plantilla_key, :plantilla_version)
      end
      filas = values.map.with_index do |raw, index|
        item = raw.respond_to?(:to_h) ? raw.to_h.symbolize_keys : nil
        raise ErrorOperacion, "La regla #{index + 1} no es válida." unless item
        tipo = item[:selector_tipo].to_s
        actividad = item[:actividad].to_s
        politica_key = item[:politica_key].presence
        if politica_key.present? && %w[evento manual].include?(tipo)
          raise ErrorOperacion, "La política vinculada de la regla #{index + 1} no es válida." unless PoliticaFlujoEfectivo::CLASIFICABLES.include?(politica_key)
          raise ErrorOperacion, 'Las políticas de intereses/dividendos solo se pueden vincular a reglas de evento o manuales.' unless %w[evento manual].include?(tipo)
          politica = politicas.find { |fila| fila[:politica] == politica_key }
          raise ErrorOperacion, "La política #{politica_key} debe existir en el mismo snapshot." unless politica
          raise ErrorOperacion, "La política #{politica_key} debe tener una opción de operación, inversión o financiamiento." unless %w[operacion inversion financiamiento].include?(politica[:opcion])
        elsif politica_key.present? && tipo == 'cuenta_contable'
          raise ErrorOperacion, 'La política vinculada de la regla de cuenta no es válida.' unless PoliticaFlujoEfectivo::CLASIFICABLES.include?(politica_key)
          unless %w[reclasificacion_politica saldo_devengado_politica].include?(item[:clase_ajuste].to_s)
            raise ErrorOperacion, 'politica_key solo aplica a reclasificacion_politica o saldo_devengado_politica.'
          end
          politica = politicas.find { |fila| fila[:politica] == politica_key }
          raise ErrorOperacion, "La política #{politica_key} debe existir en el mismo snapshot." unless politica
        elsif politica_key.present?
          raise ErrorOperacion, 'politica_key no aplica a este selector.'
        end
        raise ErrorOperacion, "La actividad de la regla #{index + 1} no es válida." unless ReglaFlujoEfectivo::ACTIVIDADES.include?(actividad)
        orden = Integer(item[:orden].to_s, 10)
        raise ErrorOperacion, 'El orden debe ser un entero positivo.' unless orden.positive?
        fila = {
          selector_tipo: tipo, actividad: actividad, rubro: item[:rubro].to_s.strip,
          orden: orden, ajuste_indirecto: item[:ajuste_indirecto].presence,
          politica_key: politica_key, clase_ajuste: item[:clase_ajuste].presence,
          cuenta_dedicada: item[:cuenta_dedicada], actividad_destino: item[:actividad_destino].presence
        }
        if tipo == 'evento'
          raise ErrorOperacion, 'clase_ajuste solo aplica a reglas por cuenta del método indirecto.' if fila[:clase_ajuste].present?
          raise ErrorOperacion, 'actividad_destino solo aplica a reclasificacion_no_operativa por cuenta.' if fila[:actividad_destino].present?
          version = Integer(item[:plantilla_version].to_s, 10)
          identidad = [item[:fuente].to_s, item[:evento].to_s, item[:rol].to_s, item[:plantilla_key].to_s, version]
          raise ErrorOperacion, 'La regla usa una identidad fuente/evento/rol/plantilla/versión inexistente; elija una opción exacta del catálogo.' unless selectores.include?(identidad)
          if identidad[0] == 'LiquidacionTransferencia' &&
              (politica_transferencias != 'excluir_del_flujo' || actividad != 'transferencia_interna')
            raise ErrorOperacion, 'Las reversas de transferencias solo se pueden clasificar como internas con la política excluir_del_flujo.'
          end
          fila.merge!(
            fuente: identidad[0], evento: identidad[1], rol: identidad[2],
            plantilla_key: identidad[3], plantilla_version: identidad[4], cuenta_contable_id: nil
          )
        elsif tipo == 'cuenta_contable'
          cuenta_id = Integer(item[:cuenta_contable_id].to_s, 10)
          fila.merge!(cuenta_contable_id: cuenta_id, fuente: nil, evento: nil, rol: nil, plantilla_key: nil, plantilla_version: nil)
        elsif tipo == 'manual'
          raise ErrorOperacion, 'clase_ajuste solo aplica a reglas por cuenta del método indirecto.' if fila[:clase_ajuste].present?
          raise ErrorOperacion, 'actividad_destino solo aplica a reclasificacion_no_operativa por cuenta.' if fila[:actividad_destino].present?
          raise ErrorOperacion, 'Una regla manual no admite cuenta, identidad automática ni ajuste indirecto.' if
            %i[cuenta_contable_id fuente evento rol plantilla_key plantilla_version ajuste_indirecto].any? { |campo| item[campo].present? }
          raise ErrorOperacion, 'Las reglas manuales no pueden ser transferencias internas.' if actividad == 'transferencia_interna'
          fila.merge!(cuenta_contable_id: nil, fuente: nil, evento: nil, rol: nil, plantilla_key: nil, plantilla_version: nil, ajuste_indirecto: nil)
        else
          raise ErrorOperacion, 'selector_tipo debe ser evento, cuenta_contable o manual.'
        end
        raise ErrorOperacion, 'El rubro es obligatorio y no puede superar 100 caracteres.' if fila[:rubro].blank? || fila[:rubro].length > 100
        if metodo == 'directo'
          raise ErrorOperacion, 'El método directo solo admite reglas de evento o manuales.' unless %w[evento manual].include?(tipo)
          raise ErrorOperacion, 'clase_ajuste solo aplica al método indirecto.' if fila[:clase_ajuste].present?
        elsif metodo == 'indirecto'
          if actividad == 'operacion'
            if tipo == 'cuenta_contable'
              validar_regla_ajuste_normalizada!(fila, politicas, index)
            elsif tipo == 'evento'
              raise ErrorOperacion, 'La regla de evento operativo indirecta clasifica efectivo y no admite ajuste de signo.' if fila[:ajuste_indirecto].present?
            else
              raise ErrorOperacion, 'La clasificación manual indirecta no admite ajuste de signo.' if fila[:ajuste_indirecto].present?
            end
          else
            raise ErrorOperacion, 'Inversión, financiamiento y transferencias propias requieren reglas de evento o manuales sin ajuste de signo.' unless %w[evento manual].include?(tipo) && fila[:ajuste_indirecto].blank?
          end
        end
        if actividad == 'transferencia_interna' && tipo == 'manual'
          raise ErrorOperacion, 'Las transferencias internas requieren identidad automática exacta; no admiten reglas manuales.'
        end
        if actividad == 'transferencia_interna' && politica_transferencias != 'excluir_del_flujo'
          raise ErrorOperacion, 'Para excluir una transferencia propia, configure explícitamente transferencias_propias como excluir_del_flujo.'
        end
        fila
      rescue ArgumentError, TypeError
        raise ErrorOperacion, "El orden, la cuenta o la versión de plantilla de la regla #{index + 1} no es válido."
      end
      keys_selector = filas.map do |fila|
        if fila[:selector_tipo] == 'manual'
          ['manual', fila[:actividad], fila[:rubro].downcase]
        else
          [fila[:selector_tipo], fila[:fuente], fila[:evento], fila[:rol], fila[:plantilla_key], fila[:plantilla_version], fila[:cuenta_contable_id]]
        end
      end
      raise ErrorOperacion, 'No se permiten selectores repetidos ni órdenes duplicados en una versión.' unless keys_selector.uniq.length == filas.length && filas.map { |fila| fila[:orden] }.uniq.length == filas.length
      filas
    end

    def validar_regla_ajuste_normalizada!(fila, politicas, index)
      clase = fila[:clase_ajuste]
      raise ErrorOperacion, "La clase de ajuste de la regla #{index + 1} es obligatoria." unless ReglaFlujoEfectivo::CLASES_AJUSTE.include?(clase)
      signo = fila[:ajuste_indirecto]
      case clase
      when 'capital_trabajo', 'partida_no_monetaria'
        raise ErrorOperacion, "La regla #{index + 1} requiere mantener_signo o invertir_signo." unless %w[mantener_signo invertir_signo].include?(signo)
        raise ErrorOperacion, "La regla #{index + 1} no admite politica_key." if fila[:politica_key].present?
      when 'sin_ajuste', 'saldo_devengado_politica'
        raise ErrorOperacion, "La regla #{index + 1} requiere ajuste_indirecto=sin_ajuste." unless signo == 'sin_ajuste'
      when 'reclasificacion_politica'
        raise ErrorOperacion, "La regla #{index + 1} de reclasificación requiere una política incluida en resultado." unless
          fila[:politica_key].present? && politicas.find { |item| item[:politica] == fila[:politica_key] }&.dig(:tratamiento_base) == 'incluido_en_resultado'
        raise ErrorOperacion, "La regla #{index + 1} de reclasificación no admite ajuste_indirecto." if signo.present?
      when 'reclasificacion_no_operativa'
        raise ErrorOperacion, "La regla #{index + 1} requiere actividad_destino inversion o financiamiento." unless ReglaFlujoEfectivo::ACTIVIDADES_DESTINO.include?(fila[:actividad_destino])
        raise ErrorOperacion, "La regla #{index + 1} de reclasificación no admite política ni ajuste_indirecto." if fila[:politica_key].present? || signo.present?
      end
      dedicated_required = %w[partida_no_monetaria reclasificacion_politica saldo_devengado_politica reclasificacion_no_operativa].include?(clase)
      if dedicated_required && fila[:cuenta_dedicada] != true
        raise ErrorOperacion, "La regla #{index + 1} requiere confirmar cuenta_dedicada=true."
      end
      if !dedicated_required && !fila[:cuenta_dedicada].nil?
        raise ErrorOperacion, "La regla #{index + 1} no admite cuenta_dedicada para esta clase."
      end
      if clase != 'reclasificacion_no_operativa' && fila[:actividad_destino].present?
        raise ErrorOperacion, "La regla #{index + 1} solo admite actividad_destino para reclasificacion_no_operativa."
      end
    end

    def validar_clases_ajuste!(reglas, cuentas, cuentas_efectivo_ids)
      reglas.select { |fila| fila[:selector_tipo] == 'cuenta_contable' }.each do |fila|
        cuenta = cuentas.fetch(fila[:cuenta_contable_id])
        clase = fila[:clase_ajuste]
        next if clase.blank? # Publicaciones parciales se conservan y quedan incompletas.
        raise ErrorOperacion, "La cuenta #{cuenta.codigo} no puede ser efectivo y ajuste indirecto." if cuentas_efectivo_ids.include?(cuenta.id)
        if clase == 'capital_trabajo' && cuenta.tipo != 'R'
          raise ErrorOperacion, "Capital de trabajo requiere una cuenta real R (cuenta #{cuenta.codigo})."
        end
        if %w[reclasificacion_politica reclasificacion_no_operativa].include?(clase) && cuenta.tipo != 'N'
          raise ErrorOperacion, "La reclasificación requiere una cuenta nominal N (cuenta #{cuenta.codigo})."
        end
        if clase == 'saldo_devengado_politica' && cuenta.tipo != 'R'
          raise ErrorOperacion, "El saldo devengado de intereses/dividendos requiere una cuenta real R (cuenta #{cuenta.codigo})."
        end
      end
    end

    def validar_asociaciones_indirectas!(metodo, politicas, reglas)
      return unless metodo == 'indirecto'

      PoliticaFlujoEfectivo::CLASIFICABLES.each do |key|
        politica = politicas.find { |item| item[:politica] == key }
        next unless politica
        vinculadas = reglas.select { |regla| regla[:politica_key] == key }
        cuentas_resultado = vinculadas.select { |regla| regla[:clase_ajuste] == 'reclasificacion_politica' }
        cuentas_devengadas = vinculadas.select { |regla| regla[:clase_ajuste] == 'saldo_devengado_politica' }
        if politica[:tratamiento_base] == 'no_incluido_en_resultado' && cuentas_resultado.any?
          raise ErrorOperacion, "#{key} está declarada no incluida en resultado y no puede tener cuentas N de reclasificación."
        end
        if politica[:sin_cuenta_devengada] == true && cuentas_devengadas.any?
          raise ErrorOperacion, "#{key} declara que no tiene cuenta devengada y no puede vincular cuentas R."
        end
      end
    end

    def opciones_catalogo
      {
        metodos: [{ value: 'directo', label: 'Directo' }, { value: 'indirecto', label: 'Indirecto' }],
        politicas: PoliticaFlujoEfectivo::OPCIONES.map do |politica, valores|
          { politica: politica, opciones: valores.map { |valor| catalogo_opcion_politica(politica, valor) } }
        end,
        actividades: ReglaFlujoEfectivo::ACTIVIDADES,
        politicas_vinculables_a_reglas: PoliticaFlujoEfectivo::CLASIFICABLES.map do |politica|
          { politica: politica, label: politica.humanize }
        end,
        tipos_selector: %w[evento cuenta_contable manual],
        ajustes_indirectos: ReglaFlujoEfectivo::AJUSTES_INDIRECTOS,
        clases_ajuste_indirecto: [
          { value: 'capital_trabajo', label: 'Capital de trabajo', tipos_cuenta: ['R'], requiere_signo: true,
            ayuda: 'Ajusta el cambio de una cuenta real de operación; la regla define cómo tratar débito menos crédito.',
            ejemplo: 'Un aumento de cuentas por cobrar suele reducir el efectivo operativo y se configura con invertir_signo.' },
          { value: 'partida_no_monetaria', label: 'Partida no monetaria', tipos_cuenta: %w[R N], requiere_signo: true, requiere_cuenta_dedicada: true,
            ayuda: 'Ajusta movimientos de un auxiliar usado exclusivamente para la partida no monetaria declarada.',
            ejemplo: 'La depreciación acumulada o el gasto de depreciación requiere un auxiliar dedicado y el signo que corresponda.' },
          { value: 'reclasificacion_politica', label: 'Reclasificación de interés o dividendo', tipos_cuenta: ['N'], requiere_signo: false, requiere_politica: true, requiere_cuenta_dedicada: true,
            ayuda: 'Revierte del resultado neto el impacto de una cuenta nominal dedicada a la política vinculada.',
            ejemplo: 'Si un gasto de intereses redujo el resultado en 100, el reporte suma 100 al resultado base y presenta el pago real según la política.' },
          { value: 'reclasificacion_no_operativa', label: 'Ganancia o pérdida de inversión/financiamiento', tipos_cuenta: ['N'], requiere_signo: false, requiere_actividad_destino: true, requiere_cuenta_dedicada: true,
            ayuda: 'Revierte del resultado neto el impacto de una cuenta nominal dedicada a ganancias o pérdidas asociadas a inversión o financiamiento. No clasifica ni suma el efectivo.',
            ejemplo: 'Si una ganancia por venta de un activo aumentó el resultado en 100, el reporte resta 100 del flujo operativo; el efectivo recibido se clasifica aparte con la regla exacta de la línea de banco.' },
          { value: 'saldo_devengado_politica', label: 'Saldo devengado por cobrar/pagar', tipos_cuenta: ['R'], requiere_signo: false, requiere_politica: true, requiere_cuenta_dedicada: true,
            ayuda: 'Excluye esta cuenta por cobrar/pagar de los ajustes generales; el efectivo real se toma de la línea cash asociada a la política.',
            ejemplo: 'Un aumento de intereses por pagar no se suma como capital de trabajo cuando los intereses pagados se presentan por su cash real.' },
          { value: 'sin_ajuste', label: 'Sin ajuste', tipos_cuenta: %w[R N], requiere_signo: false,
            ayuda: 'Declara explícitamente que este auxiliar no aporta ajuste al método indirecto.',
            ejemplo: 'Una cuenta con actividad que ya queda reflejada en la base puede marcarse sin ajuste.' }
        ],
        tratamientos_base: [
          { value: 'incluido_en_resultado', label: 'Incluido en el resultado neto',
            ayuda: 'El interés o dividendo ya afectó el resultado neto usado como base. El método indirecto revierte ese impacto de la cuenta nominal y presenta el efectivo real según la actividad elegida.',
            ejemplo: 'Un gasto de intereses de 100 reduce el resultado; el reporte suma 100 y presenta el pago efectivo en operación, inversión o financiamiento según su política.' },
          { value: 'no_incluido_en_resultado', label: 'No incluido en el resultado neto',
            ayuda: 'Seleccione solo si el concepto no afectó el resultado neto. Debe confirmar que no existe una partida nominal N de esta política que requiera reclasificación.',
            ejemplo: 'Si el interés recibido de 80 se registró directamente contra efectivo y no pasó por ingresos, confirme que no hay cuenta N de interés que el reporte deba revertir; el efectivo real se presenta en la actividad elegida.' }
        ],
        confirmacion_sin_impacto_resultado: {
          field: 'confirma_sin_impacto_resultado',
          requerida_cuando: { tratamiento_base: 'no_incluido_en_resultado' },
          label: 'Confirmo que no hay impacto en el resultado neto ni cuenta nominal que reclasificar',
          ayuda: 'La confirmación es necesaria porque el resultado neto suma todas las cuentas nominales. Si existe una cuenta N del concepto, seleccione incluido en resultado y vincule la cuenta para su reverso.',
          ejemplo: 'Marque sí solo cuando el interés o dividendo se registró sin afectar ingresos o gastos del resultado.'
        },
        actividades_destino_reclasificacion: ReglaFlujoEfectivo::ACTIVIDADES_DESTINO.map do |value|
          { value: value, label: value.humanize }
        end,
        bases_ajuste_indirecto: [
          { value: 'resultado_neto', label: 'Resultado neto', disponible: true },
          { value: 'resultado_antes_impuestos', label: 'Resultado antes de impuestos', disponible: false, motivo: 'No existe clasificación explícita para calcular esta base.' },
          { value: 'resultado_operativo', label: 'Resultado operativo', disponible: false, motivo: 'El sistema no conserva una clasificación explícita de resultado operativo.' },
          { value: 'otro_resultado', label: 'Otro resultado', disponible: false, requiere: %w[etiqueta cuenta_contable_id], motivo: 'El reporte actual aún no calcula un resultado base por cuenta.' }
        ],
        rubro: { longitud_maxima: 100 }, orden: { minimo: 1 },
        selectores_evento: opciones_selectores_evento
      }
    end

    def opciones_selectores_evento
      identidades = ContabilizacionAutomatica.where.not(procesado_at: nil)
        .distinct.pluck(:origen_type, :evento_key, :plantilla_key, :plantilla_version)
      PlantillaAsientoAutomatico.where(key: %w[transferencia_salida transferencia_entrada])
        .where.not(publicada_at: nil).distinct.pluck(:key, :version).each do |key, version|
        identidades << ['LiquidacionTransferencia', "#{key}_reversion", key, version]
      end
      claves_reversa = REVERSAS_SELECTORES.values.flatten.uniq
      PlantillaAsientoAutomatico.where(key: claves_reversa).where.not(publicada_at: nil)
        .distinct.pluck(:key, :version).each do |key, version|
        REVERSAS_SELECTORES.each do |(fuente, evento), claves|
          identidades << [fuente, evento, key, version] if claves.include?(key)
        end
      end
      identidades.flat_map do |fuente, evento, key, version|
        plantilla = PlantillaAsientoAutomatico.includes(:lineas_plantillas_asientos_automaticos)
          .find_by(key: key, version: version)
        next [] unless plantilla&.publicada_at.present?
        evento_semantico = evento
        # Las reversas conservan los roles de la plantilla histórica.
        if (claves = REVERSAS_SELECTORES[[fuente, evento]])
          next [] unless claves.include?(key)
          evento_semantico = key
        end
        if fuente == 'LiquidacionTransferencia'
          evento_base = evento.to_s.delete_suffix('_reversion')
          next [] unless %w[transferencia_salida transferencia_entrada].include?(evento_base) &&
            evento.to_s == "#{evento_base}_reversion" && key == evento_base
          evento_semantico = evento_base
        end
        plantilla.lineas_plantillas_asientos_automaticos.filter_map do |linea|
          rol = linea.rol_contable_semantico(evento_semantico)
          next if rol.blank?
          {
            fuente: fuente, evento: evento, rol: rol, plantilla_key: key, plantilla_version: version,
            etiqueta: [fuente, evento, rol, "#{key} v#{version}"].map { |token| token.to_s.demodulize.underscore.humanize }.join(' · ')
          }
        end
      end.uniq { |item| item.values_at(:fuente, :evento, :rol, :plantilla_key, :plantilla_version) }
    end

    def diagnosticos_completitud(configuracion)
      diagnostics = []
      diagnostics << 'La versión legacy no especifica método directo o indirecto.' if configuracion.metodo.blank?
      diagnostics << 'Seleccione al menos una cuenta auxiliar como efectivo o equivalente.' if configuracion.cuentas_efectivo_configuradas.empty?
      politicas = configuracion.politicas_flujo_efectivo.index_by(&:politica)
      requeridas = POLITICAS_REQUERIDAS - (configuracion.metodo == 'directo' ? ['base_ajuste_indirecto'] : [])
      missing = requeridas - politicas.keys
      diagnostics << "Faltan políticas explícitas: #{missing.join(', ')}." if missing.any?
      if configuracion.metodo == 'indirecto'
        base = politicas['base_ajuste_indirecto']
        diagnostics << 'Falta seleccionar una base para los ajustes indirectos.' unless base
        diagnostics << 'La base de resultado antes de impuestos no se puede calcular con las clasificaciones disponibles.' if base&.opcion == 'resultado_antes_impuestos'
        diagnostics << 'La base de resultado operativo no se calcula porque no existe una clasificación explícita disponible.' if base&.opcion == 'resultado_operativo'
        diagnostics << 'El reporte actual aún no calcula la base seleccionada por cuenta para otro resultado.' if base&.opcion == 'otro_resultado'
        diagnostics << 'La única base indirecta disponible es resultado_neto.' if base && base.opcion != 'resultado_neto'
        PoliticaFlujoEfectivo::CLASIFICABLES.each do |key|
          politica = politicas[key]
          next unless politica
          diagnostics << "Seleccione tratamiento_base y sin_cuenta_devengada para #{key}." if politica.tratamiento_base.blank? || politica.sin_cuenta_devengada.nil?
          reglas_vinculadas = configuracion.reglas_flujo_efectivo.select { |regla| regla.politica_key == key }
          if politica.tratamiento_base == 'incluido_en_resultado' && reglas_vinculadas.none? { |regla| regla.clase_ajuste == 'reclasificacion_politica' }
            diagnostics << "Vincule al menos una cuenta nominal de resultado a #{key}."
          end
          if politica.tratamiento_base == 'no_incluido_en_resultado' && reglas_vinculadas.any? { |regla| regla.clase_ajuste == 'reclasificacion_politica' }
            diagnostics << "#{key} está marcada no_incluida, pero tiene cuentas de reclasificación vinculadas."
          end
          if politica.tratamiento_base == 'no_incluido_en_resultado' && politica.confirma_sin_impacto_resultado != true
            diagnostics << "Confirme que #{key} no tiene impacto en el resultado neto ni una cuenta nominal que reclasificar."
          end
          if politica.sin_cuenta_devengada == false && reglas_vinculadas.none? { |regla| regla.clase_ajuste == 'saldo_devengado_politica' }
            diagnostics << "Vincule las cuentas reales por cobrar/pagar de #{key}, o confirme que no tiene cuenta devengada."
          end
          if politica.sin_cuenta_devengada == true && reglas_vinculadas.any? { |regla| regla.clase_ajuste == 'saldo_devengado_politica' }
            diagnostics << "#{key} confirma que no tiene cuenta devengada, pero hay cuentas vinculadas."
          end
        end
        reglas_ajuste = configuracion.reglas_flujo_efectivo.select { |regla| regla.selector_tipo == 'cuenta_contable' }
        diagnostics << 'Cada regla por cuenta requiere una clase de ajuste indirecto.' if reglas_ajuste.any? { |regla| regla.clase_ajuste.blank? }
        diagnostics << 'La política de partidas_no_monetarias excluir_del_estado no está disponible para cálculo.' if politicas['partidas_no_monetarias']&.opcion == 'excluir_del_estado'
        diagnostics << 'Las reglas de partidas no monetarias, reclasificación y saldo devengado requieren cuenta_dedicada=true.' if
          configuracion.reglas_flujo_efectivo.any? { |regla| %w[partida_no_monetaria reclasificacion_politica saldo_devengado_politica reclasificacion_no_operativa].include?(regla.clase_ajuste) && regla.cuenta_dedicada != true }
        diagnostics << 'Las reglas reclasificacion_no_operativa requieren actividad_destino inversion o financiamiento.' if
          configuracion.reglas_flujo_efectivo.any? { |regla| regla.clase_ajuste == 'reclasificacion_no_operativa' && !ReglaFlujoEfectivo::ACTIVIDADES_DESTINO.include?(regla.actividad_destino) }
      end
      reglas_evento_legacy = configuracion.reglas_flujo_efectivo.any? do |regla|
        regla.selector_tipo == 'evento' && (regla.plantilla_key.blank? || !regla.plantilla_version.to_i.positive?)
      end
      if reglas_evento_legacy
        diagnostics << 'Hay reglas de evento legacy sin versión exacta de plantilla; reasígnelas en una nueva configuración antes de usarlas en el EFE.'
      end
      diagnostics
    end

    def catalogo_opcion_politica(politica, valor)
      if politica == 'efectivo_restringido'
        return {
          'incluir_con_efectivo' => {
            value: valor,
            label: 'Incluir junto con efectivo',
            ayuda: 'Mantiene las cuentas restringidas dentro del total de efectivo y equivalentes, sin mostrar un desglose separado.',
            ejemplo: 'Ejemplo: el saldo de una cuenta restringida se suma una sola vez al efectivo inicial y final y no aparece en un subtotal aparte.'
          },
          'presentar_separado' => {
            value: valor,
            label: 'Presentar por separado',
            ayuda: 'Mantiene las cuentas restringidas dentro del total y de los flujos del EFE, y agrega un desglose informativo de saldos iniciales y finales. La marca aplica al auxiliar completo: no se puede marcar solo una parte de su saldo. El desglose es parte del total y no se suma de nuevo.',
            ejemplo: 'Ejemplo: si el efectivo total al cierre es 100 y 20 están restringidos, se informa total 100, restringido 20 y no restringido 80; los movimientos se cuentan una vez y el total del EFE sigue siendo 100. Si solo 20 de un auxiliar están restringidos, se deben separar previamente en auxiliares distintos.'
          },
          'excluir_del_efectivo' => {
            value: valor,
            label: 'Excluir del efectivo',
            ayuda: 'Esta opción aún no está soportada. Una restricción por sí sola no demuestra que el depósito deje de ser efectivo o equivalente; el reporte bloqueará la publicación mientras esta opción esté seleccionada.',
            ejemplo: 'Ejemplo: si un depósito restringido deja de estar disponible a demanda, requiere evaluar su clasificación contable; no se puede simplemente restar del EFE.'
          }
        }[valor]
      end

      return {
        value: valor,
        label: 'No mantenemos efectivo ni equivalentes en moneda extranjera',
        ayuda: 'Confirme esta opción solo si los saldos iniciales y finales de caja y bancos están en la moneda funcional. El sistema bloquea si detecta efectivo configurado en una cuenta bancaria de otra divisa; no calcula efecto cambiario separado.',
        ejemplo: 'Ejemplo: una cuenta bancaria en USD con saldo o movimientos impide publicar el EFE mientras esta opción esté seleccionada.'
      } if politica == 'moneda_extranjera' && valor == 'sin_saldos_en_moneda_extranjera'

      return {
        value: valor,
        label: 'Presentar el efecto cambiario por separado',
        ayuda: 'Reconstruye posiciones desde la apertura aprobada y exige evidencia GL y cierres bancarios FX históricos en los cortes. Sin esa evidencia bloquea el EFE.',
        ejemplo: 'Ejemplo: si el saldo pasa de 2,400 a 3,100 con entradas de 610, el efecto separado es 90; no se presenta como entrada de efectivo.'
      } if politica == 'moneda_extranjera' && valor == 'presentar_efecto_separado'

      { value: valor, label: valor.humanize }
    end

    def habilita_efe_oficial?(configuracion)
      %w[directo indirecto].include?(configuracion&.metodo) && diagnosticos_completitud(configuracion).empty?
    end

    def actividad_regla_efectiva(regla, politicas_por_key)
      return regla.actividad if regla.selector_tipo == 'cuenta_contable' || regla.politica_key.blank?

      politicas_por_key[regla.politica_key]&.opcion
    end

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
      ids = filas.uniq
      cuentas = CuentaContable.where(id: ids).order(:id).lock.index_by(&:id)
      raise ErrorOperacion, 'Una o más cuentas no existen.' unless cuentas.length == ids.length
      cuentas.each_value do |cuenta|
        raise ErrorOperacion, "La cuenta #{cuenta.codigo} está inactiva y no puede incluirse en una nueva versión." unless cuenta.estado?
      end
      cuentas
    end

    def validar_tipo_cuenta!(cuentas, ids, tipo, mensaje)
      ids.uniq.each do |id|
        cuenta = cuentas.fetch(id)
        raise ErrorOperacion, mensaje unless cuenta.tipo == tipo && !cuenta.is_control
      end
    end

    def validar_tipos_cuenta!(cuentas, ids, tipos, mensaje)
      ids.uniq.each do |id|
        cuenta = cuentas.fetch(id)
        raise ErrorOperacion, mensaje unless tipos.include?(cuenta.tipo) && !cuenta.is_control
      end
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
      politicas_por_key = configuracion.politicas_flujo_efectivo.index_by(&:politica)

      {
        id: configuracion.id,
        version: configuracion.version,
        vigente_desde: configuracion.vigente_desde.iso8601,
        motivo: configuracion.motivo,
        publicada_at: configuracion.publicada_at,
        user_creacion_id: configuracion.user_creacion_id,
        metodo: configuracion.metodo,
        completa: diagnosticos_completitud(configuracion).empty?,
        diagnosticos: diagnosticos_completitud(configuracion),
        completitud_estructural: { completa: diagnosticos_completitud(configuracion).empty?, diagnosticos: diagnosticos_completitud(configuracion) },
        cobertura_rango: { estado: 'pendiente', mensaje: 'La cobertura exacta por movimiento se consulta en GET /reportes_contables/estado_flujo_efectivo/cobertura.' },
        habilita_efe_oficial: %w[directo indirecto].include?(configuracion.metodo) && diagnosticos_completitud(configuracion).empty?,
        cuentas: configuracion.cuentas_efectivo_configuradas.map do |fila|
          {
            cuenta_contable_id: fila.cuenta_contable_id,
            cuenta_contable: serializar_cuenta(fila.cuenta_contable),
            clasificacion: fila.clasificacion,
            restringida: fila.restringida
          }
        end,
        politicas: configuracion.politicas_flujo_efectivo.map do |fila|
          {
            politica: fila.politica, opcion: fila.opcion, etiqueta: fila.etiqueta,
            tratamiento_base: fila.tratamiento_base, sin_cuenta_devengada: fila.sin_cuenta_devengada,
            confirma_sin_impacto_resultado: fila.confirma_sin_impacto_resultado,
            cuenta_contable_id: fila.cuenta_contable_id,
            cuenta_contable: fila.cuenta_contable && serializar_cuenta(fila.cuenta_contable)
          }
        end,
        reglas: configuracion.reglas_flujo_efectivo.map do |fila|
          {
            id: fila.id,
            configuracion_flujo_efectivo_id: fila.configuracion_flujo_efectivo_id,
            configuracion_version: configuracion.version,
            selector_tipo: fila.selector_tipo, fuente: fila.fuente, evento: fila.evento, rol: fila.rol,
            plantilla_key: fila.plantilla_key, plantilla_version: fila.plantilla_version,
            cuenta_contable_id: fila.cuenta_contable_id,
            cuenta_contable: fila.cuenta_contable && serializar_cuenta(fila.cuenta_contable),
            actividad: fila.actividad, actividad_efectiva: actividad_regla_efectiva(fila, politicas_por_key),
            politica_key: fila.politica_key, clase_ajuste: fila.clase_ajuste, cuenta_dedicada: fila.cuenta_dedicada,
            actividad_destino: fila.actividad_destino,
            rubro: fila.rubro, orden: fila.orden, ajuste_indirecto: fila.ajuste_indirecto
          }
        end,
        cuentas_efectivo: configuracion.cuentas_efectivo_configuradas.map do |fila|
          { cuenta_contable_id: fila.cuenta_contable_id, clasificacion: fila.clasificacion, restringida: fila.restringida }
        end,
        reglas_manuales: configuracion.reglas_flujo_efectivo.select { |fila| fila.selector_tipo == 'manual' }.map do |fila|
          { id: fila.id, actividad: fila.actividad, actividad_efectiva: actividad_regla_efectiva(fila, politicas_por_key),
            politica_key: fila.politica_key, rubro: fila.rubro, orden: fila.orden,
            configuracion_flujo_efectivo_id: fila.configuracion_flujo_efectivo_id,
            configuracion_version: configuracion.version }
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
