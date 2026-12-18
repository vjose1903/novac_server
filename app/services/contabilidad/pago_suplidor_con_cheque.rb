require 'bigdecimal'
require 'digest'
require 'json'
require 'date'

module Contabilidad
  class PagoSuplidorConCheque
    EVENTO = 'pago_suplidor_cheque'.freeze

    def self.crear(params)
      new(params).crear
    end

    def initialize(params)
      @params = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.with_indifferent_access : params.with_indifferent_access
      @response = Response.new
    end

    def crear
      validar_identidad_request!
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("pago-suplidor-cheque:#{@params[:idempotency_key]}")
        fingerprint = fingerprint_request
        existente = PagoFactura.lock.find_by(idempotency_key: @params[:idempotency_key])
        if existente
          raise Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError, 'La clave de idempotencia ya se usó con datos diferentes.' unless existente.request_fingerprint == fingerprint
          @pago = existente
          next
        end

        @fecha = Date.iso8601(@params[:fecha_equivalente].to_s)
        PeriodoFiscal.with_open_period_for!(@fecha)
        @suplidor = Suplidor.lock.find_by(id: @params[:suplidor_id])
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El suplidor no existe o está inactivo.'] unless @suplidor&.estado?

        @banco = CuentaBancaria.includes(:divisa, :cuenta_contable, :secuencia_documento)
          .lock.find_by(id: @metodo[:cuenta_bancaria_id])
        validar_banco!
        @facturas = bloquear_facturas!
        @aplicaciones = normalizar_aplicaciones!
        @total = @aplicaciones.sum { |item| item[:monto] }.round(2)
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El total del pago debe ser mayor que cero.'] unless @total.positive?
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El importe del cheque debe coincidir exactamente con el total aplicado a las facturas.'] unless decimal!(@metodo[:monto]).round(2) == @total
        cargar_plantilla_y_estado_cheque!

        crear_pago_y_aplicaciones!(fingerprint)
        crear_cheque!
        procesar_asiento!
      end

      @response.set_data(@pago, { all: true }, PagoFactura.models_includes)
      @response.add_msg('Pago a suplidor y cheque registrados correctamente.')
      @response
    rescue StandardError => error
      @response.set_status(HTTP_STATUS_CODE[:conflict])
      @response.add_msg(error.message.presence || 'No se pudo registrar el pago con cheque.')
      @response
    end

    private

    def validar_identidad_request!
      key = @params[:idempotency_key].to_s
      raise ArgumentError, 'Debe enviar una clave de idempotencia UUID para registrar el pago.' unless key.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i)
      raise ArgumentError, 'Los pagos contabilizados solo se pueden registrar en el flujo de creación.' if @params[:id].present?
      metodos = Array(@params[:metodos_de_pago])
      raise ArgumentError, 'Este flujo requiere exactamente un método de pago Cheque; no se permiten pagos mixtos.' unless
        metodos.one? && metodos.first.with_indifferent_access[:forma_pago].to_s == 'Cheque'
      @metodo = metodos.first.with_indifferent_access
    end

    def fingerprint_request
      detalles = Array(@params[:pago_factura_detalles]).map do |detalle|
        detalle = detalle.with_indifferent_access
        { cabecera_factura_id: detalle[:cabecera_factura_id].to_i, deposito: decimal!(detalle[:deposito]).to_s('F') }
      end.sort_by { |item| item[:cabecera_factura_id] }
      payload = {
        actor_id: get_current_user[:id], suplidor_id: @params[:suplidor_id].to_i,
        cuenta_bancaria_id: @metodo[:cuenta_bancaria_id].to_i,
        metodo: { forma_pago: @metodo[:forma_pago], monto: decimal!(@metodo[:monto]).round(2).to_s('F') },
        fecha_equivalente: @params[:fecha_equivalente].to_s,
        detalles: detalles
      }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    def validar_banco!
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Seleccione una cuenta bancaria activa con chequera.'] unless
        @banco&.estado? && @banco.has_chequera? && @banco.secuencia_documento.present?
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El cheque debe emitirse en moneda funcional; no se admiten pagos en moneda extranjera.'] unless
        @banco.divisa&.estado? && @banco.divisa.is_principal
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La cuenta bancaria seleccionada no tiene una cuenta contable asociada.'] unless @banco.cuenta_contable_id.present?
      @secuencia_cheque = SecuenciaDocumento.lock.find(@banco.secuencia_documento.id)
    end

    def bloquear_facturas!
      raw = Array(@params[:pago_factura_detalles])
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Debe aplicar el pago a una o más facturas.'] if raw.empty?
      ids = raw.map { |item| item.with_indifferent_access[:cabecera_factura_id].to_i }
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No se permiten facturas duplicadas o identificadores inválidos.'] if ids.any?(&:zero?) || ids.uniq.length != ids.length
      facturas = CabeceraFactura.where(id: ids).order(:id).lock.to_a
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Una o más facturas ya no existen.'] unless facturas.map(&:id).sort == ids.sort
      facturas.each do |factura|
        unless factura.estado? && factura.disponible_para_recibo? && factura.tipo.to_s.downcase == 'compra' &&
            factura.condicion.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').casecmp('credito').zero? &&
            factura.suplidor_id.to_s == @suplidor.id.to_s &&
            factura.divisa&.estado? && factura.divisa.is_principal
          raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Solo se permiten facturas locales, activas, a crédito, disponibles y del suplidor seleccionado.']
        end
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El saldo de la factura no es válido para aplicar el pago.'] unless decimal!(factura.balance).positive?
      end
      if facturas.any?(&:es_apertura_auxiliar?) && !facturas.all?(&:es_apertura_auxiliar?)
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['Liquide las aperturas en un pago separado de las facturas ordinarias.']
      end
      facturas.select(&:es_apertura_auxiliar?).each do |factura|
        doc = AperturaAuxiliarDocumento.find_by!(cabecera_factura_id: factura.id)
        raise ArgumentError, 'El saldo operativo no coincide con la apertura.' unless doc.aprobado? && doc.saldo[:divisa] == factura.balance.to_d.round(6)
      end
      facturas
    end

    def normalizar_aplicaciones!
      detalles = Array(@params[:pago_factura_detalles]).map { |item| item.with_indifferent_access }
      detalles.map do |item|
        factura = @facturas.find { |row| row.id == item[:cabecera_factura_id].to_i }
        monto = decimal!(item[:deposito]).round(2)
        saldo = decimal!(factura.balance).round(2)
        raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['El importe aplicado debe ser mayor que cero y no superar el saldo de la factura.'] unless monto.positive? && monto <= saldo
        { factura: factura, monto: monto, saldo_anterior: saldo }
      end
    end

    def crear_pago_y_aplicaciones!(fingerprint)
      tipo_factura_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.pago_factura)&.id
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No existe el tipo de factura necesario para numerar el pago.'] unless tipo_factura_id
      secuencia_pago = SecuenciaFactura.lock.find_by!(tipo_factura_id: tipo_factura_id)
      @pago = PagoFactura.create!(
        user_id: get_current_user[:id], suplidor: @suplidor, tipo_factura_id: tipo_factura_id,
        fecha_equivalente: FechaOperativa.en_zona(@fecha), numero: secuencia_pago.secuencia + 1, forma_pago: 'Cheque',
        total: @total.to_f, estado: true, idempotency_key: @params[:idempotency_key], request_fingerprint: fingerprint
      )
      secuencia_pago.update!(secuencia: secuencia_pago.secuencia + 1)

      @aplicaciones.each do |item|
        factura = item[:factura]
        anterior = item[:saldo_anterior]
        nuevo = (anterior - item[:monto]).round(2)
        PagoFacturaDetalle.where(cabecera_factura_id: factura.id, is_ultimo: true).update_all(is_ultimo: false)
        detalle = @pago.pago_factura_detalles.create!(
          cabecera_factura: factura, deposito: item[:monto].to_f,
          balance_anterior_factura: anterior.to_f, balance_factura: nuevo.to_f,
          is_ultimo: true, descripcion: nil, pago_a_tiempo: nil
        )
        factura.balance = nuevo.to_f
        if nuevo.zero?
          factura.pagada = true
          factura.fecha_completada = @fecha
        end
        if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
          factura.actualizar_saldo_desde_recepcion!(balance: nuevo, pagada: nuevo.zero?, fecha_completada: nuevo.zero? ? @fecha : nil)
        elsif factura.es_apertura_auxiliar?
          # Se asignaron los mismos campos de saldo antes de guardar.
          factura.actualizar_saldo_apertura_auxiliar!(balance: nuevo, pagada: nuevo.zero?, fecha_completada: nuevo.zero? ? @fecha : nil)
        else
          factura.save!
        end
        item[:detalle] = detalle
      end
      MetodoDePago.create!(metodo_de_pago_able: @pago, forma_pago: 'Cheque', monto: @total.to_f)
    end

    def crear_cheque!
      @cheque = Cheque.create!(
        pago_factura: @pago, cuenta_bancaria: @banco, divisa: @banco.divisa,
        tasa: 1.0, monto: @total.to_f, monto_local: @total.to_f, balance: @total.to_f,
        comentario: "Pago a suplidor #{@suplidor.nombre}", fecha_equivalente: FechaOperativa.en_zona(@fecha),
        user_creador_id: get_current_user[:id], secuencia: @secuencia_cheque.secuencia,
        estado: STATUS.active, estado_liquidacion: @estado_liquidacion
      )
      @secuencia_cheque.update!(secuencia: @secuencia_cheque.secuencia + 1)
    end

    def procesar_asiento!
      generador = Contabilidad::AsientosAutomaticos::Generador.new
      propuesta = generador.proponer(
        plantilla: @plantilla, fecha: @fecha, evento_key: EVENTO, origen_type: 'PagoFactura',
        origen_id: @pago.id, revision: 1,
        importes: { total: @total, valor_funcional: @total },
        contexto: {
          pago_factura: @pago, cheque: @cheque, cuenta_bancaria: @banco,
          entidad: @suplidor, tercero: @suplidor, detalles: @pago.pago_factura_detalles.to_a
        }
      )
      asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
        propuesta: propuesta, usuario_creador_id: get_current_user[:id],
        comentario: "Pago a suplidor mediante cheque ##{@cheque.secuencia}"
      )
      AperturaAuxiliarDocumento.where(cabecera_factura_id: @facturas.select(&:es_apertura_auxiliar?).map(&:id)).each do |doc|
        detalle = @pago.pago_factura_detalles.find_by!(cabecera_factura_id: doc.cabecera_factura_id)
        gl = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_pagar', origen_detalle_type: 'PagoFacturaDetalle', origen_detalle_id: detalle.id)
        doc.apertura_auxiliar_aplicaciones.create!(origen: @pago, detalle_asiento_contable: gl, evento: 'liquidacion',
          importe_divisa: detalle.deposito, importe_funcional: detalle.deposito, fecha_operacion: @fecha)
      end
    end

    def cargar_plantilla_y_estado_cheque!
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, @fecha).lock.to_a
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['No hay una plantilla publicada vigente para registrar el pago con cheque.'] unless plantillas.one?
      @plantilla = plantillas.first
      @plantilla.validar_completa!
      contrapartidas = @plantilla.lineas_plantillas_asientos_automaticos.to_a.select { |linea| linea.ambito == 'pago' }
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, ['La plantilla debe definir una contrapartida explícita para el cheque.'] unless contrapartidas.one?
      @estado_liquidacion = contrapartidas.first.selector_tipo == 'cuenta_bancaria' ? 'emitido' : 'pendiente_liquidacion'
    end

    def decimal!(value)
      amount = BigDecimal(value.to_s)
      raise ArgumentError, 'El importe debe ser finito.' unless amount.finite?
      amount
    rescue ArgumentError, TypeError, FloatDomainError
      raise ArgumentError, 'El importe enviado no es válido.'
    end
  end
end
