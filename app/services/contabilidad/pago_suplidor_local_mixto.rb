require 'digest'
require 'json'
require 'date'

module Contabilidad
  class PagoSuplidorLocalMixto
    class Error < StandardError; end

    EVENTO = 'pago_suplidor_local_mixto'.freeze

    def initialize(params)
      @params = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.with_indifferent_access : params.with_indifferent_access
    end

    def crear
      normalizar!
      actor = get_current_user
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.id
      huella = Digest::SHA256.hexdigest(JSON.generate([actor.id, @suplidor_id, @fecha.iso8601, @banco_id,
        @efectivo.to_s('F'), @transferencia.to_s('F'), @detalles_input]))
      pago = ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("pago-suplidor-local-mixto:#{@clave}")
        existente = PagoFactura.lock.find_by(idempotency_key: @clave)
        if existente
          raise Error, 'La clave ya fue usada con otros datos.' unless existente.request_fingerprint == huella && existente.pago_suplidor_local_mixto
          next existente
        end
        PeriodoFiscal.with_open_period_for!(@fecha)
        @suplidor = Suplidor.lock.find_by(id: @suplidor_id)
        raise Error, 'El suplidor no existe o está inactivo.' unless @suplidor&.estado?
        @divisa = Divisa.lock.where(estado: true, is_principal: true).to_a
        raise Error, 'Debe existir una sola moneda funcional activa.' unless @divisa.one?
        @divisa = @divisa.first
        @banco = CuentaBancaria.lock.find_by(id: @banco_id)
        validar_banco!
        @plantilla = cargar_plantilla!
        @cuenta_efectivo = @plantilla.lineas_plantillas_asientos_automaticos.find { |l| l.rol_contable_semantico == 'pago_mixto_efectivo' }&.cuenta_contable
        validar_efectivo!
        facturas = bloquear_facturas!
        total = @efectivo + @transferencia
        raise Error, 'Los medios deben sumar exactamente los importes aplicados.' unless
          @detalles_input.sum { |d| BigDecimal(d[:deposito]) } == total
        tipo_id = TipoFacturaManagement.get_by_key(TiposFacturasKey.pago_factura)&.id
        raise Error, 'No existe la numeración de pagos.' unless tipo_id
        secuencia = SecuenciaFactura.lock.find_by!(tipo_factura_id: tipo_id)
        registro = PagoFactura.create!(user: actor, suplidor: @suplidor, tipo_factura_id: tipo_id,
          fecha_equivalente: FechaOperativa.en_zona(@fecha), numero: secuencia.secuencia + 1, forma_pago: 'Mixto', total: total.to_f,
          estado: true, idempotency_key: @clave, request_fingerprint: huella)
        secuencia.update!(secuencia: secuencia.secuencia + 1)
        facturas.each do |factura|
          monto = BigDecimal(@detalles_input.find { |d| d[:cabecera_factura_id] == factura.id }[:deposito])
          anterior = decimal(factura.balance)
          raise Error, 'El importe excede el saldo de la factura.' unless anterior >= monto
          nuevo = anterior - monto
          PagoFacturaDetalle.where(cabecera_factura_id: factura.id, is_ultimo: true).update_all(is_ultimo: false)
          registro.pago_factura_detalles.create!(cabecera_factura: factura, deposito: monto.to_f,
            balance_anterior_factura: anterior.to_f, balance_factura: nuevo.to_f, is_ultimo: true)
          saldo = { balance: nuevo.to_f, pagada: nuevo.zero?, fecha_completada: nuevo.zero? ? @fecha : nil }
          if factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
            factura.actualizar_saldo_desde_recepcion!(saldo)
          else
            factura.update!(saldo)
          end
        end
        registro.metodos_de_pago.create!(forma_pago: 'Efectivo', monto: @efectivo.to_f)
        registro.metodos_de_pago.create!(forma_pago: 'Transferencia', monto: @transferencia.to_f)
        snapshot = ::PagoSuplidorLocalMixto.create!(pago_factura: registro, cuenta_bancaria: @banco, divisa: @divisa,
          cuenta_contable_banco_id: @banco.cuenta_contable_id, cuenta_contable_efectivo: @cuenta_efectivo,
          monto_efectivo: @efectivo, monto_transferencia: @transferencia, fecha_efectiva: @fecha,
          codigo_divisa: @divisa.code)
        propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: @plantilla, fecha: @fecha, evento_key: EVENTO,
          origen_type: 'PagoFactura', origen_id: registro.id, revision: 1,
          importes: { total: total, deposito: total, monto_efectivo: @efectivo, monto_transferencia: @transferencia },
          contexto: { pago_factura: registro, cuenta_bancaria: @banco, tercero: @suplidor, entidad: @suplidor,
            detalles: registro.pago_factura_detalles.to_a, pago_local_mixto: snapshot })
        asiento = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Pago mixto a suplidor ##{registro.id}")
        raise Error, 'El asiento no quedó validado.' unless asiento.estado? && asiento.is_validated?
        registro
      end
      res = Response.new
      res.set_data(pago, { all: true }, PagoFactura.models_includes)
      res.add_msg('Pago mixto a suplidor registrado correctamente.')
      res
    rescue Error, ArgumentError, Date::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound,
        PeriodoFiscal::PeriodoCerradoError, AsientosAutomaticos::ReglaIncompletaError,
        AsientosAutomaticos::CuentaNoResueltaError, AsientosAutomaticos::ErrorPersistencia, AsientosAutomaticos::AsientoDesbalanceadoError => e
      res = Response.new
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.add_msg(e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message)
      res
    end

    private

    def decimal(value)
      n = BigDecimal(value.to_s)
      raise Error, 'El importe debe ser finito y tener como máximo dos decimales.' unless n.finite? && n == n.round(2)
      n
    rescue ArgumentError, TypeError
      raise Error, 'El importe no es válido.'
    end

    def normalizar!
      @clave = @params[:idempotency_key].to_s
      raise Error, 'Se requiere una clave UUID válida.' unless @clave.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i)
      raise Error, 'El pago mixto solo se registra como un pago nuevo.' if @params[:id].present?
      @fecha = Date.iso8601(@params[:fecha_equivalente].to_s)
      raise Error, 'La fecha del pago no puede ser futura.' if @fecha > Date.current
      @suplidor_id = Integer(@params[:suplidor_id])
      metodos = Array(@params[:metodos_de_pago]).map(&:with_indifferent_access)
      raise Error, 'Indique un efectivo y una transferencia.' unless metodos.map { |m| m[:forma_pago] }.sort == %w[Efectivo Transferencia].sort
      efectivo = metodos.find { |m| m[:forma_pago] == 'Efectivo' }
      transferencia = metodos.find { |m| m[:forma_pago] == 'Transferencia' }
      raise Error, 'Seleccione el banco solo para la transferencia.' if efectivo[:cuenta_bancaria_id].present? || transferencia[:cuenta_bancaria_id].blank?
      raise Error, 'No se admiten divisas ni tasas en este flujo.' if metodos.any? { |m| %i[divisa_id tasa_aplicada tasa_cambio_id].any? { |k| m[k].present? } }
      @banco_id = Integer(transferencia[:cuenta_bancaria_id])
      @efectivo = decimal(efectivo[:monto]); @transferencia = decimal(transferencia[:monto])
      raise Error, 'Ambos medios deben tener un importe positivo.' unless @efectivo.positive? && @transferencia.positive?
      @detalles_input = Array(@params[:pago_factura_detalles]).map do |d|
        d = d.with_indifferent_access
        importe = decimal(d[:deposito])
        raise Error, 'Cada aplicación debe ser positiva.' unless importe.positive?
        { cabecera_factura_id: Integer(d[:cabecera_factura_id]), deposito: importe.to_s('F') }
      end.sort_by { |d| d[:cabecera_factura_id] }
      ids = @detalles_input.map { |d| d[:cabecera_factura_id] }
      raise Error, 'Indique facturas únicas y válidas.' if ids.empty? || ids.any? { |id| id <= 0 } || ids.uniq != ids
    rescue TypeError, ArgumentError, Date::Error
      raise Error, 'Los datos del pago no son válidos.'
    end

    def validar_banco!
      cuenta = @banco&.cuenta_contable
      control = cuenta&.cuenta_control
      unless @banco&.estado? && @banco.divisa_id == @divisa.id && cuenta&.estado? && cuenta.is_control == false &&
          cuenta.tipo == 'R' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 &&
          control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise Error, 'Seleccione un banco activo en moneda funcional con cuenta auxiliar de activo válida.'
      end
    end

    def cargar_plantilla!
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, @fecha).lock.to_a
      raise Error, 'No hay una única plantilla publicada vigente para pagos mixtos.' unless plantillas.one?
      plantillas.first.tap(&:validar_completa!)
    end

    def validar_efectivo!
      control = @cuenta_efectivo&.cuenta_control
      unless @cuenta_efectivo&.estado? && @cuenta_efectivo.is_control == false && @cuenta_efectivo.tipo == 'R' &&
          @cuenta_efectivo.origen == 'D' && @cuenta_efectivo.grupo_cuenta&.grupo.to_i == 1 &&
          control&.estado? && control.is_control && control.grupo_cuenta_id == @cuenta_efectivo.grupo_cuenta_id &&
          @cuenta_efectivo.id != @banco.cuenta_contable_id && !CuentaContable.vinculo_bancario_existente?([@cuenta_efectivo.id])
        raise Error, 'La plantilla requiere una cuenta de efectivo activa distinta del banco.'
      end
    end

    def bloquear_facturas!
      ids = @detalles_input.map { |d| d[:cabecera_factura_id] }
      facturas = CabeceraFactura.where(id: ids).order(:id).lock.to_a
      raise Error, 'No se encontraron todas las facturas.' unless facturas.map(&:id).sort == ids
      facturas.each do |f|
        credito = f.condicion.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').casecmp('credito').zero?
        unless f.estado? && f.disponible_para_recibo? && f.tipo.to_s.downcase == 'compra' && credito &&
            f.suplidor_id == @suplidor.id && f.divisa_id == @divisa.id && decimal(f.balance).positive?
          raise Error, 'Solo se admiten compras locales a crédito, activas y del suplidor seleccionado.'
        end
      end
      raise Error, 'Las aperturas auxiliares requieren su flujo específico.' if facturas.any?(&:es_apertura_auxiliar?)
      facturas
    end
  end
end
