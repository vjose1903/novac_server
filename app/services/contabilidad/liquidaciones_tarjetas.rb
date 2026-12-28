require 'digest'
require 'json'

module Contabilidad
  class LiquidacionesTarjetas
    class Error < StandardError; end
    EVENTO = 'liquidacion_tarjeta'.freeze
    REVERSA = 'reversa_liquidacion_tarjeta'.freeze
    ORIGENES = { 'CabeceraFactura' => 'factura_venta_contado', 'RecibosIngreso' => 'recibo_ingreso' }.freeze

    def origenes(tipo:, search:, page:, per_page:)
      raise Error, 'Tipo de origen inválido.' unless ORIGENES.key?(tipo)
      clase = tipo.constantize
      ids_activos = LiquidacionTarjeta.activas.select(:detalle_asiento_origen_id)
      relacion = ContabilizacionAutomatica.where(evento_key: ORIGENES.fetch(tipo), origen_type: tipo, estado: 'procesada')
        .joins(cabeza_asiento_contable: :detalles_asientos_contables)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true },
          detalles_asientos_contables: { rol_contable: 'medio_pago_tarjeta' })
        .where.not(detalles_asientos_contables: { id: ids_activos })
      if search.present?
        campo = tipo == 'CabeceraFactura' ? 'numero_factura' : 'numero_recibo'
        ids = clase.where("CAST(#{campo} AS text) ILIKE ?", "%#{clase.sanitize_sql_like(search.to_s.strip)}%").select(:id)
        relacion = relacion.where(origen_id: ids)
      end
      relacion = relacion.distinct.order(id: :desc)
      total = relacion.count
      page = [page.to_i, 1].max
      per_page = per_page.to_i.clamp(1, 100)
      items = relacion.offset((page - 1) * per_page).limit(per_page).filter_map do |evento|
        begin
          origen, detalle, bruto, divisa = validar_origen!(tipo, evento.origen_id, bloquear: false)
          { origen_type: tipo, origen_id: origen.id, numero: numero(origen), fecha: origen.fecha_equivalente.to_date,
            bruto: bruto.to_s('F'), divisa: divisa.code, detalle_asiento_origen_id: detalle.id }
        rescue Error
          nil
        end
      end
      { items: items, total_registros: total, total_paginas: (total.to_f / per_page).ceil }
    end

    def crear!(params, actor:)
      p = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.with_indifferent_access : params.with_indifferent_access
      validar_actor!(actor)
      tipo = p[:origen_type].to_s
      id = Integer(p[:origen_id])
      fecha = Date.iso8601(p[:fecha_efectiva].to_s)
      bruto, comision, neto = %i[bruto comision neto].map { |k| importe!(p[k]) }
      raise Error, 'Bruto, comisión y neto deben cuadrar exactamente.' unless bruto.positive? && neto.positive? && comision >= 0 && bruto == neto + comision
      evidencia = texto!(p[:evidencia], 'evidencia bancaria')
      clave = texto!(p[:request_key], 'clave de solicitud', max: 200)
      banco_id = Integer(p[:cuenta_bancaria_id])
      huella = Digest::SHA256.hexdigest([actor.id, tipo, id, fecha.iso8601, bruto.to_s('F'), comision.to_s('F'), neto.to_s('F'), banco_id, evidencia].to_json)
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("liquidacion-tarjeta-request:#{clave}")
        existente = LiquidacionTarjeta.find_by(request_key: clave)
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        raise Error, 'Tipo de origen inválido.' unless ORIGENES.key?(tipo)
        origen, detalle, esperado, divisa = validar_origen!(tipo, id, bloquear: true)
        raise Error, 'El origen ya tiene una liquidación activa.' if LiquidacionTarjeta.activas.exists?(detalle_asiento_origen_id: detalle.id)
        raise Error, 'El bruto no coincide con la línea de tarjeta histórica.' unless bruto == esperado
        raise Error, 'La fecha debe estar entre el origen y hoy.' unless fecha.between?(origen.fecha_equivalente.to_date, Date.current)
        PeriodoFiscal.with_open_period_for!(fecha)
        AdvisoryLock.acquire!('cuenta-bancaria-mapping')
        banco = CuentaBancaria.lock.find_by(id: banco_id)
        validar_banco!(banco, divisa, detalle.cuenta_contable_auxiliar_id)
        plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, fecha).lock.to_a
        raise Error, 'Configure una plantilla de liquidación vigente.' unless plantillas.one?
        plantilla = plantillas.first
        plantilla.validar_completa!
        linea_comision = plantilla.lineas_plantillas_asientos_automaticos.find { |l| l.rol_contable_semantico == 'comision_liquidacion_tarjeta' }
        comision_id = comision.positive? ? linea_comision&.cuenta_contable_id : nil
        raise Error, 'Configure la cuenta de comisión.' if comision.positive? && !comision_id
        revision = (LiquidacionTarjeta.where(detalle_asiento_origen_id: detalle.id).maximum(:revision) || 0) + 1
        liquidacion = LiquidacionTarjeta.create!(origen: origen, detalle_asiento_origen: detalle, cuenta_bancaria: banco,
          cuenta_contable_puente_id: detalle.cuenta_contable_auxiliar_id, cuenta_contable_banco_id: banco.cuenta_contable_id,
          cuenta_contable_comision_id: comision_id, divisa: divisa, usuario: actor, revision: revision,
          fecha_efectiva: fecha, bruto: bruto, comision: comision, neto: neto, evidencia: evidencia,
          request_key: clave, request_fingerprint: huella)
        propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha, evento_key: EVENTO,
          origen_type: 'LiquidacionTarjeta', origen_id: liquidacion.id, revision: 1,
          importes: { bruto_tarjeta: bruto, comision_tarjeta: comision, neto_tarjeta: neto },
          contexto: { liquidacion_tarjeta: liquidacion, cuenta_bancaria: banco, origen_detalle: detalle })
        AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Liquidación tarjeta #{tipo} ##{id}")
        liquidacion
      end
    rescue ArgumentError, Date::Error, TypeError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound,
        PeriodoFiscal::PeriodoCerradoError, AsientosAutomaticos::ReglaIncompletaError, AsientosAutomaticos::CuentaNoResueltaError,
        AsientosAutomaticos::ErrorPersistencia, AsientosAutomaticos::AsientoDesbalanceadoError => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    def revertir!(liquidacion_id:, params:, actor:)
      validar_actor!(actor)
      p = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.with_indifferent_access : params.with_indifferent_access
      fecha = Date.iso8601(p[:fecha_efectiva].to_s)
      motivo = texto!(p[:motivo], 'motivo', max: 1000)
      evidencia = texto!(p[:evidencia], 'evidencia de reversa')
      clave = texto!(p[:request_key], 'clave de solicitud', max: 200)
      huella = Digest::SHA256.hexdigest([liquidacion_id.to_s, actor.id, fecha.iso8601, motivo, evidencia].to_json)
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("reversion-liquidacion-tarjeta:#{clave}")
        existente = ReversionLiquidacionTarjeta.find_by(request_key: clave)
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        liquidacion = LiquidacionTarjeta.lock.find(liquidacion_id)
        liquidacion.origen_type.constantize.lock.find(liquidacion.origen_id)
        raise Error, 'La liquidación ya fue revertida.' if liquidacion.reversion
        raise Error, 'Fecha de reversa fuera del intervalo permitido.' unless fecha.between?(liquidacion.fecha_efectiva, Date.current)
        PeriodoFiscal.with_open_period_for!(fecha)
        evento = ContabilizacionAutomatica.lock.find_by!(evento_key: EVENTO, origen_type: 'LiquidacionTarjeta', origen_id: liquidacion.id, estado: 'procesada')
        asiento = evento.cabeza_asiento_contable&.lock!
        raise Error, 'El asiento histórico no está activo y validado.' unless evento.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        originales = asiento.detalles_asientos_contables.order(:id).to_a
        verificar_asiento!(liquidacion, originales)
        if ConciliacionBancariaMatch.activos.where(detalle_asiento_contable_id: originales.map(&:id)).exists?
          raise Error, 'Reabra la conciliación bancaria antes de revertir.'
        end
        reversion = ReversionLiquidacionTarjeta.create!(liquidacion_tarjeta: liquidacion, usuario: actor,
          fecha_efectiva: fecha, motivo: motivo, evidencia: evidencia, request_key: clave, request_fingerprint: huella)
        lineas = originales.map.with_index do |d, i|
          cuenta = d.cuenta_contable_auxiliar
          control = d.cuenta_contable_control
          unless cuenta&.estado? && !cuenta.is_control && control&.estado? && control.is_control && cuenta.cuenta_control_id == control.id &&
              cuenta.tipo == control.tipo && cuenta.origen == control.origen && cuenta.grupo_cuenta_id == control.grupo_cuenta_id
            raise Error, 'Una cuenta histórica está inactiva o cambió de estructura.'
          end
          { orden: i + 1, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
            valor_debito: d.valor_credito, valor_credito: d.valor_debito, cuenta_comun: d.cuenta_comun,
            rol_contable: d.rol_contable, tercero_type: d.tercero_type, tercero_id: d.tercero_id,
            entidad_type: d.entidad_type, entidad_id: d.entidad_id, forma_pago: d.forma_pago,
            origen_type: 'ReversionLiquidacionTarjeta', origen_id: reversion.id,
            origen_detalle_type: d.origen_detalle_type, origen_detalle_id: d.origen_detalle_id }
        end
        identidad = { evento_key: REVERSA, origen_type: 'ReversionLiquidacionTarjeta', origen_id: reversion.id, revision: 1 }
        propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
          fecha: fecha, lineas: lineas, total_debito: liquidacion.bruto, total_credito: liquidacion.bruto)
        propuesta[:idempotency_key] = AsientosAutomaticos::IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
        AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reversa liquidación tarjeta ##{liquidacion.id}: #{motivo}"[0, 255])
        reversion
      end
    rescue ArgumentError, Date::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, PeriodoFiscal::PeriodoCerradoError,
        AsientosAutomaticos::ErrorPersistencia, AsientosAutomaticos::AsientoDesbalanceadoError => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    private

    def validar_origen!(tipo, id, bloquear:)
      raise Error, 'Tipo de origen inválido.' unless ORIGENES.key?(tipo)
      scope = tipo.constantize.all
      scope = scope.lock if bloquear
      origen = scope.find_by(id: id)
      raise Error, 'El origen no existe o está inactivo.' unless origen&.estado?
      if tipo == 'CabeceraFactura'
        raise Error, 'Solo se admiten ventas de contado normales.' unless origen.tipo.to_s.downcase == 'venta' &&
          origen.condicion.to_s.downcase == 'contado' && !origen.is_external? && !origen.is_adelantada?
        tipos_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
        notas = FacturaAplicada.joins(:nota).where(cabecera_factura_id: origen.id, notas: { tipo_factura_id: tipos_credito })
        pendientes = Inventario::IdempotencyRequest.where(entity_type: 'nota', action: 'create')
          .where("response_payload->>'state' IN (?)", %w[prepared submitted retrying accepted_pending_apply uncertain]).select(:record_id)
        raise Error, 'La venta tiene una nota de crédito activa o pendiente.' if
          notas.where('notas.estado = TRUE OR notas.id IN (?)', pendientes).exists?
        divisa = origen.divisa
        total = importe!(origen.total_factura)
      else
        raise Error, 'El recibo fue revertido o usa moneda extranjera.' if origen.reversion_contable ||
          origen.aplicaciones_recibo_divisas.exists? || origen.tenders_recibo_divisas.exists?
        facturas = origen.detalle_recibos.includes(:cabecera_factura).map(&:cabecera_factura)
        divisa = facturas.first&.divisa
        raise Error, 'El recibo no tiene facturas en una misma moneda funcional.' if facturas.empty? || facturas.any? { |f| f&.divisa_id != divisa&.id }
        total = importe!(origen.total)
      end
      raise Error, 'El origen debe estar en moneda funcional.' unless divisa&.estado? && divisa.is_principal?
      pagos = MetodoDePago.where(metodo_de_pago_able_type: tipo, metodo_de_pago_able_id: id).to_a
      tarjeta = pagos.select { |p| p.forma_pago == 'Tarjeta' }
      bruto_tarjeta = if tipo == 'CabeceraFactura' &&
          ::ReconocimientoVentaElectronica.joins(:configuracion_reconocimiento_electronico)
            .where(cabecera_factura_id: id, estado: 'aplicado', configuraciones_reconocimiento_electronico: { alcance: 'contado_efectivo_tarjeta_local' }).exists?
        raise Error, 'Los pagos mixtos no conservan sus importes históricos.' unless
          Contabilidad::ReconocimientoVentaElectronica.contado_efectivo_tarjeta_local?(pagos, total: total)
        importe!(tarjeta.first.monto)
      else
        raise Error, 'Se requiere un único pago con tarjeta por el total.' unless pagos.one? && tarjeta.one? && importe!(tarjeta.first.monto) == total
        total
      end
      evento = ContabilizacionAutomatica.find_by(evento_key: ORIGENES.fetch(tipo), origen_type: tipo, origen_id: id, revision: 1, estado: 'procesada')
      asiento = evento&.cabeza_asiento_contable
      raise Error, 'El asiento de origen no está validado.' unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      lineas = asiento.detalles_asientos_contables.where(rol_contable: 'medio_pago_tarjeta').to_a
      raise Error, 'El origen no conserva una línea de tarjeta única.' unless lineas.one?
      d = lineas.first
      c = d.cuenta_contable_auxiliar
      control = d.cuenta_contable_control
      unless d.valor_credito.nil? && importe!(d.valor_debito) == bruto_tarjeta && c&.estado? && !c.is_control && c.tipo == 'R' && c.origen == 'D' &&
          c.grupo_cuenta&.estado? && c.grupo_cuenta.grupo.to_i == 1 && control&.estado? && control.is_control &&
          c.cuenta_control_id == control.id && c.grupo_cuenta_id == control.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([c.id])
        raise Error, 'La cuenta transitoria histórica de tarjeta no es válida.'
      end
      [origen, d, bruto_tarjeta, divisa]
    end

    def validar_banco!(banco, divisa, puente_id)
      cuenta = banco&.cuenta_contable
      control = cuenta&.cuenta_control
      unless banco&.estado? && banco.divisa_id == divisa.id && cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' &&
          cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id && cuenta.grupo_cuenta&.estado? && cuenta.id != puente_id
        raise Error, 'El banco debe tener una cuenta de activo distinta del puente y usar moneda funcional.'
      end
    end

    def verificar_asiento!(l, lineas)
      por_rol = lineas.group_by(&:rol_contable)
      banco = por_rol['banco_liquidacion_tarjeta']&.first
      puente = por_rol['cuenta_tarjeta_origen']&.first
      comision = por_rol['comision_liquidacion_tarjeta']&.first
      unless lineas.length == (l.comision.positive? ? 3 : 2) && por_rol.values.all?(&:one?) && banco && puente &&
          banco.cuenta_contable_auxiliar_id == l.cuenta_contable_banco_id && banco.valor_credito.nil? && banco.valor_debito.to_d == l.neto &&
          puente.cuenta_contable_auxiliar_id == l.cuenta_contable_puente_id && puente.valor_debito.nil? && puente.valor_credito.to_d == l.bruto &&
          (!l.comision.positive? || (comision && comision.cuenta_contable_auxiliar_id == l.cuenta_contable_comision_id &&
            comision.valor_credito.nil? && comision.valor_debito.to_d == l.comision))
        raise Error, 'El asiento no coincide con el snapshot de liquidación.'
      end
    end

    def numero(origen)
      origen.is_a?(CabeceraFactura) ? origen.numero_factura : origen.numero_recibo
    end

    def validar_actor!(actor)
      raise Error, 'Debe iniciar sesión.' unless actor&.persisted?
    end

    def texto!(value, nombre, max: 1000)
      text = value.to_s.strip
      raise Error, "Indique #{nombre} válido." if text.blank? || text.length > max
      text
    end

    def importe!(value)
      n = BigDecimal(value.to_s)
      raise Error, 'Importe inválido; use como máximo dos decimales.' unless n.finite? && n == n.round(2)
      n
    rescue ArgumentError, TypeError
      raise Error, 'Importe inválido.'
    end
  end
end
