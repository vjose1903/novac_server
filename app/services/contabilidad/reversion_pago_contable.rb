require 'digest'
require 'json'

module Contabilidad
  class ReversionPagoContable
    class Error < StandardError; end

    def revertir!(pago_id:, fecha_efectiva:, motivo:, request_key:, actor:)
      fecha = Date.iso8601(fecha_efectiva.to_s)
      motivo = motivo.to_s.strip
      clave = request_key.to_s.strip
      raise Error, 'Indique usuario, motivo y clave de solicitud válidos.' unless actor&.persisted? &&
        motivo.present? && motivo.length <= 1000 && clave.present? && clave.length <= 200
      huella = Digest::SHA256.hexdigest([pago_id.to_s, fecha.iso8601, motivo, actor.id].to_json)

      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("reversion-pago-contable:#{clave}")
        pago = PagoFactura.lock.find(pago_id)
        existente = ::ReversionPagoContable.find_by(request_key: clave)
        if existente
          raise Error, 'La clave ya se usó con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        raise Error, 'El pago ya fue revertido o está inactivo.' unless pago.estado? && !pago.reversion_pago_contable && !pago.reversion_pago_apertura
        raise Error, 'La reversa debe tener una fecha entre el pago y hoy.' unless fecha.between?(pago.fecha_equivalente.to_date, Date.current)
        periodo = PeriodoFiscal.with_open_period_for!(fecha)
        cheque = pago.cheque&.lock!
        raise Error, 'El pago requiere un cheque activo.' unless cheque && cheque.estado == STATUS.active
        liquidacion = LiquidacionContableCheque.find_by(cheque_id: cheque.id)
        raise Error, 'Revierta primero la liquidación bancaria del cheque.' if liquidacion && !liquidacion.revertida?

        detalles = pago.pago_factura_detalles.order(:cabecera_factura_id, :id).lock.to_a
        raise Error, 'Este flujo solo revierte pagos ordinarios locales.' if detalles.empty? || pago.tiene_snapshot_cxp_fx? ||
          detalles.any? { |d| d.apertura_auxiliar_documento_id || !d.cabecera_factura || d.cabecera_factura.es_apertura_auxiliar? }
        detalles.each do |d|
          factura = d.cabecera_factura.lock!
          raise Error, 'Existen pagos posteriores o el saldo de la factura cambió; revise el historial.' unless
            d.is_ultimo? && factura.balance.to_d.round(2) == d.balance_factura.to_d.round(2) &&
            (d.balance_anterior_factura.to_d - d.deposito.to_d).round(2) == d.balance_factura.to_d.round(2)
          raise Error, 'Revise primero las notas de crédito posteriores a la factura.' if NotaCreditoCompra
            .joins(:disposicion_local).where(cabecera_factura_id: factura.id)
            .where.not(id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id)).exists?
        end
        evento = ContabilizacionAutomatica.lock.find_by!(evento_key: 'pago_suplidor_cheque',
          origen_type: 'PagoFactura', origen_id: pago.id, estado: 'procesada')
        asiento = evento.cabeza_asiento_contable&.lock!
        raise Error, 'El asiento original no está activo y validado.' unless asiento&.estado? && asiento.is_validated?
        originales = asiento.detalles_asientos_contables.order(:id).to_a
        raise Error, 'El asiento original no tiene líneas.' if originales.empty?
        if ConciliacionBancariaMatch.activos.where(detalle_asiento_contable_id: originales.map(&:id)).exists?
          raise Error, 'Revise la conciliación bancaria antes de revertir el pago.'
        end
        reverso = CabezaAsientoContable.new(usuario_creador: actor, periodo_fiscal: periodo, fecha_equivalente: fecha,
          comentario: "Reversa de pago ##{pago.id}: #{motivo}"[0, 255], tipo: AsientoContable.automatico, estado: true)
        reverso.get_sequence
        reverso.save!
        registro = ::ReversionPagoContable.create!(pago_factura: pago, contabilizacion_original: evento,
          cabeza_asiento_reverso: reverso, user: actor, fecha_efectiva: fecha, motivo: motivo,
          request_key: clave, request_fingerprint: huella)
        lineas = originales.map do |d|
          auxiliar = CuentaContable.find_by(id: d.cuenta_contable_auxiliar_id)
          raise Error, 'La cuenta histórica ya no pertenece a su control.' unless auxiliar && !auxiliar.is_control &&
            auxiliar.cuenta_control_id == d.cuenta_contable_control_id
          DetalleAsientoContable.new(cabeza_asiento_contable: reverso, cuenta_contable_auxiliar_id: d.cuenta_contable_auxiliar_id,
            cuenta_contable_control_id: d.cuenta_contable_control_id, valor_debito: d.valor_credito, valor_credito: d.valor_debito,
            cuenta_comun: d.cuenta_comun, tercero_type: d.tercero_type, tercero_id: d.tercero_id,
            entidad_type: d.entidad_type, entidad_id: d.entidad_id, forma_pago: d.forma_pago, rol_contable: d.rol_contable,
            origen_type: 'ReversionPagoContable', origen_id: registro.id,
            origen_detalle_type: d.origen_detalle_type, origen_detalle_id: d.origen_detalle_id)
        end
        lineas.each do |d|
          d.valid?
          d.otras_validaciones({})
          raise Error, d.errors.full_messages.to_sentence if d.errors.any?
        end
        balance = reverso.validate_detalles_amount(lineas)
        raise Error, balance.get_msgs.to_a.join(' ') unless balance.status_valid
        reverso.save!
        lineas.each(&:save!)
        identidad = { evento_key: 'pago_suplidor_contable_reversa', origen_type: 'ReversionPagoContable', origen_id: registro.id, revision: 1 }
        propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
          fecha: fecha, lineas: lineas.map(&:attributes))
        ContabilizacionAutomatica.create!(identidad.merge(idempotency_key: AsientosAutomaticos::IdentidadEvento.clave(**identidad),
          fingerprint: AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta), plantilla_key: evento.plantilla_key,
          plantilla_version: evento.plantilla_version, fecha: fecha, estado: 'procesada', intentos: 1,
          ultimo_intento_at: Time.current, procesado_at: Time.current, cabeza_asiento_contable: reverso))
        detalles.each do |d|
          factura = d.cabecera_factura
          saldo = { balance: d.balance_anterior_factura, pagada: false, fecha_completada: nil }
          if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
            factura.actualizar_saldo_desde_recepcion!(saldo)
          else
            factura.update!(saldo)
          end
          d.update!(is_ultimo: false)
          anterior = PagoFacturaDetalle.joins(:pago_factura).where(cabecera_factura_id: d.cabecera_factura_id,
            pago_facturas: { estado: true }).where.not(pago_factura_id: pago.id).order(created_at: :desc, id: :desc).first
          anterior&.update!(is_ultimo: true)
        end
        cheque.anular_por_reversion_contable!(actor, fecha)
        pago.marcar_revertido_contable!
        registro
      end
    rescue Date::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique, PeriodoFiscal::PeriodoCerradoError => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end
  end
end
