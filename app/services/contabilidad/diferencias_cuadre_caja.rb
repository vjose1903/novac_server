module Contabilidad
  class DiferenciasCuadreCaja
    class Error < StandardError; end

    EVENTO = 'cuadre_caja_diferencia'.freeze
    REVERSA = 'reversa_cuadre_caja_diferencia'.freeze

    def aprobar!(cuadre:, actor:)
      return unless system_has_contabilidad == true

      validar_actor!(actor)
      AdvisoryLock.acquire!("diferencia-cuadre-caja:#{cuadre.id}")
      diferencia = decimal(cuadre.difference_amount)
      return if diferencia.zero? && !cuadre.detailed?
      bloquear_fuentes!
      snapshot = validar_snapshot!(cuadre)
      return if diferencia.zero?

      fecha = cuadre.closing_date
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, fecha).to_a
      raise Error, 'Configure y publique una única plantilla vigente para diferencias de caja.' unless plantillas.one?
      plantilla = plantillas.first
      plantilla.validar_completa!
      caja_id = plantilla.lineas_plantillas_asientos_automaticos.find { |l| l.rol_contable_semantico == 'caja_sobrante' }&.cuenta_contable_id
      evidencia = verificar_origenes!(cuadre, snapshot, caja_id)
      anteriores = DiferenciaCuadreCaja.where(cuadre_caja_id: cuadre.id, clase: 'aprobacion').order(:revision).to_a
      if anteriores.any? && !DiferenciaCuadreCaja.exists?(diferencia_original_id: anteriores.last.id)
        raise Error, 'Existe una diferencia aprobada sin reversar para este cuadre.'
      end
      revision = (anteriores.last&.revision || 0) + 1
      registro = DiferenciaCuadreCaja.create!(cuadre_caja: cuadre, usuario: actor, cuenta_contable_caja_id: caja_id,
        clase: 'aprobacion', revision: revision, diferencia: diferencia, fecha_efectiva: fecha,
        evidencia: evidencia.merge(plantilla_id: plantilla.id, plantilla_version: plantilla.version,
          diferencia: diferencia.to_s('F'), total_fisico: decimal(cuadre.physical_cash_total).to_s('F')))
      propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha,
        evento_key: EVENTO, origen_type: 'DiferenciaCuadreCaja', origen_id: registro.id, revision: 1,
        importes: { sobrante_caja: [diferencia, 0].max, faltante_caja: [-diferencia, 0].max })
      AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Diferencia de cuadre de caja #{cuadre.id}")
    end

    def revertir!(cuadre:, actor:, fecha:, motivo:)
      AdvisoryLock.acquire!("diferencia-cuadre-caja:#{cuadre.id}")
      original = DiferenciaCuadreCaja.where(cuadre_caja_id: cuadre.id, clase: 'aprobacion').order(:revision).last
      return unless original
      return if DiferenciaCuadreCaja.exists?(diferencia_original_id: original.id)

      validar_actor!(actor)
      raise Error, 'Indique la fecha efectiva y el motivo de la reversa.' if fecha.blank? || motivo.to_s.strip.blank?
      fecha = Date.iso8601(fecha.to_s)
      raise Error, 'La fecha de reversa debe estar entre la aprobación y hoy.' unless fecha >= original.fecha_efectiva && fecha <= Date.current
      raise Error, 'La diferencia ya tiene una reversa registrada.' if DiferenciaCuadreCaja.exists?(diferencia_original_id: original.id)
      PeriodoFiscal.with_open_period_for!(fecha)
      evento = ContabilizacionAutomatica.find_by(evento_key: EVENTO, origen_type: 'DiferenciaCuadreCaja', origen_id: original.id)
      asiento = evento&.cabeza_asiento_contable
      unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        raise Error, 'No se pudo verificar el asiento histórico de la diferencia.'
      end
      detalles = asiento.detalles_asientos_contables.order(:id).to_a
      validar_asiento_original!(original, detalles)
      reversa = DiferenciaCuadreCaja.create!(cuadre_caja: cuadre, usuario: actor,
        cuenta_contable_caja_id: original.cuenta_contable_caja_id, diferencia_original: original,
        clase: 'reversa', revision: original.revision, diferencia: -original.diferencia,
        fecha_efectiva: fecha, motivo: motivo.to_s.strip,
        evidencia: { diferencia_original_id: original.id, asiento_original_id: asiento.id, detalle_ids: detalles.map(&:id) })
      lineas = detalles.map.with_index do |detalle, i|
        auxiliar = detalle.cuenta_contable_auxiliar
        control = detalle.cuenta_contable_control
        unless auxiliar&.estado? && !auxiliar.is_control && control&.estado? && control.is_control &&
            auxiliar.cuenta_control_id == control.id && auxiliar.tipo == control.tipo && auxiliar.origen == control.origen &&
            auxiliar.grupo_cuenta_id == control.grupo_cuenta_id
          raise Error, 'Una cuenta histórica ya no está activa o cambió su estructura.'
        end
        { orden: i + 1, cuenta_contable_auxiliar_id: auxiliar.id, cuenta_contable_control_id: control.id,
          valor_debito: detalle.valor_credito, valor_credito: detalle.valor_debito, cuenta_comun: detalle.cuenta_comun,
          tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id, entidad_type: detalle.entidad_type,
          entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago, rol_contable: detalle.rol_contable,
          origen_type: 'DiferenciaCuadreCaja', origen_id: reversa.id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id }
      end
      identidad = { evento_key: REVERSA, origen_type: 'DiferenciaCuadreCaja', origen_id: reversa.id, revision: 1 }
      total = lineas.sum { |l| decimal(l[:valor_debito]) }
      propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
        fecha: fecha, total_debito: total, total_credito: total, lineas: lineas)
      propuesta[:idempotency_key] = AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Reversa de diferencia de cuadre #{cuadre.id}: #{motivo}")
    rescue Date::Error, ArgumentError
      raise Error, 'La fecha efectiva de la reversa no es válida.'
    end

    private

    def validar_actor!(actor)
      raise Error, 'Se requiere un usuario válido para registrar la diferencia.' unless actor&.id && User.exists?(actor.id)
    end

    def decimal(value)
      BigDecimal(value.to_s.presence || '0')
    end

    # Los totales de caja son globales por día. Una escritura simultánea de
    # fuentes o del mayor invalidaría la prueba de cobertura de esa fecha.
    def bloquear_fuentes!
      ActiveRecord::Base.connection.execute(<<~SQL)
        LOCK TABLE cabecera_facturas, recibos_ingresos, metodo_de_pago, facturas_aplicadas,
          cabezas_asientos_contables, detalles_asientos_contables, contabilizaciones_automaticas
        IN SHARE ROW EXCLUSIVE MODE NOWAIT
      SQL
    rescue ActiveRecord::LockWaitTimeout, ActiveRecord::StatementInvalid => e
      raise unless e.cause.is_a?(PG::LockNotAvailable) || e.is_a?(ActiveRecord::LockWaitTimeout)
      raise Error, 'Hay movimientos concurrentes. Intente aprobar el cuadre nuevamente.'
    end

    def firma_snapshot(snapshot)
      datos = snapshot.deep_symbolize_keys
      claves = %i[invoices receipts].to_h do |grupo|
        registros = Array(datos[grupo]).map do |d|
          [d[:id].to_s, d[:payment_id].to_s, d[:forma_pago].to_s, decimal(d[:total]).to_s('F')]
        end.sort
        [grupo, registros]
      end
      claves.merge(total: decimal(datos[:system_income_total]).to_s('F'))
    end

    def validar_snapshot!(cuadre)
      raise Error, 'Solo se puede contabilizar un cuadre detallado.' unless cuadre.detailed? && cuadre.currency_code == CuadreCaja::LOCAL_CURRENCY_CODE
      actual = CuadreCajas::SystemIncomeCalculator.call(cuadre.closing_date)
      guardado = cuadre.system_income_details || {}
      unless firma_snapshot(guardado) == firma_snapshot(actual) && decimal(actual[:system_income_total]) == decimal(cuadre.system_income_total)
        raise Error, 'Los ingresos del día cambiaron desde el envío. Reabra y revise el cuadre.'
      end
      actual
    end

    def verificar_origenes!(cuadre, snapshot, caja_id)
      principal = Divisa.where(estado: true, is_principal: true).to_a
      unless principal.one? && principal.first.code.to_s.upcase == CuadreCaja::LOCAL_CURRENCY_CODE
        raise Error, 'La moneda funcional del cuadre debe ser DOP.'
      end
      if decimal(cuadre.opening_cash_fund) != 0 || decimal(cuadre.next_day_cash_fund) != 0 ||
          cuadre.movimientos.any? { |m| !decimal(m.amount).zero? } ||
          cuadre.denominaciones.any? { |d| d.currency_code != CuadreCaja::LOCAL_CURRENCY_CODE || d.divisa_id != principal.first.id }
        raise Error, 'No se puede acreditar una diferencia con fondos, otros medios o moneda extranjera sin evidencia separada.'
      end
      fisico = cuadre.denominaciones.sum { |d| decimal(d.local_currency_total) }
      esperado = decimal(snapshot[:system_income_total])
      unless fisico == decimal(cuadre.physical_cash_total) && fisico - esperado == decimal(cuadre.difference_amount)
        raise Error, 'La diferencia del cuadre no coincide con el efectivo físico y esperado.'
      end
      fuentes = []
      { invoices: ['CabeceraFactura', 'factura_venta_contado'], receipts: ['RecibosIngreso', 'recibo_ingreso'] }.each do |grupo, (tipo, evento)|
        Array(snapshot[grupo]).group_by { |d| d[:id] }.each do |id, pagos|
          clase = tipo.constantize
          documento = clase.find_by(id: id)
          moneda_local = if documento.is_a?(RecibosIngreso)
            facturas = documento.detalle_recibos.includes(:cabecera_factura).map(&:cabecera_factura)
            documento.aplicaciones_recibo_divisas.empty? && documento.tenders_recibo_divisas.empty? && facturas.any? &&
              facturas.all? { |f| f&.divisa_id == principal.first.id }
          else
            documento&.respond_to?(:divisa_id) && documento.divisa_id == principal.first.id
          end
          unless documento&.estado? && moneda_local
            raise Error, 'Un documento no tiene moneda funcional verificable.'
          end
          pagos.each do |pago|
            medio = MetodoDePago.find_by(id: pago[:payment_id], metodo_de_pago_able_type: tipo, metodo_de_pago_able_id: id)
            unless medio && medio.forma_pago == 'Efectivo' && decimal(medio.monto) == decimal(pago[:total]) && decimal(medio.monto).positive?
              raise Error, 'Solo se admiten pagos de efectivo local sin ajustes ni medios mixtos.'
            end
          end
          todos = MetodoDePago.where(metodo_de_pago_able_type: tipo, metodo_de_pago_able_id: id).to_a
          unless todos.map(&:id).sort == pagos.map { |p| p[:payment_id] }.sort &&
              todos.sum { |m| decimal(m.monto) } == decimal(documento.respond_to?(:total_factura) ? documento.total_factura : documento.total)
            raise Error, 'Los pagos del documento no cubren exactamente su total en efectivo.'
          end
          contab = ContabilizacionAutomatica.where(evento_key: evento, origen_type: tipo, origen_id: id).to_a.select(&:procesada_historicamente?)
          raise Error, 'Un documento no tiene una única contabilización histórica.' unless contab.one?
          asiento = contab.first.cabeza_asiento_contable
          unless asiento&.estado? && asiento.is_validated? && asiento.fecha_equivalente.to_date == cuadre.closing_date
            raise Error, 'Un asiento de origen no está validado en la fecha del cuadre.'
          end
          lineas = asiento.detalles_asientos_contables.where(rol_contable: 'medio_pago_efectivo').to_a
          unless lineas.any? && lineas.all? { |l| l.cuenta_contable_auxiliar_id == caja_id && l.valor_credito.nil? && decimal(l.valor_debito).positive? } &&
              lineas.sum { |l| decimal(l.valor_debito) } == pagos.sum { |p| decimal(p[:total]) }
            raise Error, 'El efectivo esperado no coincide con la cuenta y los débitos históricos del mayor.'
          end
          fuentes << { tipo: tipo, id: id, contabilizacion_id: contab.first.id, asiento_id: asiento.id,
            detalle_ids: lineas.map(&:id), importe: pagos.sum { |p| decimal(p[:total]) }.to_s('F') }
        end
      end
      ids = fuentes.flat_map { |f| f[:detalle_ids] }.sort
      raise Error, 'No hay fuentes de efectivo suficientes para verificar la diferencia.' if ids.empty? || ids.uniq != ids ||
        fuentes.sum { |f| decimal(f[:importe]) } != esperado
      gl = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: caja_id, cabezas_asientos_contables: { estado: true, is_validated: true,
          fecha_equivalente: cuadre.closing_date.beginning_of_day..cuadre.closing_date.end_of_day }).to_a
      # Una reaprobación puede coexistir con el asiento y su reversa del mismo día.
      gl_ids = gl.select { |d| !decimal(d.valor_debito).zero? || !decimal(d.valor_credito).zero? }.map(&:id).sort
      pares_ids = pares_revertidos_del_dia(cuadre)
      unless gl_ids == (ids + pares_ids).sort
        raise Error, 'Hay movimientos de caja en el mayor sin relación verificable con los ingresos del cuadre.'
      end
      { fuentes: fuentes, detalles_mayor_ids: ids, reversas_previas_detalle_ids: pares_ids,
        total_esperado: esperado.to_s('F'), fecha: cuadre.closing_date.to_s, moneda: principal.first.code }
    end

    def pares_revertidos_del_dia(cuadre)
      DiferenciaCuadreCaja.where(cuadre_caja_id: cuadre.id, clase: 'reversa', fecha_efectiva: cuadre.closing_date).flat_map do |reversa|
        original = reversa.diferencia_original
        next [] unless original && original.fecha_efectiva == cuadre.closing_date
        a = ContabilizacionAutomatica.find_by(evento_key: EVENTO, origen_type: 'DiferenciaCuadreCaja', origen_id: original.id)
        b = ContabilizacionAutomatica.find_by(evento_key: REVERSA, origen_type: 'DiferenciaCuadreCaja', origen_id: reversa.id)
        raise Error, 'La reversa anterior no tiene asientos verificables.' unless a&.procesada_historicamente? && b&.procesada_historicamente? &&
          a.cabeza_asiento_contable&.estado? && a.cabeza_asiento_contable.is_validated? &&
          b.cabeza_asiento_contable&.estado? && b.cabeza_asiento_contable.is_validated?
        x = a.cabeza_asiento_contable.detalles_asientos_contables.order(:id).to_a
        y = b.cabeza_asiento_contable.detalles_asientos_contables.order(:id).to_a
        validar_asiento_original!(original, x)
        unless x.length == y.length && x.zip(y).all? { |u, v| u.cuenta_contable_auxiliar_id == v.cuenta_contable_auxiliar_id &&
            decimal(u.valor_debito) == decimal(v.valor_credito) && decimal(u.valor_credito) == decimal(v.valor_debito) }
          raise Error, 'La reversa anterior no compensa exactamente el asiento original.'
        end
        (x + y).select { |d| d.cuenta_contable_auxiliar_id == original.cuenta_contable_caja_id }.map(&:id)
      end
    end

    def validar_asiento_original!(registro, detalles)
      caja = detalles.select { |d| d.cuenta_contable_auxiliar_id == registro.cuenta_contable_caja_id }
      importe = caja.sum { |d| decimal(d.valor_debito) - decimal(d.valor_credito) }
      unless detalles.length == 2 && caja.one? && importe == registro.diferencia &&
          detalles.all? { |d| d.origen_type == 'DiferenciaCuadreCaja' && d.origen_id == registro.id } &&
          detalles.sum { |d| decimal(d.valor_debito) } == detalles.sum { |d| decimal(d.valor_credito) }
        raise Error, 'El asiento histórico de la diferencia no coincide con la evidencia aprobada.'
      end
    end
  end
end
