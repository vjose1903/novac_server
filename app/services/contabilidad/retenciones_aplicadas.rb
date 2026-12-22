require 'digest'
require 'json'
require 'bigdecimal'

module Contabilidad
  class RetencionesAplicadas
    class Error < StandardError; end

    def registrar!(params, actor:)
      p = parametros(params)
      tipo = p[:tipo].to_s
      raise Error, 'Tipo de retención inválido.' unless %w[itbis isr].include?(tipo)
      evidencia_id = Integer(p[:evidencia_fiscal_id].to_s, 10)
      codigo = p[:codigo_isr].presence&.to_s
      datos = datos!(p, actor, ['registrar', evidencia_id, tipo, codigo])
      ejecutar!(RetencionAplicadaContable, datos) do
        AdvisoryLock.acquire!('registro-fiscal')
        evidencia = EvidenciaFiscal.find(evidencia_id)
        factura = CabeceraFactura.lock.find(evidencia.documento_id) if evidencia.documento_type == 'CabeceraFactura'
        raise Error, 'Seleccione la evidencia vigente de una factura local a crédito.' unless factura
        raise Error, 'La factura tiene una nota electrónica pendiente.' if ReconocimientoNotaCreditoElectronicaLocal.para_facturas?([factura.id])
        raise Error, 'La factura tiene descuentos financieros activos.' if AjusteCobroContable.activas.exists?(cabecera_factura_id: factura.id)
        ultima = EvidenciaFiscal.where(documento_type: 'CabeceraFactura', documento_id: factura.id).order(:version).last
        raise Error, 'La evidencia fue reemplazada; seleccione la vigente.' unless ultima&.id == evidencia.id
        snapshot = Fiscal::Documento.cargar!('CabeceraFactura', factura.id)
        raise Error, 'Cambió el documento; registre su evidencia fiscal vigente.' unless Fiscal::Documento.huella(snapshot) == evidencia.huella_documento
        tipo_tercero = snapshot['tipo'] == 'venta' ? 'cliente' : 'suplidor'
        cliente = tipo_tercero == 'cliente'
        tercero = (cliente ? Cliente : Suplidor).find(snapshot['tercero_id'])
        principal = Divisa.lock.where(estado: true, is_principal: true).to_a
        unless principal.one? && principal.first.code.to_s.upcase == 'DOP' && factura.divisa_id == principal.first.id &&
            snapshot['moneda'] == 'DOP' && !factura.es_apertura_auxiliar? && !factura.is_external? &&
            factura.condicion.to_s.casecmp('Crédito').zero? && !snapshot['nota'] &&
            evidencia.formato == (cliente ? '607' : '606') && factura.fecha_equivalente.to_date <= datos[:fecha]
          raise Error, 'Solo se admiten facturas locales a crédito en moneda funcional con evidencia fiscal aplicable.'
        end
        raise Error, 'Indique un código ISR válido (1 a 9) para compras.' if tipo == 'isr' && !cliente && !((1..9).map(&:to_s).include?(codigo))
        raise Error, 'El código ISR no corresponde a este tipo de retención.' if (tipo != 'isr' && codigo) || (codigo && !((1..9).map(&:to_s).include?(codigo)))
        validar_notas!(factura)
        validar_fecha_movimientos!(factura, datos[:fecha])
        validar_duplicado!(factura, tipo)
        saldo = decimal!(factura.balance)
        monto = datos[:monto]
        raise Error, 'El importe supera el saldo de la factura.' unless monto <= saldo
        impuesto = decimal!(snapshot['itbis'] || 0)
        raise Error, 'La factura no respalda ese importe de ITBIS.' if tipo == 'itbis' && monto > impuesto
        activos = RetencionFiscal.joins(:evidencia_fiscal).where(evidencias_fiscales: { documento_type: 'CabeceraFactura', documento_id: factura.id })
        retenido = activos.sum(:monto) - activos.where.not(reversa_de_id: nil).sum(:monto) * 2
        raise Error, 'Las retenciones superan el total del documento.' if retenido + monto > decimal!(snapshot['total'])
        detalle = detalle_factura!(factura, tercero, cliente)
        config = ConfiguracionFiscal.vigente(datos[:fecha])
        cuenta = CuentaContable.find_by(id: config&.cuentas&.fetch("retencion_#{tipo}_#{cliente ? 'cobrar' : 'pagar'}", nil))
        validar_cuenta_fiscal!(cuenta, cliente)
        raise Error, 'La cuenta fiscal y la del documento deben ser distintas.' if cuenta.id == detalle.cuenta_contable_auxiliar_id
        evento = "retencion_#{tipo_tercero}"
        plantilla = plantilla!(evento, datos[:fecha])
        retencion = RetencionAplicadaContable.create!(evidencia_fiscal: evidencia, cabecera_factura: factura,
          detalle_asiento_factura: detalle, cuenta_contable_documento_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_retencion: cuenta, tipo_tercero: tipo_tercero, tercero: tercero, tipo: tipo, codigo_isr: codigo,
          fecha_efectiva: datos[:fecha], monto: monto, saldo_documento_anterior: saldo, saldo_documento_posterior: saldo - monto,
          evidencia: datos[:evidencia], usuario: actor, request_key: datos[:clave], request_fingerprint: datos[:huella])
        asiento = publicar!(plantilla, evento, retencion, datos[:fecha], monto, actor,
          retencion_aplicada: retencion, factura_origen: factura, origen_detalle: detalle, tercero: tercero, entidad: tercero)
        linea = asiento.detalles_asientos_contables.where(rol_contable: 'retencion_fiscal').to_a
        raise Error, 'El asiento no conserva una única línea fiscal.' unless linea.one? && linea.first.cuenta_contable_auxiliar_id == cuenta.id
        RetencionFiscal.create!(evidencia_fiscal: evidencia, detalle_asiento_contable: linea.first, tipo: tipo,
          codigo_isr: codigo, fecha: datos[:fecha], monto: monto, linea_snapshot: Fiscal::Registro.snapshot_linea(linea.first),
          actor: actor, motivo: datos[:evidencia])
        actualizar_saldo!(factura, tercero, saldo - monto, monto, '-', datos[:fecha])
        retencion
      end
    end

    def revertir!(id, params, actor:)
      p = parametros(params)
      motivo = texto!(p[:motivo], 'motivo')
      datos = datos!(p.merge(monto: 1), actor, ['revertir', id.to_s, motivo])
      ejecutar!(ReversionRetencionAplicadaContable, datos) do
        AdvisoryLock.acquire!('registro-fiscal')
        retencion = RetencionAplicadaContable.lock.find(id)
        raise Error, 'La retención ya fue revertida.' if retencion.reversion
        raise Error, 'La reversa no puede preceder a la retención.' if datos[:fecha] < retencion.fecha_efectiva
        factura = CabeceraFactura.lock.find(retencion.cabecera_factura_id)
        raise Error, 'La factura tiene movimientos posteriores; reviértalos primero.' unless
          decimal!(factura.balance) == retencion.saldo_documento_posterior
        validar_fecha_movimientos!(factura, retencion.fecha_efectiva, excluir: retencion)
        evento = "retencion_#{retencion.tipo_tercero}"
        posting = ContabilizacionAutomatica.find_by!(evento_key: evento, origen_type: retencion.class.name,
          origen_id: retencion.id, revision: 1, estado: 'procesada')
        asiento = posting.cabeza_asiento_contable
        raise Error, 'El asiento original no está validado.' unless posting.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        linea = asiento.detalles_asientos_contables.where(rol_contable: 'retencion_fiscal').to_a
        raise Error, 'No se encontró la línea fiscal original.' unless linea.one?
        fiscal = RetencionFiscal.lock.find_by!(detalle_asiento_contable_id: linea.first.id)
        raise Error, 'La evidencia fiscal ya fue revertida.' if fiscal.reversa
        reversion = ReversionRetencionAplicadaContable.create!(retencion_aplicada_contable: retencion, usuario: actor,
          fecha_efectiva: datos[:fecha], motivo: motivo, evidencia: datos[:evidencia], request_key: datos[:clave], request_fingerprint: datos[:huella])
        espejo = publicar_espejo!(asiento, posting, reversion, datos[:fecha], actor, motivo)
        fiscal_reversa = espejo.detalles_asientos_contables.find_by!(rol_contable: 'retencion_fiscal')
        RetencionFiscal.create!(evidencia_fiscal: fiscal.evidencia_fiscal, detalle_asiento_contable: fiscal_reversa,
          reversa_de: fiscal, tipo: fiscal.tipo, codigo_isr: fiscal.codigo_isr, fecha: datos[:fecha], monto: fiscal.monto,
          motivo: motivo, linea_snapshot: Fiscal::Registro.snapshot_linea(fiscal_reversa), actor: actor)
        actualizar_saldo!(factura, retencion.tercero, retencion.saldo_documento_anterior, retencion.monto, '+', datos[:fecha])
        reversion
      end
    end

    private

    def parametros(p)
      p.respond_to?(:to_unsafe_h) ? p.to_unsafe_h.with_indifferent_access : p.with_indifferent_access
    end

    def datos!(p, actor, identidad)
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.persisted?
      fecha = Date.iso8601(p[:fecha_efectiva].to_s)
      raise Error, 'La fecha no puede ser futura.' if fecha > Date.current
      monto = decimal!(p[:monto])
      raise Error, 'El importe debe ser positivo.' unless monto.positive?
      evidencia = texto!(p[:evidencia], 'evidencia')
      clave = texto!(p[:request_key], 'clave de solicitud', max: 200)
      huella = Digest::SHA256.hexdigest([actor.id, identidad, fecha.iso8601, monto.to_s('F'), evidencia].to_json)
      { fecha: fecha, monto: monto, evidencia: evidencia, clave: clave, huella: huella }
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
        Fiscal::Error, PeriodoFiscal::PeriodoCerradoError, AsientosAutomaticos::ReglaIncompletaError,
        AsientosAutomaticos::CuentaNoResueltaError, AsientosAutomaticos::ErrorPersistencia, AsientosAutomaticos::AsientoDesbalanceadoError => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    def validar_duplicado!(factura, tipo)
      scope = RetencionFiscal.joins(:evidencia_fiscal).where(evidencias_fiscales: { documento_type: 'CabeceraFactura', documento_id: factura.id }, tipo: tipo, reversa_de_id: nil)
      raise Error, 'Ya existe una retención activa de este tipo para la factura; revise el registro fiscal.' if scope.where.not(id: RetencionFiscal.where.not(reversa_de_id: nil).select(:reversa_de_id)).exists?
    end

    def validar_cuenta_fiscal!(cuenta, cliente)
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == (cliente ? 'D' : 'C') &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == (cliente ? 1 : 2) && control&.estado? &&
          control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
        raise Error, 'Configure la cuenta fiscal direccional del tipo de retención.'
      end
    end

    def detalle_factura!(factura, tercero, cliente)
      evento = cliente ? 'factura_venta_credito' : 'factura_compra'
      rol = cliente ? 'cuenta_por_cobrar' : 'cuenta_por_pagar'
      posting = ContabilizacionAutomatica.find_by(evento_key: evento, origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      raise Error, 'La factura no tiene asiento histórico validado.' unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      lineas = asiento.detalles_asientos_contables.where(rol_contable: rol).to_a
      raise Error, 'La factura no tiene una única cuenta histórica.' unless lineas.one?
      d = lineas.first
      cuenta = d.cuenta_contable_auxiliar
      control = cuenta&.cuenta_control
      lado = cliente ? d.valor_debito : d.valor_credito
      otro = cliente ? d.valor_credito : d.valor_debito
      unless d.tercero_type == tercero.class.name && d.tercero_id == tercero.id && lado.to_d.positive? && otro.to_d.zero? &&
          cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == (cliente ? 'D' : 'C') &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == (cliente ? 1 : 2) && control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise Error, 'La cuenta histórica de la factura no corresponde al tercero.'
      end
      d
    end

    def validar_notas!(factura)
      tipos = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
      pendientes = Inventario::IdempotencyRequest.where(entity_type: 'nota', action: 'create')
        .where("response_payload->>'state' IN (?)", %w[prepared submitted retrying accepted_pending_apply uncertain]).select(:record_id)
      notas = FacturaAplicada.joins(:nota).where(cabecera_factura_id: factura.id, notas: { tipo_factura_id: tipos })
      raise Error, 'La factura tiene notas de crédito activas o pendientes.' if notas.where('notas.estado = TRUE OR notas.id IN (?)', pendientes).exists?
    end

    def validar_fecha_movimientos!(factura, fecha, excluir: nil)
      retenciones = RetencionAplicadaContable.where(cabecera_factura_id: factura.id)
      retenciones = retenciones.where.not(id: excluir.id) if excluir
      if retenciones.where('fecha_efectiva > ?', fecha).exists? ||
          AplicacionAnticipoContable.where(cabecera_factura_id: factura.id).where('fecha_efectiva > ?', fecha).exists? ||
          DetalleRecibo.joins(:recibos_ingreso).where(cabecera_factura_id: factura.id, recibos_ingresos: { estado: true }).where('recibos_ingresos.fecha_equivalente::date > ?', fecha).exists? ||
          PagoFacturaDetalle.joins(:pago_factura).where(cabecera_factura_id: factura.id, pago_facturas: { estado: true }).where('pago_facturas.fecha_equivalente::date > ?', fecha).exists?
        raise Error, 'La factura tiene movimientos posteriores a la fecha indicada.'
      end
    end

    def plantilla!(evento, fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(evento, fecha).lock.to_a
      raise Error, "Configure una única plantilla vigente de #{evento}." unless plantillas.one?
      plantillas.first.tap(&:validar_completa!)
    end

    def publicar!(plantilla, evento, origen, fecha, monto, actor, contexto)
      propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha, evento_key: evento,
        origen_type: origen.class.name, origen_id: origen.id, revision: 1, importes: { monto_retencion: monto }, contexto: contexto)
      asiento = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id, comentario: "#{evento} ##{origen.id}")
      raise Error, 'El asiento no quedó validado.' unless asiento.estado? && asiento.is_validated?
      asiento
    end

    def publicar_espejo!(original, posting, reversion, fecha, actor, motivo)
      lineas = original.detalles_asientos_contables.order(:id).map.with_index do |d, i|
        cuenta, control = d.cuenta_contable_auxiliar, d.cuenta_contable_control
        unless cuenta&.estado? && !cuenta.is_control && control&.estado? && control.is_control &&
            cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta_id == control.grupo_cuenta_id && cuenta.tipo == control.tipo && cuenta.origen == control.origen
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
      AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id, comentario: "Reversa retención: #{motivo}"[0, 255])
    end

    def actualizar_saldo!(factura, tercero, saldo, monto, operacion, fecha)
      factura.update!(balance: saldo, pagada: saldo.zero?, fecha_completada: saldo.zero? ? fecha : nil)
      return unless tercero.is_a?(Cliente)
      r = Cliente.calculate_balance_cliente(tercero.id, monto.to_f, operacion)
      raise Error, r.get_msgs.to_a.join(' ') unless r.status_valid
    end

    def decimal!(value)
      n = BigDecimal(value.to_s)
      raise Error, 'El importe debe ser finito y tener hasta dos decimales.' unless n.finite? && n == n.round(2)
      n
    rescue ArgumentError, TypeError
      raise Error, 'Importe inválido.'
    end

    def texto!(value, nombre, max: 1000)
      text = value.to_s.strip
      raise Error, "Indique #{nombre} válido." if text.blank? || text.length > max
      text
    end
  end
end
