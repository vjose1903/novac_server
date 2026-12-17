require 'bigdecimal'
require 'digest'
require 'json'
require 'date'

module Contabilidad
  class PagoSuplidorFx
    EVENTO = 'pago_suplidor_fx'.freeze
    EVENTO_REVERSA = 'pago_suplidor_fx_reversa'.freeze
    LOCK_PREFIX = 'cxp-fx-factura'.freeze
    LOCK_GLOBAL = 'cxp-fx-transactions'.freeze

    def self.crear(params)
      new(params).crear
    end

    def self.revertir(pago_id:, params:)
      new(params).revertir(pago_id)
    end

    def initialize(params)
      @params = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.with_indifferent_access : params.with_indifferent_access
      # Accept the nested body used by early clients, while the canonical API
      # sends reversal fields at the top level. Preserve Rails' route `id`.
      if @params[:reversion].respond_to?(:to_h)
        @params = @params.merge(@params[:reversion].to_h.with_indifferent_access)
      end
      @response = Response.new
    end

    def crear
      FeatureGateMonedaExtranjera.asegurar_pago_suplidor_fx_habilitado!
      validar_identidad_request!
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("pago-suplidor-fx:#{@params[:idempotency_key]}")
        @fecha = Date.iso8601(@params[:fecha_equivalente].to_s)
        existente = PagoFactura.lock.find_by(idempotency_key: @params[:idempotency_key])
        if existente
          tender_existente = existente.tenders_pago_factura_divisas.first
          raise Error, 'El pago existente no conserva el snapshot necesario para validar idempotencia.' unless tender_existente
          fingerprint = fingerprint_request(
            tasa_efectiva: tender_existente.tasa_aplicada,
            tasa_cambio_id_efectiva: tender_existente.tasa_cambio_id
          )
          raise AsientosAutomaticos::ConflictoIdempotenciaError, 'La clave de idempotencia ya se usó con datos diferentes.' unless
            existente.request_fingerprint == fingerprint
          @pago = existente
          next
        end

        PeriodoFiscal.with_open_period_for!(@fecha)
        @actor = User.find(get_current_user[:id])
        @suplidor = Suplidor.lock.find_by(id: @params[:suplidor_id])
        raise Error, 'El suplidor no existe o está inactivo.' unless @suplidor&.estado?

        datos = normalizar_detalles!
        facturas_ids = datos.map { |item| item.with_indifferent_access[:cabecera_factura_id].to_i }.sort
        AdvisoryLock.acquire!(LOCK_GLOBAL)
        @facturas = CabeceraFactura.where(id: facturas_ids).order(:id).lock.includes(:divisa).index_by(&:id)
        raise Error, 'Una o más facturas ya no existen.' unless @facturas.length == facturas_ids.uniq.length
        # Use the same invoice-row-then-advisory-lock order as credit-note creation.
        facturas_ids.each { |id| AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{id}") }
        @divisa = validar_facturas_y_notas!(datos)
        @tender_input = normalizar_tender!
        @banco = cargar_banco!
        @configuracion, @politica = politica_vigente!
        @tasa, @tasa_cambio = tasa_pago!
        fingerprint = fingerprint_request(tasa_efectiva: @tasa, tasa_cambio_id_efectiva: @tasa_cambio&.id)
        @liberaciones = calcular_saldos_y_liberaciones!(datos)
        @total = @liberaciones.sum { |item| item[:importe_divisa] }.round(6, BigDecimal::ROUND_HALF_UP)
        @importe_funcional = (@total * @tasa).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El total del pago FX debe ser mayor que cero.' unless @total.positive? && @importe_funcional.positive?

        @plantilla = plantilla_vigente!
        tipo_factura_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.pago_factura)&.id
        raise Error, 'No existe el tipo de factura necesario para numerar el pago.' unless tipo_factura_id
        secuencia = SecuenciaFactura.lock.find_by!(tipo_factura_id: tipo_factura_id)
        @pago = PagoFactura.create!(
          user_id: @actor.id, suplidor: @suplidor, tipo_factura_id: tipo_factura_id,
          fecha_equivalente: @fecha, numero: secuencia.secuencia + 1,
          forma_pago: 'Transferencia', total: @total.to_f, estado: true,
          idempotency_key: @params[:idempotency_key], request_fingerprint: fingerprint
        )
        secuencia.update!(secuencia: secuencia.secuencia + 1)
        crear_detalles_pago!
        metodo = @pago.metodos_de_pago.create!(forma_pago: 'Transferencia', monto: @total.to_f)

        diferencia = @liberaciones.sum { |item| item[:importe_funcional_liberado] } - @importe_funcional
        ganancias = @liberaciones.sum { |item| [item[:importe_funcional_liberado] - item[:importe_divisa] * @tasa, BigDecimal('0')].max }.round(6, BigDecimal::ROUND_HALF_UP)
        perdidas = @liberaciones.sum { |item| [item[:importe_divisa] * @tasa - item[:importe_funcional_liberado], BigDecimal('0')].max }.round(6, BigDecimal::ROUND_HALF_UP)
        contexto = {
          pago_factura: @pago, entidad: @suplidor, tercero: @suplidor,
          cuenta_bancaria: @banco, tender_input: @tender_input, pagos: [metodo],
          detalles: @pago.pago_factura_detalles.includes(:cabecera_factura).order(:id).to_a,
          pago_fx: true, configuracion_moneda_extranjera: @configuracion,
          politica_moneda_extranjera: @politica,
          evidencia_moneda_por_detalle: @liberaciones.to_h { |item| [item.fetch(:detalle).id.to_s, evidencia_cxp(item)] },
          evidencia_moneda_por_rol: {
            'banco_pago_suplidor_fx' => evidencia_banco
          }
        }
        importes_por_detalle = @liberaciones.each_with_object({}) do |item, resultado|
          resultado["PagoFacturaDetalle:#{item.fetch(:detalle).id}"] = {
            valor_funcional_cxp_liberado: item[:importe_funcional_liberado]
          }
        end
        propuesta = AsientosAutomaticos::Generador.new.proponer(
          plantilla: @plantilla, fecha: @fecha, evento_key: EVENTO,
          origen_type: 'PagoFactura', origen_id: @pago.id, revision: 1,
          importes: {
            total: @importe_funcional, valor_funcional_pagado: @importe_funcional,
            diferencia_realizada: diferencia, ganancia_realizada: ganancias, perdida_realizada: perdidas
          }, contexto: contexto, importes_por_detalle: importes_por_detalle,
          conversion_factor: BigDecimal('1')
        )
        asiento = AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: @actor.id,
          comentario: "Pago FX a suplidor #{@suplidor.nombre}"
        )
        crear_snapshots_y_partidas!(metodo, asiento, fingerprint)
      end

      @response.set_data(@pago, { all: true }, PagoFactura.models_includes)
      @response.add_msg('Pago FX a suplidor registrado correctamente.')
      @response
    rescue StandardError => error
      @last_error = error
      @response.set_status(HTTP_STATUS_CODE[:conflict])
      @response.add_msg(error.message.presence || 'No se pudo registrar el pago FX a suplidor.')
      @response
    end

    def revertir(pago_id)
      FeatureGateMonedaExtranjera.asegurar_pago_suplidor_fx_habilitado!
      validar_identidad_reversa!
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("pago-suplidor-fx-reversa:#{@params[:request_key]}")
        @pago = PagoFactura.lock.find(pago_id)
        fingerprint = fingerprint_reversa
        existente = ReversionPagoFacturaDivisa.lock.find_by(request_key: @params[:request_key])
        if existente
          raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          @reversion = existente
          next
        end
        raise Error, 'El pago no tiene tender FX CxP y aplicaciones inmutables.' unless
          @pago.tenders_pago_factura_divisas.exists? && @pago.aplicaciones_pago_factura_divisas.exists?
        raise Error, 'El pago FX ya fue revertido.' if @pago.reversion_pago_factura_divisa.present?
        @actor = User.find(get_current_user[:id])
        @fecha = Date.iso8601(@params[:fecha_efectiva].to_s)
        @motivo = @params[:motivo].to_s.strip
        raise Error, 'El motivo de reversa es obligatorio y no puede superar 1000 caracteres.' if @motivo.blank? || @motivo.length > 1000
        PeriodoFiscal.with_open_period_for!(@fecha)

        @aplicaciones = @pago.aplicaciones_pago_factura_divisas.includes(:cabecera_factura, :partida_cuenta_pagar_divisa).order(:cabecera_factura_id, :id).lock.to_a
        @facturas_ids = @aplicaciones.map(&:cabecera_factura_id).uniq.sort
        AdvisoryLock.acquire!(LOCK_GLOBAL)
        facturas = CabeceraFactura.where(id: @facturas_ids).order(:id).lock.to_a.index_by(&:id)
        raise Error, 'No se encontraron todas las facturas asociadas al pago.' unless facturas.length == @facturas_ids.length
        @facturas_ids.each { |id| AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{id}") }
        bloquear_nc_para_reversa!(facturas.keys)
        validar_ultima_actividad!

        evento_original = ContabilizacionAutomatica.lock.find_by(
          evento_key: EVENTO, origen_type: 'PagoFactura', origen_id: @pago.id, estado: 'procesada'
        )
        asiento_original = evento_original&.cabeza_asiento_contable
        raise Error, 'El pago no tiene un asiento FX procesado que se pueda revertir.' unless
          evento_original&.procesada_historicamente? && asiento_original&.estado && asiento_original&.is_validated
        asiento_original.lock!
        detalles_originales = asiento_original.detalles_asientos_contables.includes(:evidencia_moneda_detalle_asiento).order(:id).to_a
        raise Error, 'El asiento original no tiene líneas para revertir.' if detalles_originales.empty?
        periodo = PeriodoFiscal.with_open_period_for!(@fecha)
        asiento_reverso = crear_asiento_reverso!(asiento_original, detalles_originales, periodo)
        evento_reverso = crear_evento_reverso!(evento_original, asiento_reverso)
        @reversion = ReversionPagoFacturaDivisa.create!(
          pago_factura: @pago, contabilizacion_automatica_original: evento_original,
          contabilizacion_automatica_reversa: evento_reverso,
          cabeza_asiento_original: asiento_original, cabeza_asiento_reverso: asiento_reverso,
          user: @actor, fecha_efectiva: @fecha, motivo: @motivo,
          request_key: @params[:request_key], request_fingerprint: fingerprint
        )
        crear_evidencia_reversa_fx!(detalles_originales, asiento_reverso)
        crear_partidas_reversa!(asiento_reverso)
        restaurar_saldos_facturas!
      end
      @response.set_data(@reversion)
      @response.add_msg('Pago FX a suplidor revertido correctamente.')
      @response
    rescue StandardError => error
      @last_error = error
      @response.set_status(HTTP_STATUS_CODE[:conflict])
      mensaje = error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages.to_sentence : error.message
      @response.add_msg(mensaje.presence || 'No se pudo revertir el pago FX a suplidor.')
      @response
    end

    private

    def validar_identidad_request!
      key = @params[:idempotency_key].to_s
      raise Error, 'Debe enviar una clave UUID de idempotencia.' unless uuid?(key)
      raise Error, 'El pago FX solo admite creación y no permite actualizar un pago existente.' if @params[:id].present?
      metodos = Array(@params[:metodos_de_pago])
      raise Error, 'El pago FX CxP requiere exactamente una transferencia, sin métodos mixtos.' unless
        metodos.one? && metodos.first.with_indifferent_access[:forma_pago].to_s == 'Transferencia'
      @method_input = metodos.first.with_indifferent_access
      tender = tender_params
      @tender_input = {
        cuenta_bancaria_id: tender[:cuenta_bancaria_id].presence || @method_input[:cuenta_bancaria_id],
        divisa_id: tender[:divisa_id].presence || @method_input[:divisa_id],
        tasa_aplicada: tender[:tasa_aplicada].presence || @method_input[:tasa_aplicada],
        tasa_cambio_id: tender[:tasa_cambio_id].presence || @method_input[:tasa_cambio_id]
      }
    end

    def validar_identidad_reversa!
      key = @params[:request_key].to_s
      raise Error, 'Debe enviar una clave UUID de idempotencia para revertir.' unless uuid?(key)
    end

    def uuid?(value)
      value.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i)
    end

    def fingerprint_request(tasa_efectiva:, tasa_cambio_id_efectiva:)
      items = Array(@params[:pago_factura_detalles]).map do |item|
        row = item.with_indifferent_access
        { factura_id: row[:cabecera_factura_id].to_i, importe: decimal!(row[:deposito], 'El importe aplicado').to_s('F') }
      end.sort_by { |item| item[:factura_id] }
      transferencia = {
        forma_pago: @method_input[:forma_pago].to_s,
        monto: decimal!(@method_input[:monto], 'El monto de la transferencia').to_s('F'),
        cuenta_bancaria_id: @method_input[:cuenta_bancaria_id].to_s,
        divisa_id: @method_input[:divisa_id].to_s,
        tasa_aplicada_solicitada: @method_input[:tasa_aplicada].present? ? decimal_tasa!(@method_input[:tasa_aplicada]).to_s('F') : nil,
        tasa_cambio_id_solicitada: @method_input[:tasa_cambio_id].presence&.to_s
      }
      tender = {
        cuenta_bancaria_id: @tender_input[:cuenta_bancaria_id].to_s,
        divisa_id: @tender_input[:divisa_id].to_s,
        tasa_aplicada_solicitada: @tender_input[:tasa_aplicada].present? ? decimal_tasa!(@tender_input[:tasa_aplicada]).to_s('F') : nil,
        tasa_cambio_id_solicitada: @tender_input[:tasa_cambio_id].presence&.to_s,
        tasa_aplicada_efectiva: tasa_efectiva.present? ? decimal_tasa!(tasa_efectiva).to_s('F') : nil,
        tasa_cambio_id_efectiva: tasa_cambio_id_efectiva.presence&.to_s
      }
      Digest::SHA256.hexdigest(JSON.generate({
        actor_id: get_current_user[:id], suplidor_id: @params[:suplidor_id].to_i,
        fecha: @fecha.to_s, detalles: items, transferencia: transferencia, tender: tender
      }))
    end

    def fingerprint_reversa
      Digest::SHA256.hexdigest(JSON.generate({ pago_id: @pago.id, actor_id: get_current_user[:id],
        fecha: @params[:fecha_efectiva].to_s, motivo: @params[:motivo].to_s.strip, key: @params[:request_key].to_s }))
    end

    def normalizar_detalles!
      raw = Array(@params[:pago_factura_detalles])
      raise Error, 'Debe aplicar el pago a una o más facturas.' if raw.empty?
      ids = raw.map { |item| item.with_indifferent_access[:cabecera_factura_id].to_i }
      raise Error, 'No se permiten facturas duplicadas o identificadores inválidos.' if ids.any?(&:zero?) || ids.uniq.length != ids.length
      @detalles_input = raw.map(&:with_indifferent_access)
      raw
    end

    def validar_facturas_y_notas!(datos)
      ids = datos.map { |item| item.with_indifferent_access[:cabecera_factura_id].to_i }
      facturas = @facturas.values_at(*ids)
      raise Error, 'Una o más facturas ya no existen.' if facturas.any?(&:nil?)
      divisas = facturas.map(&:divisa_id).uniq
      raise Error, 'El pago requiere una sola moneda extranjera.' unless divisas.one?
      divisa = Divisa.lock.find_by(id: facturas.first.divisa_id)
      raise Error, 'La divisa extranjera de la factura está inactiva o no existe.' unless divisa&.estado? && !divisa.is_principal
      raise Error, 'Todas las facturas deben pertenecer al suplidor seleccionado.' unless facturas.all? { |f| f.suplidor_id.to_s == @suplidor.id.to_s }
      facturas.each do |factura|
        unless factura.estado? && factura.tipo.to_s.casecmp('compra').zero? &&
            condicion_credito?(factura.condicion) && factura.disponible_para_recibo?
          raise Error, 'Solo se permiten facturas FX activas, a crédito y disponibles del mismo suplidor.'
        end
        bloquear_nota_credito!(factura.id)
      end
      divisa
    end

    def bloquear_nota_credito!(factura_id)
      notas_activas = NotaCreditoCompra.no_dispuestas.where(cabecera_factura_id: factura_id, estado: 'pendiente_contabilizar')
        .where.not(id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id))
      if notas_activas.exists?
        raise Error, 'La factura tiene una nota de crédito de compra pendiente de contabilizar; el pago FX continúa bloqueado.'
      end

      credit_ids = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
      pendientes = Nota.respond_to?(:credit_note_pending_ids) ? Nota.credit_note_pending_ids : []
      aplicacion = FacturaAplicada.joins(:nota).where(cabecera_factura_id: factura_id, notas: { tipo_factura_id: credit_ids })
      aplicacion = if pendientes.present?
        aplicacion.where('notas.estado = TRUE OR notas.id IN (?)', pendientes)
      else
        aplicacion.where(notas: { estado: true })
      end
      raise Error, 'La factura tiene una nota de crédito activa o pendiente; el pago FX requiere resolverla primero.' if aplicacion.exists?
    end

    def normalizar_tender!
      tender = @tender_input
      raise Error, 'El tender debe usar la divisa de las facturas.' unless tender[:divisa_id].to_s == @divisa.id.to_s
      raise Error, 'El tender debe especificar una cuenta bancaria.' if tender[:cuenta_bancaria_id].blank?
      raise Error, 'El método y el tender deben usar la misma cuenta bancaria.' unless tender[:cuenta_bancaria_id].to_s == @method_input[:cuenta_bancaria_id].to_s
      raise Error, 'El método y el tender deben usar la misma divisa.' unless tender[:divisa_id].to_s == @method_input[:divisa_id].to_s
      tender
    end

    def condicion_credito?(condicion)
      condicion.to_s.strip.unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').casecmp('credito').zero?
    end

    def tender_params
      raw = @params[:tender_fx] || {}
      raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h.symbolize_keys : raw.to_h.symbolize_keys
    end

    def cargar_banco!
      banco = CuentaBancaria.includes(:divisa, :cuenta_contable, :tipo_cuenta_bancaria, :banco)
        .lock.find_by(id: @tender_input[:cuenta_bancaria_id])
      cuenta = banco&.cuenta_contable_id && CuentaContable.lock.find_by(id: banco.cuenta_contable_id)
      control = cuenta&.cuenta_control_id && CuentaContable.lock.find_by(id: cuenta.cuenta_control_id)
      if banco && cuenta
        cuenta.cuenta_control = control
        banco.cuenta_contable = cuenta
        banco.divisa = @divisa if banco.divisa_id.to_s == @divisa.id.to_s
      end
      elegible = banco&.estado? && banco.divisa_id.to_s == @divisa.id.to_s &&
        cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
        cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control == true
      raise Error, 'Seleccione una cuenta bancaria activa en la misma divisa FX y con cuenta contable auxiliar de activo configurada.' unless elegible
      banco
    end

    def politica_vigente!
      configuracion = ::ConfiguracionMonedaExtranjera.includes(:politicas_monedas_extranjeras)
        .where('vigente_desde <= ? AND publicada_at IS NOT NULL', @fecha)
        .order(vigente_desde: :desc, version: :desc).first
      politica = configuracion&.politicas_monedas_extranjeras&.find { |item| item.evento_key == EVENTO }
      raise Error, 'No hay una política FX publicada vigente para pago a suplidor.' unless politica
      raise Error, 'La política de pago FX no tiene cuentas nominales activas.' unless
        politica.cuenta_ganancia_realizada&.estado? && politica.cuenta_perdida_realizada&.estado?
      [configuracion, politica]
    end

    def tasa_pago!
      if @politica.fuente_tasa == 'tasa_cambio_por_fecha'
        raise Error, 'No envíe una tasa manual cuando la política requiere la tabla por fecha.' if @tender_input[:tasa_aplicada].present?
        tasas = TasaCambio.where(divisa_id: @divisa.id, fecha_equivalente: @fecha).order(:id).lock.limit(2).to_a
        raise Error, 'Debe existir exactamente una tasa para la divisa y fecha del pago.' unless tasas.one?
        if @tender_input[:tasa_cambio_id].present? && @tender_input[:tasa_cambio_id].to_s != tasas.first.id.to_s
          raise Error, 'La tasa de cambio indicada no coincide con la tasa única de la fecha del pago.'
        end
        [decimal_tasa!(tasas.first.valor), tasas.first]
      else
        raise Error, 'La política manual no admite una tasa de tabla.' if @tender_input[:tasa_cambio_id].present?
        [decimal_tasa!(@tender_input[:tasa_aplicada]), nil]
      end
    end

    def calcular_saldos_y_liberaciones!(datos)
      details_by_id = @pago&.pago_factura_detalles&.index_by(&:cabecera_factura_id) || {}
      datos.map do |raw|
        item = raw.with_indifferent_access
        factura = @facturas.fetch(item[:cabecera_factura_id].to_i)
        origenes = PartidaCuentaPagarDivisa.where(cabecera_factura_id: factura.id, evento: %w[factura apertura], lado: 'credito').order(:id).lock.to_a
        raise Error, 'La factura no conserva exactamente una partida inicial CxP FX.' unless origenes.one?
        origen = origenes.first
        raise Error, 'La partida inicial no coincide con el snapshot histórico procesado de la compra.' unless
          origen.origen_inicial_coincide? && (origen.evento == 'apertura' || (origen.detalle_asiento_contable&.rol_contable.to_s == 'cuenta_por_pagar' &&
          origen.detalle_asiento_contable.cabeza_asiento_contable&.estado? &&
          origen.detalle_asiento_contable.cabeza_asiento_contable.is_validated))
        partidas = PartidaCuentaPagarDivisa.where(cabecera_factura_id: factura.id)
          .where.not(evento: %w[factura apertura]).order(:fecha_operacion, :id).lock.to_a
        raise Error, 'La factura ya tiene movimientos CxP FX posteriores a la fecha del pago.' if
          partidas.any? { |p| p.fecha_operacion.to_date > @fecha }
        saldo = partidas.each_with_object({ divisa: decimal!(origen.importe_divisa, 'Saldo inicial'), funcional: decimal!(origen.importe_funcional, 'Valor inicial') }) do |partida, acc|
          signo = partida.lado == 'credito' ? BigDecimal('1') : BigDecimal('-1')
          acc[:divisa] += signo * decimal!(partida.importe_divisa, 'Movimiento CxP')
          acc[:funcional] += signo * decimal!(partida.importe_funcional, 'Movimiento CxP')
        end
        importe = decimal!(item[:deposito], 'El importe aplicado').round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe aplicado supera el saldo extranjero o funcional de la factura.' unless
          saldo[:divisa].positive? && saldo[:funcional].positive? && importe <= saldo[:divisa]
        final = importe == saldo[:divisa]
        carrying = (decimal!(origen.importe_funcional, 'Valor inicial') / decimal!(origen.importe_divisa, 'Saldo inicial')).round(10, BigDecimal::ROUND_HALF_UP)
        liberado = final ? saldo[:funcional] : (importe * carrying).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe funcional liberado supera el saldo abierto de CxP.' unless liberado.positive? && liberado <= saldo[:funcional]
        anterior_operativo = decimal!(factura.balance, 'Balance operativo')
        raise Error, 'El balance operativo de la factura no coincide con el saldo del subledger CxP FX.' unless anterior_operativo.round(6, BigDecimal::ROUND_HALF_UP) == saldo[:divisa].round(6, BigDecimal::ROUND_HALF_UP)
        {
          factura: factura, origen: origen, importe_divisa: importe,
          importe_funcional_liberado: liberado, tasa_carrying: carrying,
          saldo_divisa: saldo[:divisa], saldo_funcional: saldo[:funcional],
          balance_anterior: anterior_operativo, balance_nuevo: (anterior_operativo - importe).round(6, BigDecimal::ROUND_HALF_UP),
          liquida_saldo_restante: final, detalle: details_by_id[factura.id]
        }
      end
    end

    def plantilla_vigente!
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, @fecha).lock.to_a
      raise Error, 'No existe una única plantilla publicada vigente para pago FX a suplidor.' unless plantillas.one?
      plantilla = plantillas.first
      plantilla.validar_completa!
      roles = plantilla.lineas_plantillas_asientos_automaticos.to_a.group_by(&:rol_contable_semantico)
      requeridos = %w[cuenta_por_pagar_fx banco_pago_suplidor_fx ganancia_realizada perdida_realizada]
      raise Error, 'La plantilla FX debe incluir los cuatro roles de CxP, banco, ganancia y pérdida.' unless
        requeridos.all? { |rol| roles[rol]&.one? }
      plantilla
    end

    def crear_detalles_pago!
      @liberaciones.each do |item|
        factura = item[:factura]
        anterior = item[:balance_anterior]
        nuevo = item[:balance_nuevo]
        PagoFacturaDetalle.where(cabecera_factura_id: factura.id, is_ultimo: true).update_all(is_ultimo: false)
        detalle = @pago.pago_factura_detalles.create!(
          cabecera_factura: factura, deposito: item[:importe_divisa].to_f,
          balance_anterior_factura: anterior.to_f, balance_factura: nuevo.to_f,
          is_ultimo: true, descripcion: nil, pago_a_tiempo: nil
        )
        item[:detalle] = detalle
      end
    end

    def crear_snapshots_y_partidas!(metodo, asiento, fingerprint)
      linea_banco = asiento.detalles_asientos_contables.find_by(rol_contable: 'banco_pago_suplidor_fx')
      raise Error, 'El asiento no produjo una línea bancaria FX única.' unless linea_banco &&
        asiento.detalles_asientos_contables.where(rol_contable: 'banco_pago_suplidor_fx').count == 1
      banco = @banco
      control = banco.cuenta_contable.cuenta_control
      tender = TenderPagoFacturaDivisa.create!(
        pago_factura: @pago, metodo_de_pago: metodo, divisa: @divisa, tasa_cambio: @tasa_cambio,
        configuracion_moneda_extranjera: @configuracion,
        configuracion_moneda_extranjera_version: @configuracion.version,
        divisa_funcional: Divisa.find_by!(is_principal: true), cuenta_bancaria: banco,
        cuenta_contable: banco.cuenta_contable, detalle_asiento_contable: linea_banco,
        divisa_codigo_snapshot: codigo_divisa(@divisa),
        divisa_funcional_codigo_snapshot: codigo_divisa(Divisa.find_by!(is_principal: true)),
        cuenta_contable_codigo_snapshot: banco.cuenta_contable.codigo.to_s,
        banco_id_snapshot: banco.banco_id, banco_nombre_snapshot: banco.banco.nombre.to_s,
        cuenta_bancaria_numero_snapshot: banco.numero_cuenta.to_s,
        cuenta_bancaria_descripcion_snapshot: banco.descripcion.to_s,
        tipo_cuenta_bancaria_descripcion_snapshot: banco.tipo_cuenta_bancaria.descripcion.to_s,
        cuenta_contable_control_id_snapshot: control.id,
        cuenta_contable_control_codigo_snapshot: control.codigo.to_s,
        rol_contable_snapshot: 'banco_pago_suplidor_fx',
        tercero_type_snapshot: linea_banco.tercero_type, tercero_id_snapshot: linea_banco.tercero_id,
        entidad_type_snapshot: linea_banco.entidad_type, entidad_id_snapshot: linea_banco.entidad_id,
        cuenta_comun_snapshot: linea_banco.cuenta_comun,
        fuente_tasa: @politica.fuente_tasa, idempotency_key: "pago_suplidor_fx:#{@pago.id}:tender",
        request_fingerprint: fingerprint, fecha_operacion: @fecha, fecha_tasa: @fecha,
        importe_divisa: @total, tasa_aplicada: @tasa, importe_funcional: @importe_funcional
      )
      @liberaciones.each do |item|
        detalle = item.fetch(:detalle)
        linea = asiento.detalles_asientos_contables.find_by(
          rol_contable: 'cuenta_por_pagar_fx', tercero_type: 'Suplidor', tercero_id: @suplidor.id,
          origen_detalle_type: 'PagoFacturaDetalle', origen_detalle_id: detalle.id
        )
        raise Error, "El asiento no conserva la línea CxP histórica de la factura #{item[:factura].id}." unless linea
        aplicacion = AplicacionPagoFacturaDivisa.create!(
          pago_factura_detalle: detalle, pago_factura: @pago, cabecera_factura: item[:factura],
          suplidor: @suplidor, divisa: @divisa, partida_cuenta_pagar_divisa: item[:origen],
          divisa_codigo_snapshot: codigo_divisa(@divisa), fecha_operacion: @fecha,
          importe_aplicado_divisa: item[:importe_divisa], tasa_carrying_aplicada: item[:tasa_carrying],
          importe_funcional_liberado: item[:importe_funcional_liberado],
          liquida_saldo_restante: item[:liquida_saldo_restante], request_key: @params[:idempotency_key],
          request_fingerprint: fingerprint
        )
        PartidaCuentaPagarDivisa.create!(
          cabecera_factura: item[:factura], suplidor: @suplidor, divisa: @divisa,
          tasa_cambio: item[:origen].tasa_cambio, detalle_asiento_contable: linea,
          evento: 'pago', lado: 'debito', fuente_tasa: 'valor_en_libros',
          divisa_codigo_snapshot: item[:origen].divisa_codigo_snapshot,
          idempotency_key: "pago_suplidor_fx:#{@pago.id}:cxp:#{detalle.id}", revision: siguiente_revision(item[:origen]),
          fecha_operacion: @fecha, fecha_tasa: item[:origen].fecha_tasa,
          importe_divisa: item[:importe_divisa], tasa_aplicada: item[:tasa_carrying],
          importe_funcional: item[:importe_funcional_liberado], pago_factura: @pago,
          pago_factura_detalle: detalle, aplicacion_pago_factura_divisa: aplicacion,
          tender_pago_factura_divisa: tender, partida_origen: item[:origen]
        )
        item[:factura].actualizar_balance_desde_subledger_cxp_fx!(
          balance: item[:balance_nuevo].to_f, pagada: item[:balance_nuevo].zero?,
          fecha_completada: item[:balance_nuevo].zero? ? @fecha : nil
        )
      end
    end

    def evidencia_banco
      { fuente_tasa: 'pago_suplidor_fx', divisa_id: @divisa.id, es_moneda_funcional_snapshot: false,
        tasa_cambio_id: @tasa_cambio&.id, divisa_codigo_snapshot: codigo_divisa(@divisa),
        importe_divisa: @total, tasa_aplicada: @tasa, fecha_tasa: @fecha, ajuste_redondeo_funcional: 0 }
    end

    def evidencia_cxp(item)
      { fuente_tasa: 'pago_suplidor_fx', divisa_id: @divisa.id, es_moneda_funcional_snapshot: false,
        tasa_cambio_id: item[:origen].tasa_cambio_id, divisa_codigo_snapshot: codigo_divisa(@divisa),
        importe_divisa: item[:importe_divisa], tasa_aplicada: item[:tasa_carrying],
        fecha_tasa: item[:origen].fecha_tasa, ajuste_redondeo_funcional: 0 }
    end

    def siguiente_revision(origen)
      PartidaCuentaPagarDivisa.where(aplicacion_pago_factura_divisa_id: nil, partida_origen_id: origen.id, evento: 'pago').maximum(:revision).to_i + 1
    end

    def validar_ultima_actividad!
      @aplicaciones.each do |aplicacion|
        origen = aplicacion.partida_cuenta_pagar_divisa
        posterior = PartidaCuentaPagarDivisa.where(partida_origen_id: origen.id)
          .where('fecha_operacion > ? OR (fecha_operacion = ? AND id > ?)', @pago.fecha_equivalente.to_date, @pago.fecha_equivalente.to_date, aplicacion.partida_pago&.id || 0)
        if posterior.exists?
          raise Error, "La factura #{aplicacion.cabecera_factura_id} tiene movimientos CxP posteriores; reviértalos antes de revertir este pago."
        end
      end
    end

    def bloquear_nc_para_reversa!(ids)
      ids.each { |id| bloquear_nota_credito!(id) }
    end

    def crear_asiento_reverso!(original, detalles, periodo)
      asiento = CabezaAsientoContable.new(
        usuario_creador_id: @actor.id, periodo_fiscal_id: periodo.id,
        fecha_equivalente: @fecha, comentario: "Reversa de pago FX ##{@pago.id}: #{@motivo}"[0, 255],
        tipo: AsientoContable.automatico, estado: true
      )
      asiento.get_sequence
      reversos = detalles.map do |detalle|
        auxiliar = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        control = CuentaContable.find_by(id: detalle.cuenta_contable_control_id)
        raise Error, 'Falta una cuenta histórica auxiliar/control del asiento original.' unless auxiliar && !auxiliar.is_control && control&.is_control && auxiliar.cuenta_control_id.to_s == control.id.to_s
        DetalleAsientoContable.new(
          cabeza_asiento_contable: asiento, cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id,
          valor_debito: detalle.valor_credito, valor_credito: detalle.valor_debito,
          cuenta_comun: detalle.cuenta_comun, tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id,
          entidad_type: detalle.entidad_type, entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago,
          rol_contable: detalle.rol_contable, origen_type: 'PagoFactura', origen_id: @pago.id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id
        )
      end
      asiento.detalles_asientos_contables = reversos
      reversos.each do |detalle|
        detalle.valid?
        detalle.otras_validaciones({})
        raise Error, detalle.errors.full_messages.join(' ') if detalle.errors.any?
      end
      balance = asiento.validate_detalles_amount(reversos)
      raise Error, balance.get_msgs.to_a.join(' ') unless balance.status_valid
      raise Error, asiento.errors.full_messages.join(' ') unless asiento.valid?
      asiento.save!
      reversos.each(&:save!)
      asiento
    end

    def crear_evidencia_reversa_fx!(detalles_originales, asiento_reverso)
      detalles_reversos = asiento_reverso.detalles_asientos_contables.order(:id).to_a
      raise Error, 'Las líneas del asiento reverso no corresponden a las líneas originales.' unless
        detalles_reversos.length == detalles_originales.length

      detalles_originales.zip(detalles_reversos).each do |original, reverso|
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

    def crear_evento_reverso!(evento_original, asiento)
      lineas = asiento.detalles_asientos_contables.order(:id).map do |detalle|
        {
          cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id,
          valor_debito: detalle.valor_debito, valor_credito: detalle.valor_credito,
          cuenta_comun: detalle.cuenta_comun, tercero_type: detalle.tercero_type, tercero_id: detalle.tercero_id,
          entidad_type: detalle.entidad_type, entidad_id: detalle.entidad_id, forma_pago: detalle.forma_pago,
          rol_contable: detalle.rol_contable, origen_type: detalle.origen_type, origen_id: detalle.origen_id,
          origen_detalle_type: detalle.origen_detalle_type, origen_detalle_id: detalle.origen_detalle_id
        }
      end
      propuesta = {
        evento_key: EVENTO_REVERSA, origen_type: 'PagoFactura', origen_id: @pago.id,
        revision: 1, plantilla_key: evento_original.plantilla_key, plantilla_version: evento_original.plantilla_version,
        fecha: @fecha, lineas: lineas,
        total_debito: lineas.sum { |linea| BigDecimal((linea[:valor_debito] || 0).to_s) },
        total_credito: lineas.sum { |linea| BigDecimal((linea[:valor_credito] || 0).to_s) }
      }
      identidad = propuesta.slice(:evento_key, :origen_type, :origen_id, :revision)
      clave = AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:idempotency_key] = clave
      propuesta[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      ContabilizacionAutomatica.create!(
        idempotency_key: clave, evento_key: EVENTO_REVERSA, origen_type: 'PagoFactura', origen_id: @pago.id,
        revision: 1, fingerprint: propuesta[:fingerprint], plantilla_key: evento_original.plantilla_key,
        plantilla_version: evento_original.plantilla_version, fecha: @fecha, estado: 'procesada', intentos: 1,
        ultimo_intento_at: Time.current, procesado_at: Time.current, cabeza_asiento_contable: asiento
      )
    end

    def crear_partidas_reversa!(asiento)
      evento = ContabilizacionAutomatica.find_by!(evento_key: EVENTO_REVERSA, origen_type: 'PagoFactura', origen_id: @pago.id, estado: 'procesada')
      @aplicaciones.each do |aplicacion|
        original = aplicacion.partida_pago
        raise Error, 'No existe la partida de pago CxP FX para revertir.' unless original&.evento == 'pago'
        detalle = asiento.detalles_asientos_contables.find_by(
          rol_contable: 'cuenta_por_pagar_fx', origen_type: 'PagoFactura', origen_id: @pago.id,
          origen_detalle_type: 'PagoFacturaDetalle', origen_detalle_id: aplicacion.pago_factura_detalle_id
        )
        raise Error, 'El asiento inverso no contiene la línea histórica de CxP.' unless detalle
        reversion = @reversion
        PartidaCuentaPagarDivisa.create!(
          cabecera_factura: aplicacion.cabecera_factura, suplidor: aplicacion.suplidor, divisa: aplicacion.divisa,
          tasa_cambio: original.tasa_cambio, detalle_asiento_contable: detalle,
          evento: 'reversa', lado: 'credito', fuente_tasa: 'reversa',
          divisa_codigo_snapshot: original.divisa_codigo_snapshot,
          idempotency_key: "pago_suplidor_fx_reversa:#{@pago.id}:#{aplicacion.id}",
          revision: PartidaCuentaPagarDivisa.where(partida_origen_id: original.id, evento: 'reversa').maximum(:revision).to_i + 1,
          fecha_operacion: @fecha, fecha_tasa: original.fecha_tasa,
          importe_divisa: original.importe_divisa, tasa_aplicada: original.tasa_aplicada,
          importe_funcional: original.importe_funcional, pago_factura: @pago,
          pago_factura_detalle: aplicacion.pago_factura_detalle,
          aplicacion_pago_factura_divisa: aplicacion,
          tender_pago_factura_divisa: aplicacion.pago_factura.tenders_pago_factura_divisas.first,
          partida_origen: original, reversion_pago_factura_divisa: reversion
        )
      end
    end

    def restaurar_saldos_facturas!
      @aplicaciones.each do |aplicacion|
        factura = aplicacion.cabecera_factura
        # Require the paid balance to still be exactly the recorded result, so an
        # operational change cannot be silently overwritten by a GL reversal.
        current = decimal!(factura.balance, 'Balance actual', permitir_cero: true)
        expected = decimal!(aplicacion.pago_factura_detalle.balance_factura, 'Balance aplicado', permitir_cero: true)
        raise Error, 'El balance operativo de la factura cambió después del pago; la reversa se bloqueó.' unless current == expected
        factura.actualizar_balance_desde_subledger_cxp_fx!(balance: aplicacion.pago_factura_detalle.balance_anterior_factura,
          pagada: false, fecha_completada: nil)
        aplicacion.pago_factura_detalle.update!(is_ultimo: false)
        anterior = PagoFacturaDetalle.joins(:pago_factura)
          .where(cabecera_factura_id: factura.id, pago_facturas: { estado: true })
          .where.not(pago_factura_id: @pago.id).order(created_at: :desc, id: :desc).first
        anterior&.update!(is_ultimo: true)
      end
    end

    def decimal!(value, label, permitir_cero: false)
      amount = BigDecimal(value.to_s)
      minimo_valido = permitir_cero ? !amount.negative? : amount.positive?
      raise Error, "#{label} debe ser finito y #{permitir_cero ? 'no negativo' : 'mayor que cero'}." unless amount.finite? && minimo_valido
      amount
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, "#{label} no es válido."
    end

    def decimal_tasa!(value)
      amount = BigDecimal(value.to_s)
      raise Error, 'La tasa FX debe ser positiva, finita y usar hasta diez decimales.' unless
        amount.finite? && amount.positive? && amount.round(10, BigDecimal::ROUND_HALF_UP) == amount
      amount
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, 'La tasa FX no es válida.'
    end

    def codigo_divisa(divisa)
      divisa.code.presence || divisa.simbolo.presence || divisa.nombre
    end

    class Error < StandardError; end
  end
end
