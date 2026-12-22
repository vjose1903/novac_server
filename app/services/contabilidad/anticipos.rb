require 'digest'
require 'json'

module Contabilidad
  class Anticipos
    class Error < StandardError; end

    def crear!(params, actor:)
      p = parametros(params)
      tipo = tipo!(p[:tipo])
      tercero_id = Integer(p[:tercero_id])
      datos = datos!(p, actor, [tipo, tercero_id])
      ejecutar_idempotente!(AnticipoContable, datos) do
        tercero = (tipo == 'cliente' ? Cliente : Suplidor).lock.find_by(id: tercero_id)
        raise Error, 'El tercero no existe o está inactivo.' unless tercero&.estado?
        divisa = funcional!
        evento = "anticipo_#{tipo}"
        plantilla = plantilla!(evento, datos[:fecha])
        efectivo = cuenta_plantilla!(plantilla, "efectivo_#{evento}", grupo: 1, origen: 'D', no_banco: true)
        cuenta = cuenta_plantilla!(plantilla, evento, grupo: tipo == 'cliente' ? 2 : 1,
          origen: tipo == 'cliente' ? 'C' : 'D', no_banco: true)
        raise Error, 'La cuenta de efectivo debe ser distinta de la cuenta de anticipo.' if efectivo.id == cuenta.id
        anticipo = AnticipoContable.create!(tipo: tipo, tercero: tercero, divisa: divisa, codigo_divisa: divisa.code,
          cuenta_contable_anticipo: cuenta, cuenta_contable_efectivo: efectivo, usuario: actor,
          fecha_efectiva: datos[:fecha], monto: datos[:monto], evidencia: datos[:evidencia],
          request_key: datos[:clave], request_fingerprint: datos[:huella])
        publicar!(plantilla, evento, anticipo, datos[:fecha], datos[:monto], actor,
          anticipo: anticipo, tercero: tercero, entidad: tercero)
        anticipo
      end
    end

    def aplicar!(id, params, actor:)
      p = parametros(params)
      factura_id = Integer(p[:cabecera_factura_id])
      datos = datos!(p, actor, ['aplicar', id.to_s, factura_id])
      ejecutar_idempotente!(AplicacionAnticipoContable, datos) do
        anticipo = AnticipoContable.lock.find(id)
        validar_disponible!(anticipo, datos)
        factura = CabeceraFactura.lock.find(factura_id)
        raise Error, 'La factura tiene una nota electrónica pendiente.' if ReconocimientoNotaCreditoElectronicaLocal.para_facturas?([factura.id])
        raise Error, 'La factura tiene descuentos financieros activos.' if AjusteCobroContable.activas.exists?(cabecera_factura_id: factura.id)
        detalle = documento!(anticipo, factura, datos[:fecha])
        saldo = decimal!(factura.balance)
        raise Error, 'El importe supera el saldo de la factura.' unless datos[:monto] <= saldo
        validar_sin_movimientos_posteriores!(factura, datos[:fecha])
        plantilla = plantilla!("aplicacion_anticipo_#{anticipo.tipo}", datos[:fecha])
        anticipo_detalle = origen_anticipo!(anticipo)
        aplicacion = AplicacionAnticipoContable.create!(anticipo_contable: anticipo, cabecera_factura: factura,
          detalle_asiento_factura: detalle, cuenta_contable_documento_id: detalle.cuenta_contable_auxiliar_id,
          usuario: actor, fecha_efectiva: datos[:fecha], monto: datos[:monto], saldo_documento_anterior: saldo,
          saldo_documento_posterior: saldo - datos[:monto], evidencia: datos[:evidencia],
          request_key: datos[:clave], request_fingerprint: datos[:huella])
        asiento = publicar!(plantilla, "aplicacion_anticipo_#{anticipo.tipo}", aplicacion, datos[:fecha], datos[:monto], actor,
          anticipo: anticipo, aplicacion_anticipo: aplicacion, factura_origen: factura, origen_detalle: detalle,
          anticipo_detalle: anticipo_detalle, tercero: anticipo.tercero, entidad: anticipo.tercero)
        actualizar_documento!(factura, saldo - datos[:monto], datos[:fecha], aplicacion, asiento, 'liquidacion')
        actualizar_cliente!(anticipo, datos[:monto], '-')
        aplicacion
      end
    end

    def devolver!(id, params, actor:)
      datos = datos!(parametros(params), actor, ['devolver', id.to_s])
      ejecutar_idempotente!(DevolucionAnticipoContable, datos) do
        anticipo = AnticipoContable.lock.find(id)
        raise Error, 'El saldo de una nota requiere una cuenta de salida configurada para devolver dinero.' if anticipo.nota_credito_id
        validar_disponible!(anticipo, datos)
        plantilla = plantilla!("devolucion_anticipo_#{anticipo.tipo}", datos[:fecha])
        original = origen_anticipo!(anticipo)
        efectivo = detalle_rol!(original.cabeza_asiento_contable, "efectivo_anticipo_#{anticipo.tipo}")
        devolucion = DevolucionAnticipoContable.create!(anticipo_contable: anticipo, usuario: actor,
          fecha_efectiva: datos[:fecha], monto: datos[:monto], evidencia: datos[:evidencia],
          request_key: datos[:clave], request_fingerprint: datos[:huella])
        publicar!(plantilla, "devolucion_anticipo_#{anticipo.tipo}", devolucion, datos[:fecha], datos[:monto], actor,
          anticipo: anticipo, devolucion_anticipo: devolucion, anticipo_detalle: original, efectivo_detalle: efectivo,
          tercero: anticipo.tercero, entidad: anticipo.tercero)
        devolucion
      end
    end

    # La consulta utiliza las mismas comprobaciones históricas que la aplicación.
    def documentos(id, search:, page:, per_page:)
      anticipo = AnticipoContable.find(id)
      cliente = anticipo.tipo == 'cliente'
      columna = cliente ? :cliente_id : :suplidor_id
      scope = CabeceraFactura.where(columna => anticipo.tercero_id, tipo: cliente ? 'venta' : 'compra',
        condicion: 'Crédito', estado: true, divisa_id: anticipo.divisa_id, is_external: [false, nil], is_nota: [false, nil])
        .where('balance > 0').order(id: :desc)
      scope = scope.where('CAST(numero_factura AS text) ILIKE ?', "%#{CabeceraFactura.sanitize_sql_like(search.to_s.strip)}%") if search.present?
      total = scope.count
      per_page = per_page.to_i.clamp(1, 100)
      page = [page.to_i, 1].max
      items = scope.offset((page - 1) * per_page).limit(per_page).filter_map do |factura|
        begin
          documento!(anticipo, factura, Date.current)
          { id: factura.id, numero: factura.numero_factura, fecha: factura.fecha_equivalente.to_date,
            saldo: factura.balance.to_d.to_s('F') }
        rescue Error
          nil
        end
      end
      { items: items, total_registros: total, total_paginas: (total.to_f / per_page).ceil }
    end

    # Se revierte un movimiento completo. Para el origen se exige que no quede consumo activo.
    def revertir!(id, params, actor:)
      p = parametros(params)
      clase = p[:clase].to_s
      raise Error, 'Clase de reversa inválida.' unless %w[origen aplicacion devolucion].include?(clase)
      movimiento_id = Integer(p[:movimiento_id])
      motivo = texto!(p[:motivo], 'motivo')
      datos = datos!(p.merge(monto: 1), actor, ['revertir', id.to_s, clase, movimiento_id, motivo])
      ejecutar_idempotente!(ReversionAnticipoContable, datos) do
        anticipo = AnticipoContable.lock.find(id)
        if anticipo.nota_credito_id && clase == 'origen'
          raise Error, 'Anule la nota de crédito para revertir su saldo a favor.'
        end
        movimiento = case clase
        when 'origen'
          raise Error, 'El origen ya fue revertido.' if anticipo.reversiones.exists?(revierte_origen: true)
          raise Error, 'Revierta primero aplicaciones y devoluciones activas.' unless anticipo.saldo == anticipo.monto
          raise Error, 'Origen inválido.' unless movimiento_id == anticipo.id
          anticipo
        when 'aplicacion' then anticipo.aplicaciones.find(movimiento_id)
        when 'devolucion' then anticipo.devoluciones.find(movimiento_id)
        end
        columna = { 'origen' => :revierte_origen, 'aplicacion' => :aplicacion_anticipo_contable_id,
          'devolucion' => :devolucion_anticipo_contable_id }.fetch(clase)
        valor = clase == 'origen' ? true : movimiento.id
        raise Error, 'El movimiento ya fue revertido.' if anticipo.reversiones.exists?(columna => valor)
        raise Error, 'La fecha no puede preceder al movimiento.' if datos[:fecha] < movimiento.fecha_efectiva
        validar_fecha_ultima!(anticipo, datos[:fecha])
        PeriodoFiscal.with_open_period_for!(datos[:fecha])
        evento = case clase
        when 'origen' then "anticipo_#{anticipo.tipo}"
        when 'aplicacion' then "aplicacion_anticipo_#{anticipo.tipo}"
        when 'devolucion' then "devolucion_anticipo_#{anticipo.tipo}"
        end
        asiento = asiento_original!(evento, movimiento)
        factura = movimiento.cabecera_factura.lock! if clase == 'aplicacion'
        if factura
          unless decimal!(factura.balance) == movimiento.saldo_documento_posterior
            raise Error, 'La factura tiene movimientos posteriores; reviértalos primero.'
          end
          validar_sin_movimientos_posteriores!(factura, movimiento.fecha_efectiva, excluir: movimiento)
        end
        atributos = { anticipo_contable: anticipo, usuario: actor, fecha_efectiva: datos[:fecha], motivo: motivo,
          evidencia: datos[:evidencia], request_key: datos[:clave], request_fingerprint: datos[:huella] }
        atributos[columna] = clase == 'origen' ? true : movimiento.id
        reversion = ReversionAnticipoContable.create!(atributos)
        espejo = publicar_espejo!(asiento, reversion, datos[:fecha], actor, motivo)
        if factura
          actualizar_documento!(factura, movimiento.saldo_documento_anterior, datos[:fecha], reversion, espejo, 'reversa')
          actualizar_cliente!(anticipo, movimiento.monto, '+')
        end
        reversion
      end
    end

    private

    def parametros(params)
      params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h.with_indifferent_access : params.with_indifferent_access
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

    def ejecutar_idempotente!(modelo, datos)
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

    def tipo!(tipo)
      raise Error, 'Tipo de anticipo inválido.' unless %w[cliente suplidor].include?(tipo.to_s)
      tipo.to_s
    end

    def funcional!
      monedas = Divisa.lock.where(estado: true, is_principal: true).to_a
      raise Error, 'Debe existir una sola moneda funcional activa.' unless monedas.one?
      monedas.first
    end

    def plantilla!(evento, fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(evento, fecha).lock.to_a
      raise Error, "Configure y publique una única plantilla vigente de #{evento}." unless plantillas.one?
      plantillas.first.tap(&:validar_completa!)
    end

    def cuenta_plantilla!(plantilla, rol, grupo:, origen:, no_banco:)
      lineas = plantilla.lineas_plantillas_asientos_automaticos.select { |l| l.rol_contable_semantico == rol }
      cuenta = lineas.one? && lineas.first.cuenta_contable
      control = cuenta&.cuenta_control if cuenta
      unless cuenta && cuenta.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == origen &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == grupo && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id && (!no_banco || !CuentaContable.vinculo_bancario_existente?([cuenta.id]))
        raise Error, "Configure una cuenta auxiliar válida para #{rol}."
      end
      cuenta
    end

    def validar_disponible!(anticipo, datos)
      raise Error, 'El anticipo fue revertido.' if anticipo.reversiones.exists?(revierte_origen: true)
      raise Error, 'Solo se admite moneda funcional.' unless anticipo.divisa_id == funcional!.id
      raise Error, 'El importe supera el saldo disponible del anticipo.' if datos[:monto] > anticipo.saldo
      validar_fecha_ultima!(anticipo, datos[:fecha])
    end

    def validar_fecha_ultima!(anticipo, fecha)
      fechas = [anticipo.fecha_efectiva, anticipo.aplicaciones.maximum(:fecha_efectiva),
        anticipo.devoluciones.maximum(:fecha_efectiva), anticipo.reversiones.maximum(:fecha_efectiva)].compact
      raise Error, 'Hay movimientos posteriores; registre el movimiento en una fecha igual o posterior.' if fecha < fechas.max
    end

    def documento!(anticipo, factura, fecha)
      cliente = anticipo.tipo == 'cliente'
      tipo, tercero_col, evento, rol = cliente ? ['venta', :cliente_id, 'factura_venta_credito', 'cuenta_por_cobrar'] :
        ['compra', :suplidor_id, 'factura_compra', 'cuenta_por_pagar']
      unless factura.estado? && factura.tipo.to_s.downcase == tipo && factura.condicion.to_s.casecmp('Crédito').zero? &&
          factura.public_send(tercero_col) == anticipo.tercero_id && factura.divisa_id == anticipo.divisa_id &&
          !factura.is_external? && !factura.is_nota? && factura.fecha_equivalente.to_date <= fecha
        raise Error, 'Seleccione una factura a crédito local, del mismo tercero y moneda, anterior a la aplicación.'
      end
      validar_notas!(factura) unless factura.es_apertura_auxiliar?
      if factura.es_apertura_auxiliar?
        doc = AperturaAuxiliarDocumento.find_by(cabecera_factura_id: factura.id)
        raise Error, 'La apertura no conserva una cuenta histórica válida.' unless doc&.aprobado? && doc.divisa_id == doc.divisa_funcional_id &&
          doc.entidad_type == anticipo.tercero_type && doc.entidad_id == anticipo.tercero_id
        detalle = doc.apertura_contable_linea.detalle_asiento_contable
      else
        asiento = asiento_original!(evento, factura)
        detalle = detalle_rol!(asiento, rol)
      end
      cuenta = detalle.cuenta_contable_auxiliar
      lado = cliente ? detalle.valor_debito : detalle.valor_credito
      otro = cliente ? detalle.valor_credito : detalle.valor_debito
      rol_valido = factura.es_apertura_auxiliar? ? (doc.tipo == (cliente ? 'cxc' : 'cxp') &&
        doc.saldo[:divisa] == factura.balance.to_d && doc.saldo[:funcional] == factura.balance.to_d) : detalle.rol_contable == rol
      tercero_valido = if factura.es_apertura_auxiliar?
        doc.entidad_type == anticipo.tercero_type && doc.entidad_id == anticipo.tercero_id &&
          (detalle.entidad_id.nil? || (detalle.entidad_type == anticipo.tercero_type && detalle.entidad_id == anticipo.tercero_id))
      else
        detalle.tercero_type == anticipo.tercero_type && detalle.tercero_id == anticipo.tercero_id
      end
      unless rol_valido && tercero_valido &&
          lado.to_d.positive? && otro.nil? && cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' &&
          cuenta.origen == (cliente ? 'D' : 'C') && cuenta.grupo_cuenta&.grupo.to_i == (cliente ? 1 : 2)
        raise Error, 'La factura no conserva una cuenta histórica válida para este tercero.'
      end
      detalle
    end

    def validar_notas!(factura)
      tipos = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
      pendientes = Inventario::IdempotencyRequest.where(entity_type: 'nota', action: 'create')
        .where("response_payload->>'state' IN (?)", %w[prepared submitted retrying accepted_pending_apply uncertain]).select(:record_id)
      notas = FacturaAplicada.joins(:nota).where(cabecera_factura_id: factura.id, notas: { tipo_factura_id: tipos })
      raise Error, 'La factura tiene notas de crédito activas o pendientes; resuélvalas primero.' if
        notas.where('notas.estado = TRUE OR notas.id IN (?)', pendientes).exists?
    end

    def validar_sin_movimientos_posteriores!(factura, fecha, excluir: nil)
      ops = AplicacionAnticipoContable.where(cabecera_factura_id: factura.id).where('fecha_efectiva > ?', fecha)
      ops = ops.where.not(id: excluir.id) if excluir.is_a?(AplicacionAnticipoContable)
      if ops.exists? || DetalleRecibo.joins(:recibos_ingreso).where(cabecera_factura_id: factura.id,
          recibos_ingresos: { estado: true }).where('recibos_ingresos.fecha_equivalente::date > ?', fecha).exists? ||
          PagoFacturaDetalle.joins(:pago_factura).where(cabecera_factura_id: factura.id,
            pago_facturas: { estado: true }).where('pago_facturas.fecha_equivalente::date > ?', fecha).exists?
        raise Error, 'La factura tiene movimientos posteriores a la fecha indicada.'
      end
    end

    def origen_anticipo!(anticipo)
      if anticipo.nota_credito_id
        asiento = asiento_original!('nota_credito_venta_contado', anticipo.nota_credito)
        detalle = detalle_rol!(asiento, 'saldo_favor_cliente')
      else
        asiento = asiento_original!("anticipo_#{anticipo.tipo}", anticipo)
        detalle = detalle_rol!(asiento, "anticipo_#{anticipo.tipo}")
      end
      monto = anticipo.tipo == 'cliente' ? detalle.valor_credito : detalle.valor_debito
      unless detalle.cuenta_contable_auxiliar_id == anticipo.cuenta_contable_anticipo_id && monto.to_d == anticipo.monto &&
          detalle.tercero_type == anticipo.tercero_type && detalle.tercero_id == anticipo.tercero_id
        raise Error, 'La cuenta histórica no coincide con el anticipo.'
      end
      detalle
    end

    def asiento_original!(evento, origen)
      registro = ContabilizacionAutomatica.find_by(evento_key: evento, origen_type: origen.class.name,
        origen_id: origen.id, revision: 1, estado: 'procesada')
      asiento = registro&.cabeza_asiento_contable
      raise Error, 'No existe un asiento histórico validado para el movimiento.' unless registro&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      asiento
    end

    def detalle_rol!(asiento, rol)
      lineas = asiento.detalles_asientos_contables.where(rol_contable: rol).to_a
      raise Error, "El asiento no conserva una única línea de #{rol}." unless lineas.one?
      lineas.first
    end

    def publicar!(plantilla, evento, origen, fecha, monto, actor, contexto)
      propuesta = AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha, evento_key: evento,
        origen_type: origen.class.name, origen_id: origen.id, revision: 1, importes: { monto_anticipo: monto }, contexto: contexto)
      asiento = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "#{evento} ##{origen.id}")
      raise Error, 'El asiento no quedó validado.' unless asiento.estado? && asiento.is_validated?
      asiento
    end

    def publicar_espejo!(original, reversion, fecha, actor, motivo)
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
          origen_type: reversion.class.name, origen_id: reversion.id,
          origen_detalle_type: d.origen_detalle_type, origen_detalle_id: d.origen_detalle_id }
      end
      raise Error, 'El asiento histórico no tiene dos líneas.' unless lineas.length == 2
      evento = ContabilizacionAutomatica.find_by!(cabeza_asiento_contable_id: original.id)
      identidad = { evento_key: "reversa_#{evento.evento_key}", origen_type: reversion.class.name, origen_id: reversion.id, revision: 1 }
      total_debito = lineas.sum(0.to_d) { |l| l[:valor_debito].to_d }
      total_credito = lineas.sum(0.to_d) { |l| l[:valor_credito].to_d }
      propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
        fecha: fecha, lineas: lineas, total_debito: total_debito, total_credito: total_credito)
      propuesta[:idempotency_key] = AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Reversa anticipo: #{motivo}"[0, 255])
    end

    def actualizar_documento!(factura, saldo, fecha, origen, asiento, evento)
      atributos = { balance: saldo, pagada: saldo.zero?, fecha_completada: saldo.zero? ? fecha : nil }
      if factura.es_apertura_auxiliar?
        doc = AperturaAuxiliarDocumento.find_by!(cabecera_factura_id: factura.id)
        rol = doc.tipo == 'cxc' ? 'cuenta_por_cobrar' : 'cuenta_por_pagar'
        detalle = detalle_rol!(asiento, rol)
        anterior = if evento == 'reversa'
          doc.apertura_auxiliar_aplicaciones.find_by!(origen_type: 'AplicacionAnticipoContable',
            origen_id: origen.aplicacion_anticipo_contable_id, evento: 'liquidacion')
        end
        monto = evento == 'reversa' ? anterior.importe_divisa : origen.monto
        doc.apertura_auxiliar_aplicaciones.create!(origen: origen, detalle_asiento_contable: detalle, evento: evento,
          aplicacion_origen: anterior, importe_divisa: monto, importe_funcional: monto, fecha_operacion: fecha)
        factura.actualizar_saldo_apertura_auxiliar!(atributos)
      else
        factura.update!(atributos)
      end
    end

    def actualizar_cliente!(anticipo, monto, operacion)
      return unless anticipo.tipo == 'cliente'
      r = Cliente.calculate_balance_cliente(anticipo.tercero_id, monto.to_f, operacion)
      raise Error, r.get_msgs.to_a.join(' ') unless r.status_valid
    end

    def decimal!(value)
      n = BigDecimal(value.to_s)
      raise Error, 'El importe debe ser finito y tener como máximo dos decimales.' unless n.finite? && n == n.round(2)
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
