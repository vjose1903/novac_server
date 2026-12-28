module Contabilidad
  class ChequesRecibidos
    class Error < StandardError; end

    def self.cuenta_valida!(id)
      cuenta = CuentaContable.includes(:cuenta_control, :grupo_cuenta).find_by(id: id)
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 &&
          control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
          !CuentaContable.vinculo_bancario_existente?([cuenta.id])
        raise Error, 'Seleccione una cuenta transitoria auxiliar activa de activo, sin vínculo bancario.'
      end
      cuenta
    end

    def self.vigente(fecha)
      ConfiguracionChequesRecibidos.where('vigente_desde <= ?', fecha).order(vigente_desde: :desc).first
    end

    def self.serializar(c)
      { id: c.id, recibos_ingreso_id: c.recibos_ingreso_id, numero: c.numero, banco: c.banco,
        fecha_cheque: c.fecha_cheque, monto: c.monto, cuenta_transitoria_id: c.cuenta_transitoria_id,
        divisa_id: c.divisa_id, divisa_codigo_snapshot: c.divisa_codigo_snapshot }
    end

    # El llamador bloquea primero el recibo y luego el cheque, igual que la reversa.
    def self.validar_vinculo!(cheque_id:, recibo_id:, deposito:)
      raise Error, 'El circuito de cheques recibidos no está habilitado.' unless ConfiguracionChequesRecibidos.habilitada?
      previo = ChequeRecibido.find_by(id: cheque_id)
      raise Error, 'El cheque recibido no existe.' unless previo
      raise Error, 'El cheque no pertenece al recibo indicado.' if recibo_id.present? && recibo_id.to_s != previo.recibos_ingreso_id.to_s
      recibo = RecibosIngreso.lock.find(previo.recibos_ingreso_id)
      cheque = ChequeRecibido.lock.find(previo.id)
      linea = cheque.detalle_asiento_contable
      evento = recibo.contabilizacion_automatica_procesada
      asiento = evento&.cabeza_asiento_contable
      unless recibo.estado == true && recibo.reversion_contable.nil? && evento&.procesada_historicamente? &&
          asiento&.estado? && asiento.is_validated? && linea.cabeza_asiento_contable_id == asiento.id &&
          linea.rol_contable == 'medio_pago_cheque' && linea.cuenta_contable_auxiliar_id == cheque.cuenta_transitoria_id &&
          linea.valor_debito_decimal.to_d == cheque.monto && linea.valor_credito_decimal.to_d.zero?
        raise Error, 'El cheque no conserva el asiento histórico activo del recibo.'
      end
      raise Error, 'El cheque ya tiene una liquidación de depósito.' if LiquidacionDeposito.exists?(cheque_recibido_id: cheque.id)
      unless deposito.es_moneda_funcional_snapshot == true && deposito.divisa_id == cheque.divisa_id &&
          deposito.divisa_codigo_snapshot == cheque.divisa_codigo_snapshot &&
          deposito.tasa.to_d == 1 && deposito.monto_local.to_d == cheque.monto && deposito.monto.to_d == cheque.monto &&
          deposito.fecha_equivalente.to_date >= cheque.fecha_cheque &&
          deposito.cuenta_bancaria&.cuenta_contable_id != cheque.cuenta_transitoria_id
        raise Error, 'El depósito debe ser local, por el importe completo y posterior al cheque.'
      end
      [recibo, cheque]
    end

    def self.publicar!(atributos:, actor:)
      raise Error, 'Se requiere un usuario autorizado.' unless actor&.persisted?
      fecha = Date.iso8601(atributos[:vigente_desde].to_s)
      motivo = atributos[:motivo].to_s.strip
      raise Error, 'Indique un motivo de hasta 500 caracteres.' unless motivo.length.between?(1, 500)
      ConfiguracionChequesRecibidos.transaction do
        AdvisoryLock.acquire!('configuracion-cheques-recibidos')
        anterior = ConfiguracionChequesRecibidos.order(version: :desc).first
        raise Error, 'La vigencia debe ser posterior a la última versión.' if anterior && fecha <= anterior.vigente_desde
        cuenta = cuenta_valida!(atributos[:cuenta_transitoria_id])
        ConfiguracionChequesRecibidos.create!(version: (anterior&.version || 0) + 1,
          vigente_desde: fecha, motivo: motivo, cuenta_transitoria: cuenta, user: actor,
          tratamiento_rechazo: atributos[:tratamiento_rechazo].presence)
      end
    rescue ArgumentError, ActiveRecord::RecordInvalid => error
      raise Error, error.message
    end

    def self.capturar!(recibo:, atributos:, actor:)
      filas = Array(atributos)
      pagos = recibo.metodos_de_pago.order(:id).to_a
      if filas.empty?
        if ConfiguracionChequesRecibidos.habilitada? && pagos.any? { |p| p.forma_pago == 'Cheque' && p.monto.to_d.positive? }
          raise Error, 'Identifique el cheque recibido antes de registrar el cobro.'
        end
        return
      end
      raise Error, 'El circuito de cheques recibidos no está habilitado.' unless ConfiguracionChequesRecibidos.habilitada?
      unless filas.one? && pagos.one? && pagos.first.forma_pago == 'Cheque' && pagos.first.monto.to_d.positive? &&
          pagos.first.monto.to_d == recibo.total.to_d && !recibo.tenders_recibo_divisas.exists? &&
          !recibo.aplicaciones_recibo_divisas.exists?
        raise Error, 'El cheque recibido requiere un único medio Cheque por el total del recibo local.'
      end
      fila = filas.first
      raise Error, 'El índice del método de pago debe ser cero.' unless (fila[:metodo_pago_indice] || fila['metodo_pago_indice']).to_s == '0'
      numero = (fila[:numero] || fila['numero']).to_s.strip
      banco = (fila[:banco] || fila['banco']).to_s.strip
      fecha = Date.iso8601((fila[:fecha_cheque] || fila['fecha_cheque']).to_s)
      fecha_recibo = recibo.fecha_equivalente.to_date
      raise Error, 'El cheque requiere número, banco y fecha no posterior al recibo.' if
        !numero.length.between?(1, 100) || !banco.length.between?(1, 200) || fecha > fecha_recibo
      if ChequeRecibido.where('lower(banco) = ? AND lower(numero) = ? AND fecha_cheque = ?', banco.downcase, numero.downcase, fecha).exists?
        raise Error, 'Ya existe un cheque recibido con ese banco, número y fecha.'
      end
      config = vigente(fecha_recibo)
      raise Error, 'No hay política vigente de cheques recibidos.' unless config
      AdvisoryLock.acquire!('divisa-moneda-funcional')
      monedas = Divisa.where(estado: true, is_principal: true).to_a
      unless monedas.one? && monedas.first.code.to_s.strip.present?
        raise Error, 'Configure una única moneda funcional activa con código antes de recibir cheques.'
      end
      moneda = monedas.first
      cuenta = cuenta_valida!(config.cuenta_transitoria_id)
      evento = recibo.contabilizacion_automatica_procesada
      asiento = evento&.cabeza_asiento_contable
      lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'medio_pago_cheque')&.to_a || []
      linea = lineas.first
      unless evento&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && lineas.one? &&
          linea.cuenta_contable_auxiliar_id == cuenta.id && linea.valor_debito_decimal.to_d == pagos.first.monto.to_d &&
          linea.valor_credito_decimal.to_d.zero?
        raise Error, 'El asiento del recibo debe debitar la cuenta transitoria publicada por el importe exacto del cheque.'
      end
      ChequeRecibido.create!(configuracion_cheques_recibidos: config, recibos_ingreso: recibo,
        metodo_de_pago: pagos.first, detalle_asiento_contable: linea, cuenta_transitoria: cuenta,
        user: actor, divisa: moneda, divisa_codigo_snapshot: moneda.code.to_s.strip.upcase,
        numero: numero, banco: banco, fecha_cheque: fecha, monto: pagos.first.monto)
    rescue ArgumentError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      raise Error, error.message
    end
  end
end
