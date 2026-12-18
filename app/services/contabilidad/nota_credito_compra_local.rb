require 'bigdecimal'

module Contabilidad
  class NotaCreditoCompraLocal
    class Error < StandardError; end

    EVENTO = 'nota_credito_compra_local'.freeze
    REVERSA = "#{EVENTO}_reversa".freeze

    def self.validar_origen!(factura, fecha:, nota_id: nil)
      principal = Divisa.where(estado: true, is_principal: true).to_a
      unless factura&.estado? && factura.tipo.to_s.casecmp('compra').zero? &&
          factura.condicion.to_s.casecmp('crédito').zero? && !factura.is_external? &&
          !factura.is_nota? && !factura.is_adelantada? && !factura.es_apertura_auxiliar? &&
          principal.one? && principal.first.code.to_s.upcase == 'DOP' &&
          factura.divisa_id == principal.first.id && factura.divisa_funcional_id == principal.first.id &&
          factura.divisa_codigo_snapshot.to_s.upcase == 'DOP' && factura.tasa_aplicada.to_d == 1 &&
          factura.fecha_equivalente.present? && factura.fecha_equivalente.to_date <= fecha.to_date && factura.suplidor_id.present?
        raise Error, 'Seleccione una compra local a crédito en DOP con snapshots históricos válidos.'
      end

      if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
        linea, disponible = saldo_recepcion!(factura, nota_id: nota_id)
        raise Error, 'La compra desde recepción no tiene saldo disponible para otra nota.' unless disponible.positive?
        return linea
      end

      otras = NotaCreditoCompra.no_dispuestas.where(cabecera_factura_id: factura.id)
        .where.not(id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id))
      otras = otras.where.not(id: nota_id) if nota_id
      if otras.exists? || PagoFacturaDetalle.joins(:pago_factura).where(cabecera_factura_id: factura.id,
          pago_facturas: { estado: true }).exists? || RetencionAplicadaContable.activas.exists?(cabecera_factura_id: factura.id) ||
          AplicacionAnticipoContable.where(cabecera_factura_id: factura.id)
            .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists?
        raise Error, 'Esta versión requiere una compra sin pagos, anticipos, retenciones ni otras notas activas.'
      end

      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_compra', origen_type: 'CabeceraFactura',
        origen_id: factura.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'cuenta_por_pagar')&.to_a || []
      linea = lineas.first
      total = factura.total_funcional_decimal&.to_d
      unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && lineas.one? &&
          linea.tercero_type == 'Suplidor' && linea.tercero_id == factura.suplidor_id &&
          linea.valor_debito.to_d.zero? && total&.positive? && linea.valor_credito.to_d == total &&
          factura.total_divisa_decimal.to_d == total && factura.balance.to_d.round(6) == total
        raise Error, 'La compra no conserva una CxP histórica única conciliada con su saldo completo.'
      end
      linea
    end

    def self.saldo_disponible_recepcion!(factura, nota_id: nil)
      saldo_recepcion!(factura, nota_id: nota_id).last
    end

    # Reconstruye la CxP publicada y las notas activas; las capturas pendientes
    # reservan saldo hasta que se contabilicen o se dispongan.
    def self.saldo_recepcion!(factura, nota_id: nil)
      detalles = factura.detalle_facturas.to_a
      unless RecepcionCompra.habilitada? && detalles.any? && detalles.all?(&:asignacion_recepcion_compra) &&
          !ReversionFacturaRecepcionCompra.exists?(cabecera_factura_id: factura.id)
        raise Error, 'La factura requiere asignaciones de recepción activas y completas.'
      end
      if PagoFacturaDetalle.where(cabecera_factura_id: factura.id).exists? || factura.detalle_recibos.exists? ||
          factura.metodos_de_pago.exists? || factura.facturas_aplicadas.exists? ||
          RetencionAplicadaContable.activas.exists?(cabecera_factura_id: factura.id) ||
          AplicacionAnticipoContable.where(cabecera_factura_id: factura.id)
            .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists?
        raise Error, 'La nota desde recepción requiere una compra sin pagos ni otras aplicaciones.'
      end
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_compra_desde_recepcion', origen_type: 'CabeceraFactura',
        origen_id: factura.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'cuenta_por_pagar')&.to_a || []
      linea = lineas.first
      total = factura.total_funcional_decimal.to_d
      unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && lineas.one? &&
          linea.tercero_type == 'Suplidor' && linea.tercero_id == factura.suplidor_id &&
          linea.valor_debito.to_d.zero? && total.positive? && linea.valor_credito.to_d == total &&
          factura.total_divisa_decimal.to_d == total && detalles.sum { |d| d.asignacion_recepcion_compra.valor_funcional.to_d } == total
        raise Error, 'No existe una CxP histórica de recepción única y conciliada.'
      end
      activas = AplicacionNotaCreditoCompraLocal.where(cabecera_factura_id: factura.id)
        .where.not(nota_credito_compra_id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id)).order(:id).to_a
      activas.each do |aplicacion|
        p = aplicacion.contabilizacion_automatica
        gl = aplicacion.detalle_asiento_cxp
        unless p&.procesada_historicamente? && p.evento_key == EVENTO && p.origen_type == 'NotaCreditoCompra' &&
            p.origen_id.to_s == aplicacion.nota_credito_compra_id.to_s && p.cabeza_asiento_contable&.estado? &&
            p.cabeza_asiento_contable.is_validated? && gl.cabeza_asiento_contable_id == p.cabeza_asiento_contable_id &&
            gl.rol_contable == 'cuenta_por_pagar' && gl.cuenta_contable_auxiliar_id == linea.cuenta_contable_auxiliar_id &&
            gl.tercero_type == linea.tercero_type && gl.tercero_id == linea.tercero_id &&
            gl.valor_debito.to_d == aplicacion.monto.to_d && gl.valor_credito.to_d.zero?
          raise Error, 'Una nota activa no conserva su aplicación contable histórica.'
        end
      end
      saldo = total - activas.sum(&:monto).to_d
      raise Error, 'El saldo operativo no coincide con las notas activas de recepción.' unless
        saldo >= 0 && factura.balance.to_d.round(6) == saldo

      contabilizadas = AplicacionNotaCreditoCompraLocal.select(:nota_credito_compra_id)
      pendientes = NotaCreditoCompra.no_dispuestas.where(cabecera_factura_id: factura.id)
        .where.not(id: contabilizadas).where.not(id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id))
      pendientes = pendientes.where.not(id: nota_id) if nota_id
      raise Error, 'Resuelva la captura pendiente antes de crear o contabilizar otra nota de recepción.' if pendientes.exists?
      disponible = saldo - pendientes.sum(:importe_funcional_estimado).to_d
      raise Error, 'Las capturas pendientes exceden el saldo de recepción.' if disponible.negative?

      [linea, disponible]
    end

    def procesar!(nota:, actor:)
      raise Error, 'Se requiere un usuario autorizado.' unless actor&.persisted?

      ActiveRecord::Base.transaction do
        Inventario::Ledger.lock!
        AdvisoryLock.acquire!('cxp-fx-transactions')
        nota = NotaCreditoCompra.lock.find(nota.id)
        factura = CabeceraFactura.lock.find(nota.cabecera_factura_id)
        AdvisoryLock.acquire!("cxp-fx-factura:#{factura.id}")
        existente = AplicacionNotaCreditoCompraLocal.find_by(nota_credito_compra_id: nota.id)
        if existente
          raise Error, 'La nota ya fue revertida.' if nota.revertida?
          posting = existente.contabilizacion_automatica
          raise Error, 'La aplicación histórica no conserva un asiento válido.' unless posting&.procesada_historicamente?
          next posting.cabeza_asiento_contable
        end
        raise Error, 'La nota no es una captura local pendiente.' unless nota.local_contable? && !nota.dispuesta? && nota.detalles.exists?
        origen = self.class.validar_origen!(factura, fecha: nota.fecha_equivalente, nota_id: nota.id)
        PeriodoFiscal.with_open_period_for!(nota.fecha_equivalente)
        monto = nota.importe_divisa.to_d
        saldo = factura.balance.to_d.round(6)
        if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists? &&
            monto > self.class.saldo_disponible_recepcion!(factura, nota_id: nota.id)
          raise Error, 'La nota supera el saldo disponible de la recepción.'
        end
        unless monto.positive? && monto <= saldo && nota.importe_funcional_estimado.to_d == monto &&
            nota.detalles.sum(:importe_total).to_d == monto
          raise Error, 'El importe de la nota no coincide con el desglose o supera la CxP histórica.'
        end
        plantilla = plantilla!(nota.fecha_equivalente)
        fisico = AsientosAutomaticos::NotaCreditoCompraFx.new
        wac = fisico.registrar_devoluciones!(nota, actor.id)
        diferencia = diferencia_wac!(nota, wac)
        fisico.send(:validar_roles_diferencia_wac!, plantilla, diferencia)
        cargo_no_recuperado = CargoNoRecuperadoNotaCompra.calcular!(nota, plantilla)
        importes = nota.detalles.each_with_object({}) do |detalle, valores|
          valor = wac[detalle.id]&.valor_funcional || detalle.importe_base.to_d
          valores["DetalleNotaCreditoCompra:#{detalle.id}"] = {
            valor_funcional: valor, wac_devolucion_compra: valor, total: detalle.importe_total.to_d,
            itbis: detalle.importe_itbis.to_d, descuento_valor: detalle.importe_descuento.to_d
          }
        end
        propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: nota.fecha_equivalente,
          evento_key: EVENTO, origen_type: nota.class.name, origen_id: nota.id, revision: 1,
          importes: { total: monto, cargo_no_recuperado_compra: cargo_no_recuperado,
            diferencia_wac_debito: [diferencia, 0.to_d].max, diferencia_wac_credito: [-diferencia, 0.to_d].max },
          importes_por_detalle: importes, contexto: { nota_credito_compra: nota, factura_origen: factura,
            tercero: nota.suplidor, entidad: nota.suplidor, detalles: nota.detalles.to_a })
        asiento = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Nota de crédito de compra local ##{nota.id}")
        posting = ContabilizacionAutomatica.find_by!(evento_key: EVENTO, origen_type: nota.class.name, origen_id: nota.id,
          revision: 1, estado: 'procesada')
        lineas = asiento.detalles_asientos_contables.where(rol_contable: 'cuenta_por_pagar').to_a
        linea = lineas.first
        unless lineas.one? && linea.valor_debito.to_d == monto && linea.valor_credito.to_d.zero? &&
            linea.cuenta_contable_auxiliar_id == origen.cuenta_contable_auxiliar_id &&
            linea.tercero_type == origen.tercero_type && linea.tercero_id == origen.tercero_id
          raise Error, 'El asiento no utiliza la CxP histórica exacta de la compra.'
        end
        posterior = (saldo - monto).round(6)
        AplicacionNotaCreditoCompraLocal.create!(nota_credito_compra: nota, cabecera_factura: factura,
          detalle_asiento_cxp: linea, contabilizacion_automatica: posting, usuario: actor,
          fecha_efectiva: nota.fecha_equivalente, monto: monto, saldo_anterior: saldo, saldo_posterior: posterior)
        actualizar_saldo!(factura, posterior, nota.fecha_equivalente)
        asiento
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique,
        PeriodoFiscal::PeriodoCerradoError, AsientosAutomaticos::ErrorPersistencia,
        AsientosAutomaticos::CuentaNoResueltaError, AsientosAutomaticos::AsientoDesbalanceadoError,
        PlantillasAsientosAutomaticos::ErrorOperacion => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    def revertir!(nota_id:, params:, actor:)
      p = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.deep_symbolize_keys : params.to_h.deep_symbolize_keys
      key, motivo = p[:request_key].to_s.strip, p[:motivo].to_s.strip
      fecha = Date.iso8601(p[:fecha_efectiva].to_s)
      raise Error, 'Se requiere usuario, clave y motivo válidos para revertir.' unless actor&.persisted? &&
        key.present? && key.length <= 180 && motivo.present? && motivo.length <= 1000 && fecha <= Date.current
      huella = Inventario::Idempotency.fingerprint(nota_credito_compra_id: nota_id.to_i, fecha_efectiva: fecha.iso8601,
        motivo: motivo, actor_id: actor.id)
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("nota-credito-compra-local-reversa-request:#{key}")
        previa = ReversionNotaCreditoCompra.find_by(request_key: key)
        if previa
          raise Error, 'La clave ya fue utilizada con otros datos.' unless previa.request_fingerprint == huella
          next previa
        end
        Inventario::Ledger.lock!
        AdvisoryLock.acquire!('cxp-fx-transactions')
        nota = NotaCreditoCompra.lock.find(nota_id)
        factura = CabeceraFactura.lock.find(nota.cabecera_factura_id)
        AdvisoryLock.acquire!("cxp-fx-factura:#{factura.id}")
        aplicacion = AplicacionNotaCreditoCompraLocal.find_by!(nota_credito_compra_id: nota.id)
        if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
          self.class.saldo_recepcion!(factura)
          ultima = AplicacionNotaCreditoCompraLocal.where(cabecera_factura_id: factura.id)
            .where.not(nota_credito_compra_id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id)).order(:id).last
          raise Error, 'Revierta primero las notas posteriores de esta recepción.' unless ultima == aplicacion
        end
        raise Error, 'La nota ya fue revertida o existen movimientos posteriores en la factura.' if
          nota.revertida? || factura.balance.to_d.round(6) != aplicacion.saldo_posterior || fecha < aplicacion.fecha_efectiva
        PeriodoFiscal.with_open_period_for!(fecha)
        posting = aplicacion.contabilizacion_automatica
        asiento = posting.cabeza_asiento_contable
        raise Error, 'El asiento de la aplicación no es verificable.' unless posting.evento_key == EVENTO &&
          posting.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        reverso = AsientosAutomaticos::NotaCreditoCompraFx.new.revertir!(nota: nota, fecha_efectiva: fecha,
          motivo: motivo, actor: actor, evento_key: EVENTO)
        reversa_posting = ContabilizacionAutomatica.find_by!(evento_key: REVERSA, origen_type: nota.class.name,
          origen_id: nota.id, revision: 1, estado: 'procesada')
        reversion = ReversionNotaCreditoCompra.create!(nota_credito_compra: nota, contabilizacion_automatica_original: posting,
          contabilizacion_automatica_reversa: reversa_posting, cabeza_asiento_original: asiento,
          cabeza_asiento_reverso: reverso, user: actor, fecha_efectiva: fecha, motivo: motivo,
          request_key: key, request_fingerprint: huella)
        actualizar_saldo!(factura, aplicacion.saldo_anterior, nil)
        reversion
      end
    rescue ArgumentError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique,
        PeriodoFiscal::PeriodoCerradoError, AsientosAutomaticos::ReglaIncompletaError => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    private

    def actualizar_saldo!(factura, saldo, fecha)
      factura.actualizar_saldo_nc_compra_local!(balance: saldo, pagada: saldo.zero?, fecha_completada: saldo.zero? ? fecha : nil)
    end

    def plantilla!(fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, fecha).to_a
      raise Error, 'Configure y publique una única plantilla vigente para la nota de compra local.' unless plantillas.one?
      plantillas.first.tap(&:validar_completa!)
    end

    def diferencia_wac!(nota, movimientos)
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_compra', origen_type: 'CabeceraFactura',
        origen_id: nota.cabecera_factura_id, revision: 1, estado: 'procesada')
      movimientos.sum(0.to_d) do |id, wac|
        detalle = nota.detalles.find { |d| d.id == id }
        asignacion = detalle.detalle_factura.asignacion_recepcion_compra
        lineas = if asignacion
          Array(asignacion.linea_inventario_historica)
        else
          posting&.cabeza_asiento_contable&.detalles_asientos_contables&.where(
            origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.detalle_factura_id, rol_contable: 'inventario')&.to_a || []
        end
        lineas.select! { |l| l.valor_debito.to_d.positive? && l.valor_credito.to_d.zero? }
        unless (asignacion || posting&.procesada_historicamente?) && lineas.one? && detalle.cantidad_base.to_d.positive? &&
            detalle.cantidad_base_origen_snapshot.to_d >= detalle.cantidad_base.to_d
          raise Error, 'No existe inventario histórico único para valorar la devolución.'
        end
        historico = (lineas.first.valor_debito.to_d * detalle.cantidad_base.to_d / detalle.cantidad_base_origen_snapshot.to_d).round(6)
        (wac.valor_funcional.to_d - historico).round(6)
      end.round(6)
    end
  end
end
