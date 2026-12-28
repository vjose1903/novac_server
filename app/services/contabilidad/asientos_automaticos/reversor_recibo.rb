require 'bigdecimal'
require 'date'
require 'digest'
require 'json'

module Contabilidad
  module AsientosAutomaticos
    class ReversorRecibo
      class Error < StandardError; end

      EVENTO_KEY = 'recibo_ingreso_reversion'.freeze
      ORIGEN_TYPE = 'ReversionReciboIngreso'.freeze

      def revertir!(recibo_id:, tipo:, fecha_efectiva:, motivo:, request_key:, actor:)
        fecha = Date.iso8601(fecha_efectiva.to_s)
        motivo = motivo.to_s.strip
        request_key = request_key.to_s.strip
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        raise Error, 'El motivo es obligatorio y no puede superar 1000 caracteres.' if motivo.blank? || motivo.length > 1000
        raise Error, 'La clave idempotente de reversa es obligatoria.' if request_key.blank? || request_key.length > 200

        ReversionReciboIngreso.transaction do
          fingerprint = fingerprint_solicitud(tipo, recibo_id, fecha, motivo, request_key, actor)
          existente = ReversionReciboIngreso.lock.find_by(request_key: request_key)
          if existente
            raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
            next existente
          end

          recibo, detalle_solicitado = cargar_recibo_bloqueado!(tipo, recibo_id)
          existente = ReversionReciboIngreso.lock.find_by(request_key: request_key)
          if existente
            raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
            next existente
          end
          raise Error, 'El recibo ya está anulado.' unless recibo.estado == true
          raise Error, 'El recibo ya fue revertido contablemente.' if recibo.reversion_contable
          bloquear_liquidaciones_deposito_vinculadas!(recibo)

          evento_original = ContabilizacionAutomatica.lock.find_by(
            evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: recibo.id, estado: 'procesada'
          )
          asiento_original = evento_original&.cabeza_asiento_contable
          unless evento_original&.procesada_historicamente? && asiento_original
            raise Error, 'El recibo no tiene una contabilización original procesada que pueda revertirse.'
          end
          asiento_original.lock!
          unless asiento_original.tipo == AsientoContable.automatico && asiento_original.estado && asiento_original.is_validated
            raise Error, 'El asiento original no está activo y validado; no se puede revertir.'
          end

          detalles_recibo = recibo.detalle_recibos.includes(:cabecera_factura).order(:cabecera_factura_id, :id).to_a
          detalles_originales = asiento_original.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).to_a
          raise Error, 'El asiento original no tiene líneas para revertir.' if detalles_originales.empty?
          validar_limite_cuadre!(recibo, fecha)
          contexto_fx = contexto_fx_recibo!(recibo, detalles_recibo, detalles_originales)
          bloquear_subledger_fx!(contexto_fx, fecha) if contexto_fx

          validar_aplicaciones_y_bloquear!(recibo, detalle_solicitado)
          periodo = PeriodoFiscal.with_open_period_for!(fecha)

          cliente = Cliente.lock.find(recibo.cliente_id)
          validar_balance_facturas!(detalles_recibo)

          reversion = nil
          asiento_reverso = crear_asiento_reverso!(
            asiento_original: asiento_original,
            detalles_originales: detalles_originales,
            fecha: fecha,
            periodo: periodo,
            actor: actor,
            recibo: recibo,
            motivo: motivo
          ) do |asiento|
            reversion = ReversionReciboIngreso.create!(
              recibos_ingreso: recibo,
              contabilizacion_automatica_original: evento_original,
              cabeza_asiento_original: asiento_original,
              cabeza_asiento_reverso: asiento,
              fecha_efectiva: fecha,
              motivo: motivo,
              request_key: request_key,
              request_fingerprint: fingerprint,
              user: actor
            )
          end

          if contexto_fx
            crear_evidencia_reversa_fx!(reversion, asiento_reverso, detalles_originales)
            crear_partida_reversa_fx!(reversion, contexto_fx, asiento_reverso, fecha)
          end
          registrar_evento_reverso!(reversion, asiento_reverso, evento_original, detalles_originales, actor)
          detalles_recibo.each do |detalle|
            doc = detalle.apertura_auxiliar_documento
            next unless doc
            next if doc.divisa_id != doc.divisa_funcional_id # FX usa su subledger y reversa propios.
            original = doc.apertura_auxiliar_aplicaciones.find_by!(origen: recibo, evento: 'liquidacion')
            gl = asiento_reverso.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar',
              origen_detalle_type: 'DetalleRecibo', origen_detalle_id: detalle.id)
            doc.apertura_auxiliar_aplicaciones.create!(origen: reversion, detalle_asiento_contable: gl, evento: 'reversa',
              aplicacion_origen_id: original.id, importe_divisa: original.importe_divisa,
              importe_funcional: original.importe_funcional, fecha_operacion: fecha)
          end
          restaurar_aplicaciones!(detalles_recibo)
          deposito_total = detalles_recibo.sum { |detalle| decimal(detalle.deposito) }
          importe_cliente_restaurado = if contexto_fx&.dig(:multiple)
            contexto_fx.fetch(:aplicaciones).sum { |a| a.fetch(:aplicacion).importe_funcional_liberado }
          elsif contexto_fx
            contexto_fx.fetch(:aplicacion).importe_funcional_liberado
          else
            deposito_total
          end
          actualizar_balance_cliente!(cliente, importe_cliente_restaurado) if decimal(importe_cliente_restaurado).positive?
          recibo.update!(estado: false)

          reversion
        end
      rescue Date::Error, ArgumentError, TypeError => error
        raise Error, error.message.presence || 'La fecha de reversa no es válida.'
      rescue PeriodoFiscal::PeriodoCerradoError, ActiveRecord::RecordInvalid,
        ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
        raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
      end

      private

      def cargar_recibo_bloqueado!(tipo, id)
        case tipo.to_s
        when 'by_id'
          [bloquear_origen_tarjeta!(id), nil]
        when 'by_factura'
          detalle = DetalleRecibo.joins(:recibos_ingreso)
            .where(cabecera_factura_id: id, recibos_ingresos: { estado: true })
            .order(created_at: :desc, id: :desc).first
          raise Error, 'No existe una aplicación activa para esa factura.' unless detalle

          [bloquear_origen_tarjeta!(detalle.recibos_ingreso_id), detalle]
        else
          raise Error, 'El tipo de reversión debe ser by_id o by_factura.'
        end
      end

      def bloquear_origen_tarjeta!(id)
        LiquidacionTarjeta.bloquear_origen!('RecibosIngreso', id)
        RecibosIngreso.lock.find(id)
      rescue ArgumentError => error
        raise Error, error.message
      end

      def contexto_fx_recibo!(recibo, detalles_recibo, detalles_originales)
        aplicaciones = AplicacionReciboDivisa.includes(:partida_cuenta_cobrar_divisa, :cabecera_factura, :divisa)
          .where(recibos_ingreso_id: recibo.id).order(:id).lock.to_a
        tenders = TenderReciboDivisa.includes(:cuenta_bancaria, :cuenta_contable, :divisa, :divisa_funcional)
          .where(recibos_ingreso_id: recibo.id).order(:id).lock.to_a
        distribuciones = DistribucionTenderAplicacionDivisa.where(recibos_ingreso_id: recibo.id).order(:id).lock.to_a
        # Las partidas son inmutables. El bloqueo del auxiliar se toma después
        # del advisory de factura, en bloquear_subledger_fx!.
        partidas = PartidaCuentaCobrarDivisa.where(evento: 'cobro', origen_type: 'RecibosIngreso', origen_id: recibo.id).order(:id).to_a
        tiene_evidencia_gl_fx = detalles_originales.any? do |detalle|
          %w[recibo_fx valor_en_libros].include?(detalle.evidencia_moneda_detalle_asiento&.fuente_tasa)
        end
        return nil if aplicaciones.empty? && tenders.empty? && distribuciones.empty? && partidas.empty? && !tiene_evidencia_gl_fx

        unless detalles_recibo.one? && aplicaciones.one? && tenders.one? && distribuciones.one? && partidas.one?
          return contexto_fx_multiple!(recibo, detalles_recibo, aplicaciones, tenders, distribuciones, partidas, detalles_originales)
        end

        detalle = detalles_recibo.first
        aplicacion = aplicaciones.first
        tender = tenders.first
        distribucion = distribuciones.first
        partida = partidas.first
        unless aplicacion.detalle_recibo_id.to_s == detalle.id.to_s && aplicacion.recibos_ingreso_id.to_s == recibo.id.to_s &&
            partida.id.to_s == aplicacion.partida_cuenta_cobrar_divisa_id.to_s && partida.cabecera_factura_id.to_s == detalle.cabecera_factura_id.to_s &&
            partida.cliente_id.to_s == recibo.cliente_id.to_s && partida.divisa_id.to_s == aplicacion.divisa_id.to_s &&
            tender.divisa_id.to_s == aplicacion.divisa_id.to_s &&
            partida.origen_detalle_type == 'DetalleRecibo' && partida.origen_detalle_id.to_s == detalle.id.to_s &&
            partida.lado == 'credito' && partida.fuente_tasa == 'valor_en_libros' &&
            tender.fecha_operacion.to_date == recibo.fecha_equivalente.to_date &&
            aplicacion.fecha_operacion.to_date == recibo.fecha_equivalente.to_date &&
            decimal(detalle.deposito).round(6) == decimal(aplicacion.importe_aplicado_divisa).round(6) &&
            decimal(detalle.mora || 0).zero? && decimal(recibo.devuelta || 0).zero? &&
            decimal(recibo.total).round(6) == decimal(detalle.deposito).round(6) &&
            distribucion.tender_recibo_divisa_id.to_s == tender.id.to_s &&
            distribucion.aplicacion_recibo_divisa_id.to_s == aplicacion.id.to_s &&
            distribucion.divisa_codigo_snapshot.to_s == tender.divisa_codigo_snapshot.to_s &&
            decimal(distribucion.importe_tender_divisa).round(6) == decimal(tender.importe_divisa).round(6) &&
            decimal(distribucion.importe_aplicado_divisa).round(6) == decimal(aplicacion.importe_aplicado_divisa).round(6) &&
            decimal(aplicacion.tasa_carrying_aplicada).round(10) == decimal(partida.tasa_aplicada).round(10)
          raise Error, 'Los snapshots FX del recibo no coinciden entre sí; no se puede construir una reversa confiable.'
        end

        validar_lineas_fx_originales!(recibo, partida, tender, aplicacion, distribucion, detalles_originales)
        { factura_id: detalle.cabecera_factura_id, detalle: detalle, partida: partida, tender: tender,
          aplicacion: aplicacion, distribucion: distribucion }
      end

      def contexto_fx_multiple!(recibo, detalles_recibo, aplicaciones, tenders, distribuciones, partidas, lineas)
        raise Error, 'El recibo no conserva todas sus aplicaciones y tenders FX.' unless
          detalles_recibo.any? && tenders.any? && aplicaciones.length == detalles_recibo.length &&
          partidas.length == aplicaciones.length && distribuciones.any?
        por_detalle = aplicaciones.index_by(&:detalle_recibo_id)
        por_tender = tenders.index_by(&:id)
        raise Error, 'El recibo contiene aplicaciones duplicadas o ajenas.' unless
          por_detalle.keys.sort == detalles_recibo.map(&:id).sort && partidas.map(&:id).sort == aplicaciones.map(&:partida_cuenta_cobrar_divisa_id).sort
        contexto = detalles_recibo.map do |detalle|
          a = por_detalle.fetch(detalle.id)
          p = a.partida_cuenta_cobrar_divisa
          gl = lineas.select { |l| l.rol_contable == 'cuenta_por_cobrar' && l.origen_detalle_type == 'DetalleRecibo' && l.origen_detalle_id == detalle.id }
          valido = gl.one? && a.recibos_ingreso_id == recibo.id && a.cliente_id == recibo.cliente_id &&
            a.cabecera_factura_id == detalle.cabecera_factura_id && p.cabecera_factura_id == a.cabecera_factura_id &&
            p.cliente_id == recibo.cliente_id && p.divisa_id == a.divisa_id && p.origen_type == 'RecibosIngreso' &&
            p.origen_id == recibo.id && p.origen_detalle_type == 'DetalleRecibo' && p.origen_detalle_id == detalle.id &&
            p.detalle_asiento_contable_id == gl.first.id && p.evento == 'cobro' && p.lado == 'credito' &&
            p.fuente_tasa == 'valor_en_libros' && p.importe_divisa == a.importe_aplicado_divisa &&
            p.importe_funcional == a.importe_funcional_liberado && p.tasa_aplicada == a.tasa_carrying_aplicada &&
            decimal(detalle.deposito) == a.importe_aplicado_divisa && decimal(detalle.mora || 0).zero? &&
            decimal(gl.first.valor_credito) == p.importe_funcional && decimal(gl.first.valor_debito).zero? &&
            gl.first.evidencia_moneda_detalle_asiento&.fuente_tasa == 'valor_en_libros'
          raise Error, 'Una aplicación CxC FX no coincide con su evidencia histórica.' unless valido
          { factura_id: a.cabecera_factura_id, detalle: detalle, partida: p, aplicacion: a }
        end
        aplicaciones.each do |a|
          filas = distribuciones.select { |d| d.aplicacion_recibo_divisa_id == a.id }
          raise Error, 'La distribución FX no concilia con la aplicación.' unless filas.any? &&
            filas.all? { |d| por_tender[d.tender_recibo_divisa_id]&.divisa_id == a.divisa_id &&
              d.importe_tender_divisa == d.importe_aplicado_divisa } &&
            filas.sum(&:importe_aplicado_divisa) == a.importe_aplicado_divisa &&
            filas.sum(&:importe_funcional_liberado) == a.importe_funcional_liberado
        end
        tenders.each do |t|
          filas = distribuciones.select { |d| d.tender_recibo_divisa_id == t.id }
          banco = lineas.select { |l| l.rol_contable == 'banco_recibo_fx' && l.origen_detalle_type == 'TenderReciboDivisa' && l.origen_detalle_id == t.id }
          evidencia = banco.first&.evidencia_moneda_detalle_asiento
          raise Error, 'El tender FX no concilia con su distribución y banco históricos.' unless
            filas.any? && filas.sum(&:importe_tender_divisa) == t.importe_divisa &&
            filas.sum(&:importe_funcional_recibido) == t.importe_funcional && banco.one? &&
            banco.first.cuenta_contable_auxiliar_id == t.cuenta_contable_id &&
            banco.first.entidad_type == 'CuentaBancaria' && banco.first.entidad_id == t.cuenta_bancaria_id &&
            decimal(banco.first.valor_debito) == t.importe_funcional && decimal(banco.first.valor_credito).zero? &&
            evidencia&.fuente_tasa == 'recibo_fx' && evidencia.divisa_id == t.divisa_id &&
            evidencia.importe_divisa == t.importe_divisa && evidencia.tasa_aplicada == t.tasa_aplicada
        end
        diferencia_lineas = lineas.select { |l| %w[ganancia_realizada perdida_realizada].include?(l.rol_contable) }
        ganancias = distribuciones.sum { |d| [d.importe_funcional_recibido - d.importe_funcional_liberado, 0.to_d].max }
        perdidas = distribuciones.sum { |d| [d.importe_funcional_liberado - d.importe_funcional_recibido, 0.to_d].max }
        politica_ids = tenders.map(&:configuracion_moneda_extranjera_id).uniq
        politica = if politica_ids.one?
          PoliticaMonedaExtranjera.find_by(configuracion_moneda_extranjera_id: politica_ids.first, evento_key: 'recibo_ingreso')
        end
        raise Error, 'La política histórica FX del recibo no es única o no existe.' unless politica
        { 'ganancia_realizada' => [ganancias, :valor_credito, politica.cuenta_ganancia_realizada_id],
          'perdida_realizada' => [perdidas, :valor_debito, politica.cuenta_perdida_realizada_id] }.each do |rol, (importe, lado, cuenta)|
          candidatas = diferencia_lineas.select { |l| l.rol_contable == rol }
          valida = if importe.zero?
            candidatas.empty?
          else
            candidatas.one? && candidatas.first.cuenta_contable_auxiliar_id == cuenta &&
              decimal(candidatas.first.public_send(lado)) == importe
          end
          raise Error, 'El diferencial FX no coincide con el asiento y la política históricos.' unless valida
        end
        raise Error, 'El asiento FX contiene líneas adicionales.' unless
          lineas.length == aplicaciones.length + tenders.length + diferencia_lineas.length &&
          distribuciones.all? { |d| por_tender.key?(d.tender_recibo_divisa_id) && aplicaciones.any? { |a| a.id == d.aplicacion_recibo_divisa_id } }
        { multiple: true, aplicaciones: contexto }
      end

      def validar_lineas_fx_originales!(recibo, partida, tender, aplicacion, distribucion, detalles)
        unless recibo.fecha_equivalente.present? && partida.fecha_operacion.present? && partida.fecha_tasa.present? &&
            aplicacion.fecha_operacion.present? && tender.fecha_operacion.present? && tender.fecha_tasa.present?
          raise Error, 'Los snapshots FX del recibo no conservan todas las fechas necesarias para revertir.'
        end
        banco = detalles.select { |detalle| detalle.rol_contable.to_s == 'banco_recibo_fx' }
        cxc = detalles.select { |detalle| detalle.rol_contable.to_s == 'cuenta_por_cobrar' }
        raise Error, 'El asiento FX no tiene una línea bancaria o de CxC única para revertir.' unless banco.one? && cxc.one?
        linea_banco = banco.first
        linea_cxc = cxc.first
        evidencia_banco = linea_banco.evidencia_moneda_detalle_asiento
        evidencia_cxc = linea_cxc.evidencia_moneda_detalle_asiento
        unless evidencia_banco&.fecha_tasa.present? && evidencia_cxc&.fecha_tasa.present?
          raise Error, 'La evidencia GL original del recibo no conserva la fecha de tasa.'
        end
        unless evidencia_banco && evidencia_banco.fuente_tasa == 'recibo_fx' &&
            evidencia_banco.divisa_id.to_s == tender.divisa_id.to_s &&
            evidencia_banco.divisa_codigo_snapshot.to_s == tender.divisa_codigo_snapshot.to_s &&
            evidencia_banco.es_moneda_funcional_snapshot == false &&
            evidencia_banco.tasa_cambio_id.to_s == tender.tasa_cambio_id.to_s &&
            decimal(evidencia_banco.importe_divisa).round(6) == decimal(tender.importe_divisa).round(6) &&
            decimal(evidencia_banco.tasa_aplicada).round(10) == decimal(tender.tasa_aplicada).round(10) &&
            evidencia_banco.fecha_tasa.to_date == tender.fecha_tasa.to_date &&
            linea_banco.cuenta_contable_auxiliar_id.to_s == tender.cuenta_contable_id.to_s &&
            linea_banco.entidad_type == 'CuentaBancaria' && linea_banco.entidad_id.to_s == tender.cuenta_bancaria_id.to_s &&
            decimal(linea_banco.valor_debito).round(6) == decimal(tender.importe_funcional).round(6) &&
            decimal(linea_banco.valor_credito).zero?
          raise Error, 'La evidencia bancaria del asiento FX no coincide con el tender inmutable del recibo.'
        end

        unless evidencia_cxc && evidencia_cxc.fuente_tasa == 'valor_en_libros' &&
            evidencia_cxc.es_moneda_funcional_snapshot == false &&
            evidencia_cxc.divisa_id.to_s == partida.divisa_id.to_s &&
            evidencia_cxc.divisa_codigo_snapshot.to_s == partida.divisa_codigo_snapshot.to_s &&
            decimal(evidencia_cxc.importe_divisa).round(6) == decimal(partida.importe_divisa).round(6) &&
            decimal(evidencia_cxc.tasa_aplicada).round(10) == decimal(partida.tasa_aplicada).round(10) &&
            evidencia_cxc.fecha_tasa.to_date == partida.fecha_tasa.to_date &&
            partida.detalle_asiento_contable_id.to_s == linea_cxc.id.to_s &&
            decimal(linea_cxc.valor_credito).round(6) == decimal(partida.importe_funcional).round(6) &&
            decimal(linea_cxc.valor_debito).zero? &&
            decimal(aplicacion.importe_aplicado_divisa).round(6) == decimal(partida.importe_divisa).round(6) &&
            decimal(aplicacion.importe_funcional_liberado).round(6) == decimal(partida.importe_funcional).round(6) &&
            decimal(distribucion.importe_funcional_recibido).round(6) == decimal(tender.importe_funcional).round(6) &&
            decimal(distribucion.importe_funcional_liberado).round(6) == decimal(partida.importe_funcional).round(6)
          raise Error, 'La evidencia de CxC del asiento FX no coincide con la aplicación inmutable del recibo.'
        end

        diferencia = (decimal(tender.importe_funcional) - decimal(partida.importe_funcional)).round(6, BigDecimal::ROUND_HALF_UP)
        roles_diferencia = detalles.select { |detalle| %w[ganancia_realizada perdida_realizada].include?(detalle.rol_contable.to_s) }
        if diferencia.zero?
          raise Error, 'El asiento FX contiene una ganancia o pérdida inesperada para una diferencia cero.' if roles_diferencia.any?
        else
          rol = diferencia.positive? ? 'ganancia_realizada' : 'perdida_realizada'
          cuenta_configurada = PoliticaMonedaExtranjera.find_by(
            configuracion_moneda_extranjera_id: tender.configuracion_moneda_extranjera_id, evento_key: 'recibo_ingreso'
          )&.public_send(diferencia.positive? ? :cuenta_ganancia_realizada_id : :cuenta_perdida_realizada_id)
          linea = roles_diferencia.one? ? roles_diferencia.first : nil
          lado_esperado = diferencia.positive? ? :valor_credito : :valor_debito
          unless linea && linea.rol_contable.to_s == rol && roles_diferencia.length == 1 &&
              linea.cuenta_contable_auxiliar_id.to_s == cuenta_configurada.to_s &&
              decimal(linea.public_send(lado_esperado)).round(6) == diferencia.abs
            raise Error, 'La línea de ganancia/pérdida FX no coincide con el snapshot de la política y el diferencial recibido.'
          end
        end
        roles_esperados = ['banco_recibo_fx', 'cuenta_por_cobrar'] + (diferencia.zero? ? [] : [diferencia.positive? ? 'ganancia_realizada' : 'perdida_realizada'])
        unless detalles.length == roles_esperados.length && detalles.map { |detalle| detalle.rol_contable.to_s }.sort == roles_esperados.sort
          raise Error, 'El asiento FX contiene roles adicionales o faltantes; la reversa se bloqueó.'
        end

        raise Error, 'La configuración FX del tender no coincide con la versión registrada en la partida CxC.' unless
          tender.configuracion_moneda_extranjera_id.to_s == partida.configuracion_moneda_extranjera_id.to_s &&
          tender.configuracion_moneda_extranjera_version.to_s == partida.configuracion_moneda_extranjera_version.to_s
        raise Error, 'El recibo de la partida FX no corresponde al recibo que se va a revertir.' unless
          partida.origen_id.to_s == recibo.id.to_s && partida.fecha_operacion.to_date == recibo.fecha_equivalente.to_date
      end

      def bloquear_subledger_fx!(contexto, fecha)
        if contexto[:multiple]
          contexto.fetch(:aplicaciones).sort_by { |a| a[:factura_id] }.each do |a|
            bloquear_subledger_fx!(a, fecha)
          end
          return
        end
        factura_id = contexto.fetch(:factura_id)
        AdvisoryLock.acquire!("cxc-fx-cobro:factura:#{factura_id}")
        raise Error, 'La factura tiene una nota electrónica FX pendiente de resolución fiscal.' if
          ReservaNotaCreditoVentaFx.para_facturas?([factura_id])
        partida_origen = contexto.fetch(:partida)
        factura = CabeceraFactura.lock.find(factura_id)
        historial = NotaCreditoVentaFxHistorial.new.cargar!(factura, fecha)
        unless historial[:ultimo]&.id == partida_origen.id && historial[:ultimo].evento == 'cobro'
          raise Error, 'El cobro FX no es el último movimiento activo; revierta primero los movimientos posteriores.'
        end
      rescue NotaCreditoVentaFx::Error => error
        raise Error, error.message
      end

      def bloquear_liquidaciones_deposito_vinculadas!(recibo)
        cheques = recibo.cheques_recibidos.order(:id).pluck(:id)
        if LiquidacionDeposito.where(cheque_recibido_id: cheques)
            .where.not(id: ReversionLiquidacionDeposito.select(:liquidacion_deposito_id)).lock.exists?
          raise Error, 'Revierta primero la liquidación bancaria del cheque antes de revertir el recibo.'
        end
        tender_ids = recibo.tenders_recibo_divisas.order(:id).pluck(:id)
        return if tender_ids.empty?

        activas = LiquidacionDeposito.where(tender_recibo_divisa_id: tender_ids)
          .where.not(id: ReversionLiquidacionDeposito.select(:liquidacion_deposito_id)).lock
        if activas.exists?
          raise Error, 'Revierta primero la liquidación bancaria vinculada antes de revertir el recibo de origen.'
        end
      end

      def crear_partida_reversa_fx!(reversion, contexto, asiento, fecha)
        if contexto[:multiple]
          contexto.fetch(:aplicaciones).each { |a| crear_partida_reversa_fx!(reversion, a, asiento, fecha) }
          return
        end
        original = contexto.fetch(:partida)
        detalle_gl = asiento.detalles_asientos_contables.find do |detalle|
          detalle.rol_contable.to_s == 'cuenta_por_cobrar' &&
            detalle.origen_type == ORIGEN_TYPE && detalle.origen_id.to_s == reversion.id.to_s &&
            detalle.origen_detalle_type == 'DetalleRecibo' && detalle.origen_detalle_id.to_s == contexto.fetch(:detalle).id.to_s
        end
        raise Error, 'El asiento reverso no contiene la línea histórica única de CxC FX.' unless detalle_gl

        PartidaCuentaCobrarDivisa.create!(
          cabecera_factura_id: original.cabecera_factura_id,
          cliente_id: original.cliente_id,
          divisa_id: original.divisa_id,
          tasa_cambio_id: original.tasa_cambio_id,
          configuracion_moneda_extranjera_id: original.configuracion_moneda_extranjera_id,
          configuracion_moneda_extranjera_version: original.configuracion_moneda_extranjera_version,
          detalle_asiento_contable: detalle_gl,
          partida_origen: original,
          evento: 'reversa',
          lado: 'debito',
          fuente_tasa: 'reversa',
          divisa_codigo_snapshot: original.divisa_codigo_snapshot,
          idempotency_key: "recibo_fx_reversa:#{reversion.recibos_ingreso_id}:cxc:#{original.id}",
          origen: reversion,
          origen_detalle: contexto.fetch(:detalle),
          revision: PartidaCuentaCobrarDivisa.where(
            cabecera_factura_id: original.cabecera_factura_id, evento: 'reversa'
          ).maximum(:revision).to_i + 1,
          fecha_operacion: fecha,
          fecha_tasa: original.fecha_tasa,
          importe_divisa: original.importe_divisa,
          tasa_aplicada: original.tasa_aplicada,
          importe_funcional: original.importe_funcional
        )
      end

      def crear_evidencia_reversa_fx!(reversion, asiento, detalles_originales)
        detalles_reversos = asiento.detalles_asientos_contables.order(:id).to_a
        raise Error, 'Las líneas del asiento reverso no corresponden a las líneas originales.' unless
          detalles_reversos.length == detalles_originales.length

        detalles_originales.zip(detalles_reversos).each do |original, reverso|
          unless reverso.origen_type == ORIGEN_TYPE && reverso.origen_id.to_s == reversion.id.to_s
            raise Error, 'Una línea del asiento reverso no quedó enlazada a la reversión inmutable.'
          end
          evidencia = original.evidencia_moneda_detalle_asiento
          next unless evidencia
          unless evidencia.linea_plantilla_asiento_automatico_id.present?
            raise Error, 'La evidencia monetaria original no conserva la línea de plantilla necesaria para una reversa.'
          end

          EvidenciaMonedaDetalleAsiento.create!(
            detalle_asiento_contable: reverso,
            linea_plantilla_asiento_automatico_id: evidencia.linea_plantilla_asiento_automatico_id,
            divisa_id: evidencia.divisa_id,
            es_moneda_funcional_snapshot: evidencia.es_moneda_funcional_snapshot,
            tasa_cambio_id: evidencia.tasa_cambio_id,
            divisa_codigo_snapshot: evidencia.divisa_codigo_snapshot,
            importe_divisa: evidencia.importe_divisa,
            tasa_aplicada: evidencia.tasa_aplicada,
            fecha_tasa: evidencia.fecha_tasa,
            fuente_tasa: 'reversa',
            ajuste_redondeo_funcional: evidencia.ajuste_redondeo_funcional
          )
        end
      rescue ActiveRecord::RecordInvalid => error
        raise Error, error.record.errors.full_messages.to_sentence
      end

      def fingerprint_solicitud(tipo, identificador, fecha, motivo, request_key, actor)
        Digest::SHA256.hexdigest(JSON.generate(IdentidadEvento.canonicalizar({
          tipo: tipo.to_s,
          identificador: identificador.to_s,
          fecha_efectiva: fecha,
          motivo: motivo,
          request_key: request_key,
          actor_id: actor.id
        })))
      end

      def validar_aplicaciones_y_bloquear!(recibo, detalle_solicitado)
        detalles = recibo.detalle_recibos.order(:cabecera_factura_id, :id).to_a
        raise Error, 'El recibo no tiene facturas aplicadas.' if detalles.empty?
        factura_ids = detalles.map(&:cabecera_factura_id).compact.uniq
        raise Error, 'El recibo contiene una aplicación sin factura.' unless factura_ids.length == detalles.length

        facturas = CabeceraFactura.where(id: factura_ids).order(:id).lock.to_a.index_by(&:id)
        raise Error, 'No se encontraron todas las facturas del recibo.' unless facturas.length == factura_ids.length

        detalles.each do |detalle|
          factura = facturas.fetch(detalle.cabecera_factura_id)
          ultima_aplicacion = DetalleRecibo.joins(:recibos_ingreso)
            .where(cabecera_factura_id: factura.id, recibos_ingresos: { estado: true })
            .order(created_at: :desc, id: :desc).first
          raise Error, "El recibo ya no es la última aplicación de la factura #{factura.id}." unless ultima_aplicacion&.id == detalle.id
        end

        if detalle_solicitado && detalles.none? { |detalle| detalle.id == detalle_solicitado.id }
          raise Error, 'La aplicación solicitada ya no pertenece al último recibo de esa factura.'
        end

        detalles.each { |detalle| detalle.lock! }
        detalles
      end

      def validar_limite_cuadre!(recibo, fecha_reversion)
        fecha_recibo = recibo.fecha_equivalente&.to_date
        raise Error, 'El recibo no tiene una fecha efectiva válida.' unless fecha_recibo
        raise Error, 'La fecha de reversa no puede ser anterior al recibo.' if fecha_reversion < fecha_recibo

        ultimo_cuadre = CuadreCaja.order(:id).last
        return unless ultimo_cuadre && fecha_recibo < ultimo_cuadre.created_at.to_date

        raise Error, 'El recibo no puede anularse porque pertenece a un período de caja ya cuadrado.'
      end

      def validar_balance_facturas!(detalles)
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          balance_actual = decimal(factura.balance).round(2, BigDecimal::ROUND_HALF_UP)
          balance_despues = decimal(detalle.balance_factura).round(2, BigDecimal::ROUND_HALF_UP)
          unless balance_actual == balance_despues
            raise Error, "La factura #{factura.id} cambió después del recibo; no se puede restaurar su balance con el snapshot antiguo."
          end
          raise Error, "El estado de la factura #{factura.id} cambió después del recibo." unless (!!factura.pagada) == balance_despues.zero?
          if decimal(detalle.balance_anterior_factura) <= 0
            raise Error, "La factura #{factura.id} no tenía saldo pendiente antes de este recibo."
          end
        end
      end

      def crear_asiento_reverso!(asiento_original:, detalles_originales:, fecha:, periodo:, actor:, recibo:, motivo:)
        asiento = CabezaAsientoContable.new(
          usuario_creador_id: actor.id,
          periodo_fiscal_id: periodo.id,
          fecha_equivalente: fecha,
          comentario: "Reversa de recibo ##{recibo.id}: #{motivo}"[0, 255],
          tipo: AsientoContable.automatico,
          estado: true
        )
        asiento.get_sequence

        raise Error, asiento.errors.full_messages.join(' ') unless asiento.valid?
        asiento.save!
        reversion = yield asiento

        detalles = detalles_originales.map do |original|
          validar_cuentas_historicas!(original)
          DetalleAsientoContable.new(
            cabeza_asiento_contable_id: asiento.id,
            cuenta_contable_auxiliar_id: original.cuenta_contable_auxiliar_id,
            cuenta_contable_control_id: original.cuenta_contable_control_id,
            valor_debito: original.valor_credito,
            valor_credito: original.valor_debito,
            cuenta_comun: original.cuenta_comun,
            tercero_type: original.tercero_type,
            tercero_id: original.tercero_id,
            entidad_type: original.entidad_type,
            entidad_id: original.entidad_id,
            forma_pago: original.forma_pago,
            rol_contable: original.rol_contable,
            origen_type: ORIGEN_TYPE,
            origen_id: reversion.id,
            origen_detalle_type: original.origen_detalle_type,
            origen_detalle_id: original.origen_detalle_id
          )
        end
        detalles.each do |detalle|
          detalle.valid?
          detalle.otras_validaciones({})
          raise Error, detalle.errors.full_messages.join(' ') if detalle.errors.any?
        end
        balance = asiento.validate_detalles_amount(detalles)
        raise Error, balance.get_msgs.to_a.join(' ') unless balance.status_valid
        raise Error, asiento.errors.full_messages.join(' ') unless asiento.valid?
        asiento.save!

        detalles.each do |detalle|
          detalle.save!
        end
        asiento
      end

      def validar_cuentas_historicas!(detalle)
        auxiliar = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        control = CuentaContable.find_by(id: detalle.cuenta_contable_control_id)
        unless auxiliar && !auxiliar.is_control && control&.is_control && auxiliar.cuenta_control_id.to_s == control.id.to_s
          raise Error, 'Falta una cuenta auxiliar o control histórica del asiento original; no se puede revertir.'
        end
      end

      def registrar_evento_reverso!(reversion, asiento, evento_original, detalles_originales, actor)
        lineas = detalles_originales.map.with_index do |detalle, index|
          linea = {
            orden: index + 1,
            cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
            cuenta_contable_control_id: detalle.cuenta_contable_control_id,
            valor_debito: detalle.valor_credito,
            valor_credito: detalle.valor_debito,
            cuenta_comun: detalle.cuenta_comun,
            tercero_type: detalle.tercero_type,
            tercero_id: detalle.tercero_id,
            entidad_type: detalle.entidad_type,
            entidad_id: detalle.entidad_id,
            forma_pago: detalle.forma_pago,
            rol_contable: detalle.rol_contable,
            origen_type: 'ReversionReciboIngreso',
            origen_id: reversion.id,
            origen_detalle_type: detalle.origen_detalle_type,
            origen_detalle_id: detalle.origen_detalle_id
          }
          evidencia = detalle.evidencia_moneda_detalle_asiento
          if evidencia
            linea[:plantilla_linea_id] = evidencia.linea_plantilla_asiento_automatico_id
            linea[:evidencia_moneda] = {
              divisa_id: evidencia.divisa_id,
              es_moneda_funcional_snapshot: evidencia.es_moneda_funcional_snapshot,
              tasa_cambio_id: evidencia.tasa_cambio_id,
              divisa_codigo_snapshot: evidencia.divisa_codigo_snapshot,
              importe_divisa: evidencia.importe_divisa,
              tasa_aplicada: evidencia.tasa_aplicada,
              fecha_tasa: evidencia.fecha_tasa,
              fuente_tasa: 'reversa',
              ajuste_redondeo_funcional: evidencia.ajuste_redondeo_funcional
            }
          end
          linea
        end
        identidad = {
          evento_key: EVENTO_KEY,
          origen_type: ORIGEN_TYPE,
          origen_id: reversion.id,
          revision: 1
        }
        propuesta = identidad.merge(
          plantilla_key: evento_original.plantilla_key,
          plantilla_version: evento_original.plantilla_version,
          fecha: reversion.fecha_efectiva,
          total_debito: lineas.sum { |linea| decimal(linea[:valor_debito]) },
          total_credito: lineas.sum { |linea| decimal(linea[:valor_credito]) },
          lineas: lineas
        )
        propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)

        evento = ContabilizacionAutomatica.create!(
          idempotency_key: propuesta[:idempotency_key],
          evento_key: EVENTO_KEY,
          origen_type: ORIGEN_TYPE,
          origen_id: reversion.id,
          revision: 1,
          fingerprint: propuesta[:fingerprint],
          plantilla_key: evento_original.plantilla_key,
          plantilla_version: evento_original.plantilla_version,
          fecha: reversion.fecha_efectiva,
          estado: 'procesada',
          intentos: 1,
          ultimo_intento_at: Time.current,
          procesado_at: Time.current,
          cabeza_asiento_contable: asiento
        )
        evento
      end

      def restaurar_aplicaciones!(detalles)
        detalles.each do |detalle|
          factura = detalle.cabecera_factura
          atributos = {
            balance: detalle.balance_anterior_factura,
            pagada: false,
            fecha_completada: nil
          }
          if factura.es_apertura_auxiliar?
            factura.actualizar_saldo_apertura_auxiliar!(atributos)
          else
            factura.update!(atributos)
          end
          detalle.update!(is_ultimo: false)
          anterior = DetalleRecibo.joins(:recibos_ingreso)
            .where(cabecera_factura_id: factura.id, recibos_ingresos: { estado: true })
            .where.not(id: detalle.id)
            .order(created_at: :desc, id: :desc).first
          anterior&.update!(is_ultimo: true)
        end
      end

      def actualizar_balance_cliente!(cliente, deposito)
        resultado = Cliente.calculate_balance_cliente(cliente.id, deposito.to_f, '+')
        raise Error, resultado.get_msgs.to_a.join(' ') unless resultado.status_valid
      end

      def decimal(value)
        BigDecimal(value.to_s)
      rescue ArgumentError, TypeError
        BigDecimal('0')
      end
    end
  end
end
