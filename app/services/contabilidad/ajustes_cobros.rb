require 'digest'
require 'json'
require 'bigdecimal'

module Contabilidad
  class AjustesCobros
    class Error < StandardError; end

    def registrar!(params, actor:)
      p = parametros(params)
      factura_id = Integer(p[:cabecera_factura_id].to_s, 10)
      datos = datos!(p, actor, ['registrar', factura_id], monto: p[:monto])
      ejecutar!(AjusteCobroContable, datos) do
        factura = CabeceraFactura.lock.find(factura_id)
        raise Error, 'La factura tiene una nota electrónica pendiente.' if ReconocimientoNotaCreditoElectronicaLocal.para_facturas?([factura.id])
        validar_factura!(factura, datos[:fecha])
        validar_conflictos!(factura)
        validar_fecha_movimientos!(factura, datos[:fecha])
        saldo = decimal!(factura.balance)
        raise Error, 'El descuento supera el saldo pendiente.' if datos[:monto] > saldo
        cliente = Cliente.find(factura.cliente_id)
        detalle = detalle_factura!(factura, cliente)
        plantilla = plantilla!(datos[:fecha])
        lineas = plantilla.lineas_plantillas_asientos_automaticos.select { |l| l.rol_contable_semantico == 'descuento_financiero' }
        cuenta = lineas.one? && lineas.first.cuenta_contable
        control = cuenta&.cuenta_control if cuenta
        unless cuenta && cuenta.estado? && !cuenta.is_control && cuenta.tipo == 'N' && cuenta.origen == 'D' &&
            cuenta.grupo_cuenta&.estado? && [4, 6].include?(cuenta.grupo_cuenta.grupo.to_i) && control&.estado? &&
            control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
            cuenta.id != detalle.cuenta_contable_auxiliar_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
          raise Error, 'Configure una cuenta auxiliar de descuento financiero válida.'
        end
        ajuste = AjusteCobroContable.create!(cabecera_factura: factura, cliente: cliente, divisa_id: factura.divisa_id,
          detalle_asiento_factura: detalle, cuenta_contable_documento_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_descuento: cuenta, usuario: actor, fecha_efectiva: datos[:fecha], monto: datos[:monto],
          saldo_documento_anterior: saldo, saldo_documento_posterior: saldo - datos[:monto], motivo: datos[:motivo],
          evidencia: datos[:evidencia], request_key: datos[:clave], request_fingerprint: datos[:huella])
        propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: datos[:fecha],
          evento_key: 'descuento_cobro_cliente', origen_type: ajuste.class.name, origen_id: ajuste.id, revision: 1,
          importes: { monto_descuento_cobro: datos[:monto] }, contexto: { ajuste_cobro: ajuste, factura_origen: factura,
            origen_detalle: detalle, tercero: cliente, entidad: cliente })
        asiento = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Descuento financiero en cobro ##{ajuste.id}")
        raise Error, 'El asiento no quedó validado.' unless asiento.estado? && asiento.is_validated?
        actualizar_saldo!(factura, cliente, saldo - datos[:monto], datos[:monto], '-', datos[:fecha])
        ajuste
      end
    end

    def revertir!(id, params, actor:)
      datos = datos!(parametros(params), actor, ['revertir', id.to_s], monto: 1)
      ejecutar!(ReversionAjusteCobroContable, datos) do
        ajuste = AjusteCobroContable.lock.find(id)
        raise Error, 'El ajuste ya fue revertido.' if ajuste.reversion
        raise Error, 'La reversa no puede preceder al ajuste.' if datos[:fecha] < ajuste.fecha_efectiva
        factura = CabeceraFactura.lock.find(ajuste.cabecera_factura_id)
        raise Error, 'La factura tiene movimientos posteriores; reviértalos primero.' unless decimal!(factura.balance) == ajuste.saldo_documento_posterior
        validar_fecha_movimientos!(factura, ajuste.fecha_efectiva, excluir: ajuste)
        posting = ContabilizacionAutomatica.find_by!(evento_key: 'descuento_cobro_cliente', origen_type: ajuste.class.name,
          origen_id: ajuste.id, revision: 1, estado: 'procesada')
        asiento = posting.cabeza_asiento_contable
        raise Error, 'El asiento original no está validado.' unless posting.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        reversion = ReversionAjusteCobroContable.create!(ajuste_cobro_contable: ajuste, usuario: actor, fecha_efectiva: datos[:fecha],
          motivo: datos[:motivo], evidencia: datos[:evidencia], request_key: datos[:clave], request_fingerprint: datos[:huella])
        publicar_espejo!(asiento, posting, reversion, datos[:fecha], actor, datos[:motivo])
        actualizar_saldo!(factura, ajuste.cliente, ajuste.saldo_documento_anterior, ajuste.monto, '+', datos[:fecha])
        reversion
      end
    end

    private

    def parametros(p)
      p.respond_to?(:to_unsafe_h) ? p.to_unsafe_h.with_indifferent_access : p.with_indifferent_access
    end

    def datos!(p, actor, identidad, monto:)
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.persisted?
      fecha = Date.iso8601(p[:fecha_efectiva].to_s)
      raise Error, 'La fecha no puede ser futura.' if fecha > Date.current
      importe = decimal!(monto)
      raise Error, 'El importe debe ser positivo.' unless importe.positive?
      evidencia, motivo, clave = texto!(p[:evidencia]), texto!(p[:motivo]), texto!(p[:request_key], 200)
      huella = Digest::SHA256.hexdigest([actor.id, identidad, fecha.iso8601, importe.to_s('F'), evidencia, motivo].to_json)
      { fecha: fecha, monto: importe, evidencia: evidencia, motivo: motivo, clave: clave, huella: huella }
    end

    def ejecutar!(modelo, datos)
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!("#{modelo.name}:#{datos[:clave]}")
        existente = modelo.find_by(request_key: datos[:clave])
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless existente.request_fingerprint == datos[:huella]
          next existente
        end
        PeriodoFiscal.with_open_period_for!(datos[:fecha])
        yield
      end
    rescue ArgumentError, TypeError, Date::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound,
        PeriodoFiscal::PeriodoCerradoError, AsientosAutomaticos::ReglaIncompletaError,
        AsientosAutomaticos::CuentaNoResueltaError, AsientosAutomaticos::ErrorPersistencia, AsientosAutomaticos::AsientoDesbalanceadoError => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    def validar_factura!(f, fecha)
      principal = Divisa.lock.where(estado: true, is_principal: true).to_a
      unless f.estado? && f.tipo.to_s.casecmp('venta').zero? && f.condicion.to_s.casecmp('Crédito').zero? &&
          !f.is_external? && !f.is_nota? && !f.es_apertura_auxiliar? && !f.is_adelantada? &&
          principal.one? && principal.first.code.to_s.upcase == 'DOP' && f.divisa_id == principal.first.id &&
          f.cliente_id.present? && f.fecha_equivalente.to_date <= fecha
        raise Error, 'Seleccione una venta local a crédito en DOP con fecha anterior al ajuste.'
      end
    end

    def validar_conflictos!(f)
      notas = FacturaAplicada.joins(:nota).where(cabecera_factura_id: f.id, notas: { estado: true })
      anticipos = AplicacionAnticipoContable.where(cabecera_factura_id: f.id)
        .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id))
      if notas.exists? || anticipos.exists? || RetencionAplicadaContable.activas.exists?(cabecera_factura_id: f.id)
        raise Error, 'La factura tiene notas, anticipos o retenciones; revise los movimientos antes del descuento.'
      end
      pendientes = Inventario::IdempotencyRequest.where(entity_type: 'nota', action: 'create')
        .where("response_payload->>'state' IN (?)", %w[prepared submitted retrying accepted_pending_apply uncertain]).select(:record_id)
      raise Error, 'La factura tiene notas pendientes de resolución.' if FacturaAplicada.joins(:nota)
        .where(cabecera_factura_id: f.id, notas: { id: pendientes }).exists?
    end

    def validar_fecha_movimientos!(f, fecha, excluir: nil)
      ajustes = AjusteCobroContable.where(cabecera_factura_id: f.id)
      ajustes = ajustes.where.not(id: excluir.id) if excluir
      if ajustes.where('fecha_efectiva > ?', fecha).exists? ||
          DetalleRecibo.joins(:recibos_ingreso).where(cabecera_factura_id: f.id, recibos_ingresos: { estado: true }).where('recibos_ingresos.fecha_equivalente::date > ?', fecha).exists?
        raise Error, 'La factura tiene movimientos posteriores a la fecha indicada.'
      end
    end

    def detalle_factura!(factura, cliente)
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: factura.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      raise Error, 'La factura no tiene asiento histórico válido.' unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      lineas = asiento.detalles_asientos_contables.where(rol_contable: 'cuenta_por_cobrar').to_a
      raise Error, 'La factura no tiene una única cuenta histórica de CxC.' unless lineas.one?
      d = lineas.first
      cuenta = d.cuenta_contable_auxiliar
      control = cuenta&.cuenta_control
      unless d.tercero_type == 'Cliente' && d.tercero_id == cliente.id && d.valor_debito.to_d.positive? && d.valor_credito.to_d.zero? &&
          cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise Error, 'La cuenta histórica de CxC no corresponde al cliente.'
      end
      d
    end

    def plantilla!(fecha)
      plantillas = PlantillaAsientoAutomatico.vigente('descuento_cobro_cliente', fecha).lock.to_a
      raise Error, 'Configure una única plantilla vigente de descuento en cobro.' unless plantillas.one?
      plantillas.first.tap(&:validar_completa!)
    end

    def publicar_espejo!(original, posting, reversion, fecha, actor, motivo)
      lineas = original.detalles_asientos_contables.order(:id).map.with_index do |d, i|
        cuenta, control = d.cuenta_contable_auxiliar, d.cuenta_contable_control
        unless cuenta&.estado? && !cuenta.is_control && control&.estado? && control.is_control &&
            cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta_id == control.grupo_cuenta_id &&
            cuenta.tipo == control.tipo && cuenta.origen == control.origen
          raise Error, 'Una cuenta histórica está inactiva o cambió de estructura.'
        end
        { orden: i + 1, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
          valor_debito: d.valor_credito, valor_credito: d.valor_debito, cuenta_comun: d.cuenta_comun,
          rol_contable: d.rol_contable, tercero_type: d.tercero_type, tercero_id: d.tercero_id,
          entidad_type: d.entidad_type, entidad_id: d.entidad_id, forma_pago: d.forma_pago,
          origen_type: reversion.class.name, origen_id: reversion.id, origen_detalle_type: d.origen_detalle_type, origen_detalle_id: d.origen_detalle_id }
      end
      raise Error, 'El asiento histórico no tiene dos líneas.' unless lineas.length == 2
      identidad = { evento_key: "reversa_#{posting.evento_key}", origen_type: reversion.class.name, origen_id: reversion.id, revision: 1 }
      propuesta = identidad.merge(plantilla_key: posting.plantilla_key, plantilla_version: posting.plantilla_version, fecha: fecha, lineas: lineas,
        total_debito: lineas.sum(0.to_d) { |l| l[:valor_debito].to_d }, total_credito: lineas.sum(0.to_d) { |l| l[:valor_credito].to_d })
      propuesta[:idempotency_key] = AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id, comentario: "Reversa descuento: #{motivo}"[0, 255])
    end

    def actualizar_saldo!(factura, cliente, saldo, monto, operacion, fecha)
      factura.update!(balance: saldo, pagada: saldo.zero?, fecha_completada: saldo.zero? ? fecha : nil)
      r = Cliente.calculate_balance_cliente(cliente.id, monto.to_f, operacion)
      raise Error, r.get_msgs.to_a.join(' ') unless r.status_valid
    end

    def decimal!(v)
      n = BigDecimal(v.to_s)
      raise Error, 'El importe debe ser finito y tener hasta dos decimales.' unless n.finite? && n == n.round(2)
      n
    rescue ArgumentError, TypeError
      raise Error, 'Importe inválido.'
    end

    def texto!(v, max = 1000)
      s = v.to_s.strip
      raise Error, 'Indique motivo, evidencia y clave de solicitud válidos.' if s.blank? || s.length > max
      s
    end
  end
end
