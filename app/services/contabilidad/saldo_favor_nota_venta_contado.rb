require 'digest'

module Contabilidad
  class SaldoFavorNotaVentaContado
    class Error < StandardError; end

    def self.aplica?(nota)
      nota.facturas_aplicadas.joins(:cabecera_factura).where(cabecera_facturas: { condicion: 'Contado' }).exists?
    end

    def validar!(nota)
      aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura).to_a
      factura = aplicaciones.first&.cabecera_factura
      unless aplicaciones.one? && factura && nota.cliente_id && factura.cliente_id == nota.cliente_id &&
          factura.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('Contado').zero? &&
          !factura.is_external? && !factura.is_adelantada? && !factura.is_nota && factura.pre_factura.blank? &&
          factura.divisa&.is_principal? && factura.divisa.estado? &&
          nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i && nota.serie != SerieFactura.electronica &&
          factura.fecha_equivalente.to_date <= nota.fecha_equivalente.to_date
        raise Error, 'El saldo a favor requiere una sola venta de contado local en moneda funcional y una nota no electrónica.'
      end
      registro = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_contado', origen_type: 'CabeceraFactura',
        origen_id: factura.id, revision: 1, estado: 'procesada')
      asiento = registro&.cabeza_asiento_contable
      medios = asiento&.detalles_asientos_contables&.where('rol_contable LIKE ?', 'medio_pago_%')&.to_a || []
      unless registro&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && medios.any? &&
          medios.all? { |m| m.valor_debito.to_d.positive? && m.valor_credito.nil? } &&
          medios.sum { |m| m.valor_debito.to_d } == factura.total_factura.to_d
        raise Error, 'La venta de contado no conserva un asiento y medios de pago históricos conciliados.'
      end
      factura
    end

    def registrar!(nota, asiento)
      detalle = asiento.detalles_asientos_contables.where(rol_contable: 'saldo_favor_cliente').to_a
      raise Error, 'El asiento de la nota no conserva un único saldo a favor.' unless detalle.one?
      linea = detalle.first
      monto = nota.total.to_d.abs
      unless linea.valor_credito.to_d == monto && linea.valor_debito.nil? &&
          linea.tercero_type == 'Cliente' && linea.tercero_id == nota.cliente_id
        raise Error, 'El saldo a favor no concilia con el asiento de la nota.'
      end
      factura = validar!(nota)
      AnticipoContable.create!(tipo: 'cliente', tercero: nota.cliente, divisa: factura.divisa,
        codigo_divisa: factura.divisa.code, cuenta_contable_anticipo_id: linea.cuenta_contable_auxiliar_id,
        nota_credito: nota, usuario_id: nota.user_id, fecha_efectiva: nota.fecha_equivalente.to_date,
        monto: monto, evidencia: "Saldo a favor por nota de crédito ##{nota.id}",
        request_key: "nota_credito_venta_contado:#{nota.id}",
        request_fingerprint: Digest::SHA256.hexdigest([nota.id, asiento.id, monto.to_s('F')].join(':')))
    end

    def validar_reversa!(nota, fecha)
      saldo = AnticipoContable.lock.find_by!(nota_credito_id: nota.id)
      if saldo.reversiones.exists?(revierte_origen: true) || saldo.saldo(fecha) != saldo.monto ||
          saldo.aplicaciones.where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil)
            .select(:aplicacion_anticipo_contable_id)).exists? || saldo.devoluciones.exists? ||
          fecha < saldo.fecha_efectiva || saldo.reversiones.where('fecha_efectiva > ?', fecha).exists?
        raise Error, 'Revierta primero las aplicaciones del saldo a favor y use una fecha posterior a sus movimientos.'
      end
      saldo
    end

    def registrar_reversa!(saldo, fecha, actor, motivo)
      ReversionAnticipoContable.create!(anticipo_contable: saldo, revierte_origen: true, usuario: actor,
        fecha_efectiva: fecha.to_date, motivo: motivo, evidencia: "Anulación de nota ##{saldo.nota_credito_id}",
        request_key: "nota_credito_venta_contado_reversion:#{saldo.nota_credito_id}",
        request_fingerprint: Digest::SHA256.hexdigest([saldo.id, fecha.to_date, actor.id, motivo].join(':')))
    end
  end
end
