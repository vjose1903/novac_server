module Contabilidad
  class TransitosBancarios
    Error = ConciliacionBancaria::ErrorOperacion

    def monto_firmado(d)
      (d.valor_debito_decimal || d.valor_debito || 0).to_d - (d.valor_credito_decimal || d.valor_credito || 0).to_d
    end

    def arrastrados(con)
      ::TransitoBancario.joins(:conciliacion_bancaria)
        .where(conciliaciones_bancarias: { cuenta_contable_id: con.cuenta_contable_id, estado: 'cerrada' })
        .where('conciliaciones_bancarias.fecha_hasta < ?', con.fecha_desde)
        .where.not(detalle_asiento_contable_id: ::ConciliacionBancariaMatch.activos
          .joins(:partida_extracto_bancario).where('partidas_extractos_bancarios.fecha < ?', con.fecha_desde)
          .select(:detalle_asiento_contable_id))
    end

    def vigente?(t)
      d = t.detalle_asiento_contable
      c = d&.cabeza_asiento_contable
      return false unless c&.estado? && c.is_validated? && c.fecha_equivalente == t.fecha_snapshot &&
        c.codigo.to_s == t.codigo_snapshot && monto_firmado(d) == t.monto_snapshot
      return true unless t.divisa_id_snapshot
      e = d.evidencia_moneda_detalle_asiento
      e && !e.es_moneda_funcional_snapshot && e.divisa_id == t.divisa_id_snapshot &&
        e.divisa_codigo_snapshot == t.divisa_codigo_snapshot && e.tasa_aplicada == t.tasa_snapshot &&
        e.fecha_tasa == t.fecha_tasa_snapshot &&
        e.importe_divisa.to_d * (t.monto_snapshot.positive? ? 1 : -1) == t.monto_divisa_snapshot
    end

    def cobertura(transitos, fx: false)
      filas = transitos.sort_by(&:detalle_asiento_contable_id).map do |t|
        fila = [t.detalle_asiento_contable_id, t.monto_snapshot.to_s('F'), t.fecha_snapshot.iso8601, t.codigo_snapshot, t.tipo]
        fila += [t.divisa_id_snapshot, t.divisa_codigo_snapshot, t.monto_divisa_snapshot&.to_s('F'), t.tasa_snapshot&.to_s('F'), t.fecha_tasa_snapshot&.iso8601] if fx
        fila
      end
      { 'version' => fx ? 2 : 1, 'filas' => filas }
    end

    def listar(id:)
      con = ::ConciliacionBancaria.find(id)
      fx = con.configuracion_moneda_extranjera_id.present?
      anteriores = arrastrados(con).map { |t| serializar(t) }
      actuales = ::TransitoBancario.where(conciliacion_bancaria_id: id).map { |t| serializar(t) }
      candidatos = anteriores + actuales
      ids = candidatos.map { |t| t[:detalle_asiento_contable_id] }
      ::DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: con.cuenta_contable_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: con.fecha_desde..con.fecha_hasta })
        .where.not(id: ids).each do |d|
          evidencia = d.evidencia_moneda_detalle_asiento
          next if fx && !evidencia_fx?(con, d)
          next if !fx && evidencia&.es_moneda_funcional_snapshot == false
          next if revaluacion?(d)
          candidatos << { detalle_asiento_contable_id: d.id, fecha: d.cabeza_asiento_contable.fecha_equivalente,
            codigo: d.cabeza_asiento_contable.codigo, monto: monto_firmado(d).to_s('F'),
            tipo: nil, origen_conciliacion_id: nil, estado: 'pendiente',
            monto_divisa: fx ? (evidencia.importe_divisa.to_d * (monto_firmado(d).positive? ? 1 : -1)).to_s('F') : nil,
            divisa_id: fx ? evidencia.divisa_id : nil, divisa_codigo: fx ? evidencia.divisa_codigo_snapshot : nil,
            tasa_snapshot: fx ? evidencia.tasa_aplicada.to_s('F') : nil, fecha_tasa: fx ? evidencia.fecha_tasa : nil }
        end
      matched = ::ConciliacionBancariaMatch.activos.where(detalle_asiento_contable_id: candidatos.map { |t| t[:detalle_asiento_contable_id] }).pluck(:detalle_asiento_contable_id)
      candidatos.each { |t| t[:estado] = 'resuelto' if matched.include?(t[:detalle_asiento_contable_id]) }
      { habilitado: true, candidatos: candidatos }
    end

    def registrar!(id:, atributos:, actor:)
      raise Error, 'Usuario inactivo.' unless actor&.estado?
      tipo, motivo, clave = atributos.values_at(:tipo, :motivo, :request_key).map { |v| v.to_s.strip }
      raise Error, 'Clasificación, motivo o clave inválidos.' unless %w[cheque_pendiente deposito_transito].include?(tipo) &&
        motivo.present? && motivo.length <= 500 && clave.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
      ::ConciliacionBancaria.transaction do
        con = ::ConciliacionBancaria.lock.find(id)
        anterior = ::TransitoBancario.find_by(conciliacion_bancaria_id: id, request_key: clave)
        if anterior
          raise Error, 'La clave ya corresponde a otra clasificación.' unless anterior.detalle_asiento_contable_id.to_s == atributos[:detalle_asiento_contable_id].to_s &&
            anterior.tipo == tipo && anterior.motivo == motivo && anterior.usuario_id == actor.id
          next serializar(anterior)
        end
        raise Error, 'Solo se admite conciliación abierta.' unless con.estado == 'abierta'
        d = ::DetalleAsientoContable.lock.find(atributos[:detalle_asiento_contable_id])
        cabeza = d.cabeza_asiento_contable
        monto = monto_firmado(d)
        unless cabeza&.estado? && cabeza.is_validated? && cabeza.fecha_equivalente.between?(con.fecha_desde, con.fecha_hasta) &&
            cabeza.periodo_fiscal_id == con.periodo_fiscal_id && d.cuenta_contable_auxiliar_id == con.cuenta_contable_id &&
            d.valor_debito.nil? != d.valor_credito.nil? && (tipo == 'deposito_transito' ? monto.positive? : monto.negative?)
          raise Error, 'La línea GL no corresponde al tipo, cuenta o rango.'
        end
        fx = con.configuracion_moneda_extranjera_id.present?
        evidencia = d.evidencia_moneda_detalle_asiento
        raise Error, 'La línea no conserva evidencia FX válida.' if fx && !evidencia_fx?(con, d)
        raise Error, 'La línea no es funcional.' if !fx && evidencia&.es_moneda_funcional_snapshot == false
        raise Error, 'Una revaluación no es un tránsito.' if revaluacion?(d)
        raise Error, 'La línea ya está emparejada.' if ::ConciliacionBancariaMatch.activos.exists?(detalle_asiento_contable_id: d.id)
        serializar(::TransitoBancario.create!(conciliacion_bancaria: con, detalle_asiento_contable: d, usuario: actor,
          tipo: tipo, motivo: motivo, request_key: clave, monto_snapshot: monto, fecha_snapshot: cabeza.fecha_equivalente,
          codigo_snapshot: cabeza.codigo.to_s,
          divisa_id_snapshot: fx ? evidencia.divisa_id : nil, divisa_codigo_snapshot: fx ? evidencia.divisa_codigo_snapshot : nil,
          monto_divisa_snapshot: fx ? evidencia.importe_divisa.to_d * (monto.positive? ? 1 : -1) : nil,
          tasa_snapshot: fx ? evidencia.tasa_aplicada : nil, fecha_tasa_snapshot: fx ? evidencia.fecha_tasa : nil))
      end
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    end

    def evidencia_fx?(con, detalle)
      e = detalle.evidencia_moneda_detalle_asiento
      e && e.es_moneda_funcional_snapshot == false && e.divisa_id == con.divisa_id &&
        e.divisa_codigo_snapshot == con.divisa_codigo_snapshot && e.importe_divisa.to_d.positive? &&
        e.tasa_aplicada.to_d.positive? && e.fecha_tasa == detalle.cabeza_asiento_contable.fecha_equivalente
    end

    def revaluacion?(detalle)
      ::ContabilizacionAutomatica.exists?(cabeza_asiento_contable_id: detalle.cabeza_asiento_contable_id,
        evento_key: 'revaluacion_bancaria_fx', origen_type: 'ConciliacionBancaria', estado: 'procesada')
    end

    def serializar(t)
      { detalle_asiento_contable_id: t.detalle_asiento_contable_id, fecha: t.fecha_snapshot, codigo: t.codigo_snapshot,
        monto: t.monto_snapshot.to_s('F'), monto_divisa: t.monto_divisa_snapshot&.to_s('F'),
        divisa_id: t.divisa_id_snapshot, divisa_codigo: t.divisa_codigo_snapshot, tasa_snapshot: t.tasa_snapshot&.to_s('F'),
        fecha_tasa: t.fecha_tasa_snapshot, tipo: t.tipo, motivo: t.motivo, origen_conciliacion_id: t.conciliacion_bancaria_id,
        estado: 'pendiente' }
    end
  end
end
