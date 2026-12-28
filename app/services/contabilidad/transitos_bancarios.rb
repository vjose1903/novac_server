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
      c&.estado? && c.is_validated? && c.fecha_equivalente == t.fecha_snapshot && c.codigo.to_s == t.codigo_snapshot &&
        monto_firmado(d) == t.monto_snapshot
    end

    def cobertura(transitos)
      filas = transitos.sort_by(&:detalle_asiento_contable_id).map do |t|
        [t.detalle_asiento_contable_id, t.monto_snapshot.to_s('F'), t.fecha_snapshot.iso8601, t.codigo_snapshot, t.tipo]
      end
      { 'version' => 1, 'filas' => filas }
    end

    def listar(id:)
      con = ::ConciliacionBancaria.find(id)
      return { habilitado: false, candidatos: [] } if con.configuracion_moneda_extranjera_id
      anteriores = arrastrados(con).map { |t| serializar(t) }
      actuales = ::TransitoBancario.where(conciliacion_bancaria_id: id).map { |t| serializar(t) }
      candidatos = anteriores + actuales
      ids = candidatos.map { |t| t[:detalle_asiento_contable_id] }
      ::DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: con.cuenta_contable_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, fecha_equivalente: con.fecha_desde..con.fecha_hasta })
        .where.not(id: ids).each do |d|
          candidatos << { detalle_asiento_contable_id: d.id, fecha: d.cabeza_asiento_contable.fecha_equivalente,
            codigo: d.cabeza_asiento_contable.codigo, monto: monto_firmado(d).to_s('F'),
            tipo: nil, origen_conciliacion_id: nil, estado: 'pendiente' }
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
        raise Error, 'Solo se admite conciliación local abierta.' unless con.estado == 'abierta' && con.configuracion_moneda_extranjera_id.nil?
        d = ::DetalleAsientoContable.lock.find(atributos[:detalle_asiento_contable_id])
        cabeza = d.cabeza_asiento_contable
        monto = monto_firmado(d)
        unless cabeza&.estado? && cabeza.is_validated? && cabeza.fecha_equivalente.between?(con.fecha_desde, con.fecha_hasta) &&
            cabeza.periodo_fiscal_id == con.periodo_fiscal_id && d.cuenta_contable_auxiliar_id == con.cuenta_contable_id &&
            d.valor_debito.nil? != d.valor_credito.nil? && (tipo == 'deposito_transito' ? monto.positive? : monto.negative?)
          raise Error, 'La línea GL no corresponde al tipo, cuenta o rango.'
        end
        raise Error, 'La línea ya está emparejada.' if ::ConciliacionBancariaMatch.activos.exists?(detalle_asiento_contable_id: d.id)
        serializar(::TransitoBancario.create!(conciliacion_bancaria: con, detalle_asiento_contable: d, usuario: actor,
          tipo: tipo, motivo: motivo, request_key: clave, monto_snapshot: monto, fecha_snapshot: cabeza.fecha_equivalente,
          codigo_snapshot: cabeza.codigo.to_s))
      end
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    end

    def serializar(t)
      { detalle_asiento_contable_id: t.detalle_asiento_contable_id, fecha: t.fecha_snapshot, codigo: t.codigo_snapshot,
        monto: t.monto_snapshot.to_s('F'), tipo: t.tipo, motivo: t.motivo, origen_conciliacion_id: t.conciliacion_bancaria_id,
        estado: 'pendiente' }
    end
  end
end
