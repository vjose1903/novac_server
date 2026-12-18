require 'bigdecimal'

module Inventario
  class RecepcionesCompra
    class Error < StandardError; end

    def listar(suplidor_id: nil, articulo_id: nil, disponibles: false)
      scope = RecepcionCompra.includes(:suplidor, :detalles, :reversion).order(id: :desc)
      scope = scope.where(suplidor_id: suplidor_id) if suplidor_id.present?
      scope = scope.joins(:detalles).where(recepciones_compras_detalles: { articulo_id: articulo_id }).distinct if articulo_id.present?
      scope = scope.where.missing(:reversion) if disponibles
      scope.limit(100).map { |r| serializar(r) }
    end

    def serializar(recepcion)
      { id: recepcion.id, suplidor_id: recepcion.suplidor_id, suplidor: recepcion.suplidor.nombre,
        fecha_efectiva: recepcion.fecha_efectiva, motivo: recepcion.motivo, revertida: recepcion.reversion.present?,
        detalles: recepcion.detalles.order(:id).map do |d|
          asignacion = asignacion_activa(d)
          { id: d.id, articulo_id: d.articulo_id, articulo: d.articulo.nombre, cantidad_base: d.cantidad_base,
            costo_unitario_funcional: d.costo_unitario_funcional, valor_funcional: d.valor_funcional,
            cabecera_factura_id: asignacion&.detalle_factura&.cabecera_factura_id }
        end }
    end

    def crear!(atributos:, actor:)
      RecepcionCompra.transaction do
        Inventario::Ledger.lock!
        exigir_habilitacion!(actor)
        fecha = fecha!(atributos[:fecha_efectiva])
        motivo = texto!(atributos[:motivo], 'El motivo es obligatorio.')
        key = texto!(atributos[:request_key], 'La clave de solicitud es obligatoria.', 128)
        filas = Array(atributos[:detalles]).map do |d|
          d = d.to_h.symbolize_keys
          { articulo_id: Integer(d[:articulo_id]), cantidad_base: decimal!(d[:cantidad_base], 12),
            costo_unitario_funcional: decimal!(d[:costo_unitario_funcional], 10) }
        end
        raise Error, 'Indique artículos distintos con cantidad y costo positivos.' unless filas.any? && filas.length <= 100 &&
          filas.map { |d| d[:articulo_id] }.uniq.length == filas.length &&
          filas.all? { |d| d[:cantidad_base].positive? && d[:costo_unitario_funcional].positive? }
        suplidor = Suplidor.lock.find_by(id: atributos[:suplidor_id], estado: true)
        raise Error, 'Seleccione un suplidor activo.' unless suplidor
        moneda = Divisa.where(estado: true, is_principal: true).to_a
        raise Error, 'La recepción requiere una única moneda funcional DOP activa.' unless moneda.one? && moneda.first.code.to_s.upcase == 'DOP'
        huella = Ledger.fingerprint(fecha: fecha, motivo: motivo, suplidor_id: suplidor.id, detalles: filas, actor_id: actor.id)
        existente = RecepcionCompra.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        PeriodoFiscal.with_open_period_for!(fecha)
        plantilla = plantilla!('recepcion_compra', fecha)
        recepcion = RecepcionCompra.create!(suplidor: suplidor, user: actor, fecha_efectiva: fecha, motivo: motivo,
          request_key: key, request_fingerprint: huella)
        importes = {}
        filas.each do |fila|
          articulo = Articulo.lock.find_by(id: fila[:articulo_id], estado: true)
          raise Error, 'El artículo debe estar activo y manejar inventario.' unless articulo && MovimientoFisico.inventariable?(articulo)
          begin
            RegularizadorFaltantesPorCompra.new.exigir_sin_faltantes_pendientes!(articulo)
          rescue RegularizadorFaltantesPorCompra::Error => error
            raise Error, error.message
          end
          valor = (fila[:cantidad_base] * fila[:costo_unitario_funcional]).round(8, BigDecimal::ROUND_HALF_UP)
          raise Error, 'El valor debe ser positivo y exacto a seis decimales para el mayor.' unless valor.positive? && valor == valor.round(6)
          detalle = recepcion.detalles.create!(articulo: articulo, cantidad_base: fila[:cantidad_base],
            costo_unitario_funcional: fila[:costo_unitario_funcional], valor_funcional: valor)
          wac = LedgerValorizado.registrar!(articulo: articulo, origen: recepcion, origen_detalle: detalle,
            direccion: 'entrada', tipo: 'recepcion_compra', fecha_efectiva: fecha, cantidad_base: detalle.cantidad_base,
            costo_unitario_funcional: detalle.costo_unitario_funcional, actor: actor,
            request_key: "recepcion-compra-wac:#{detalle.id}").movimiento
          raise Error, 'El costo WAC no coincide con la recepción.' unless wac.valor_funcional.to_d == valor
          fisico!(recepcion, detalle, articulo, '+', fecha, actor, 'recepcion_compra', "recepcion-compra-fisico:#{detalle.id}")
          importes["RecepcionCompraDetalle:#{detalle.id}"] = { valor_funcional: valor }
        end
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha,
          evento_key: 'recepcion_compra', origen_type: 'RecepcionCompra', origen_id: recepcion.id, revision: 1,
          importes: {}, importes_por_detalle: importes, contexto: { recepcion_compra: recepcion, detalles: recepcion.detalles.order(:id).to_a,
            tercero: suplidor, entidad: suplidor })
        publicar!(propuesta, actor, "Recepción de compra ##{recepcion.id}")
        recepcion
      end
    rescue StandardError => error
      traducir!(error)
    end

    # Runs inside the invoice creation transaction, after detail persistence and before posting.
    def vincular_factura!(factura, payloads)
      return false unless Array(payloads).any? { |p| p[:recepcion_compra_detalle_id].present? || p['recepcion_compra_detalle_id'].present? }
      exigir_habilitacion!(factura.user)
      raise Error, 'La factura desde recepción debe ser compra local a crédito sin impuestos, descuentos ni cargos.' unless
        factura.tipo.to_s.casecmp('compra').zero? && factura.condicion.to_s.casecmp('crédito').zero? &&
        factura.divisa&.is_principal && factura.divisa&.estado && factura.divisa.code.to_s.upcase == 'DOP' && factura.tasa_aplicada.to_d == 1 &&
        factura.serie != SerieFactura.electronica && !factura.is_external && !factura.is_adelantada? &&
        factura.pre_factura.blank? && factura.cotizacion.blank? && factura.is_nota != true &&
        factura.itbis.to_d.zero? && factura.descuento.to_d.zero? && factura.cargo_indirecto_total_divisa.to_d.zero?
      detalles = factura.detalle_facturas.order(:id).to_a
      raise Error, 'Todas las líneas deben vincular una recepción completa.' unless detalles.length == payloads.length
      entradas = payloads.map do |p|
        { articulo_id: p[:articulo_id] || p['articulo_id'],
          recepcion_compra_detalle_id: p[:recepcion_compra_detalle_id] || p['recepcion_compra_detalle_id'] }
      end
      ids = entradas.map { |p| p[:recepcion_compra_detalle_id].to_s }
      raise Error, 'Seleccione una recepción distinta por línea.' if ids.any?(&:blank?) || ids.uniq.length != ids.length
      articulos = entradas.map { |p| p[:articulo_id].to_s }
      raise Error, 'Use una sola línea por artículo al facturar recepciones.' unless articulos.uniq.length == articulos.length &&
        detalles.map { |d| d.articulo_id.to_s }.sort == articulos.sort
      detalles.each do |detalle|
        entrada = entradas.find { |p| p[:articulo_id].to_s == detalle.articulo_id.to_s }
        recepcion_detalle = RecepcionCompraDetalle.lock.find_by(id: entrada[:recepcion_compra_detalle_id])
        raise Error, 'No se encontró la recepción indicada.' unless recepcion_detalle
        recepcion = recepcion_detalle.recepcion_compra
        raise Error, 'La recepción fue revertida, pertenece a otro suplidor o es posterior a la factura.' unless
          recepcion.reversion.blank? && recepcion.suplidor_id == factura.suplidor_id && recepcion.fecha_efectiva <= factura.fecha_equivalente.to_date
        raise Error, 'La línea ya se facturó.' if asignacion_activa(recepcion_detalle)
        wac = MovimientoInventarioValorizado.find_by(origen: recepcion, origen_detalle: recepcion_detalle, tipo: 'recepcion_compra')
        raise Error, 'La recepción no conserva su WAC activo.' unless wac && wac.reverso.blank?
        posting = ContabilizacionAutomatica.find_by(evento_key: 'recepcion_compra', origen_type: 'RecepcionCompra', origen_id: recepcion.id, revision: 1, estado: 'procesada')
        asiento = posting&.cabeza_asiento_contable
        lineas = asiento&.detalles_asientos_contables&.where(origen_detalle_type: 'RecepcionCompraDetalle',
          origen_detalle_id: recepcion_detalle.id, rol_contable: 'mercancia_recibida_no_facturada')&.to_a || []
        linea = lineas.first
        raise Error, 'La recepción requiere un asiento validado con una única contrapartida histórica.' unless
          posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && lineas.one? &&
          linea.valor_credito.to_d == wac.valor_funcional.to_d && linea.valor_debito.to_d.zero?
        base = (detalle.costo.to_d * detalle.cantidad.to_d).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'La cantidad, artículo o importe de factura difiere de la recepción.' unless
          detalle.articulo_id == recepcion_detalle.articulo_id && detalle.cantidad_en_unidades.to_d == recepcion_detalle.cantidad_base.to_d &&
          detalle.itbis.to_d.zero? && detalle.descuento_valor.to_d.zero? && !detalle.es_cargo_indirecto? &&
          base == wac.valor_funcional.to_d && detalle.total.to_d == base
        AsignacionRecepcionCompra.create!(recepcion_compra_detalle: recepcion_detalle, detalle_factura: detalle,
          detalle_asiento_recepcion: linea, cuenta_contable_recepcion_id: linea.cuenta_contable_auxiliar_id, valor_funcional: base)
      end
      raise Error, 'El total de factura difiere de las recepciones asignadas.' unless
        detalles.sum(0.to_d) { |d| d.asignacion_recepcion_compra.valor_funcional.to_d } == factura.total_factura.to_d
      true
    end

    def contabilizar_factura!(factura)
      detalles = factura.detalle_facturas.order(:id).to_a
      asignaciones = detalles.map(&:asignacion_recepcion_compra)
      raise Error, 'La factura requiere asignación completa a recepción.' if asignaciones.empty? || asignaciones.any?(&:nil?)
      fecha = factura.fecha_equivalente.to_date
      plantilla = plantilla!('factura_compra_desde_recepcion', fecha)
      importes = detalles.to_h do |d|
        ["DetalleFactura:#{d.id}", { valor_funcional: d.asignacion_recepcion_compra.valor_funcional }]
      end
      propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(plantilla: plantilla, fecha: fecha,
        evento_key: 'factura_compra_desde_recepcion', origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1,
        importes: { total: factura.total_factura }, importes_por_detalle: importes,
        contexto: { factura_origen: factura, tercero: factura.suplidor, entidad: factura.suplidor, detalles: detalles })
      publicar!(propuesta, factura.user, "Factura de compra desde recepción ##{factura.id}")
    end

    def revertir!(recepcion:, atributos:, actor:)
      RecepcionCompra.transaction do
        Ledger.lock!
        exigir_habilitacion!(actor)
        recepcion.lock!
        fecha, motivo, key, huella = datos_reversa!(atributos, actor, recepcion.id, 'recepcion')
        existente = ReversionRecepcionCompra.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de reversa corresponde a otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        raise Error, 'La recepción ya fue revertida o tiene líneas facturadas.' if
          recepcion.reversion.present? || recepcion.detalles.any? { |d| asignacion_activa(d) }
        validar_fecha_reversa!(fecha, recepcion.fecha_efectiva)
        detalles = recepcion.detalles.includes(:articulo).order(:articulo_id).to_a
        fuentes = detalles.map do |d|
          wac = MovimientoInventarioValorizado.lock.find_by(origen: recepcion, origen_detalle: d, tipo: 'recepcion_compra')
          fisicos = MovimientosInventario.where(origen_type: 'RecepcionCompra', origen_id: recepcion.id,
            origen_detalle_type: 'RecepcionCompraDetalle', origen_detalle_id: d.id, evento: 'recepcion_compra').lock.to_a
          ultimo = MovimientoInventarioValorizado.where(articulo_id: d.articulo_id).order(:fecha_efectiva, :id).last
          raise Error, 'La recepción ya tuvo movimientos posteriores o no conserva evidencia física y WAC exacta.' unless
            wac && wac.reverso.blank? && ultimo == wac && fisicos.one? && fisicos.first.reversa.blank? &&
              fisicos.first.articulo_id == d.articulo_id && fisicos.first.cantidad_en_unidades.to_d == d.cantidad_base.to_d &&
              wac.valor_funcional.to_d == d.valor_funcional.to_d
          [d, wac, fisicos.first]
        end
        posting = posting!('recepcion_compra', recepcion)
        reversion = ReversionRecepcionCompra.create!(recepcion_compra: recepcion, user: actor, fecha_efectiva: fecha,
          motivo: motivo, request_key: key, request_fingerprint: huella)
        fuentes.each do |d, wac, fisico|
          LedgerValorizado.registrar!(articulo: d.articulo, origen: recepcion, origen_detalle: d, direccion: 'salida', tipo: 'reversa',
            fecha_efectiva: fecha, cantidad_base: d.cantidad_base, costo_unitario_funcional: wac.costo_unitario_funcional,
            reversa_de: wac, actor: actor, request_key: "recepcion-compra-reversa-wac:#{reversion.id}:#{d.id}")
          fisico!(recepcion, d, d.articulo, '-', fecha, actor, 'recepcion_compra_reversa',
            "recepcion-compra-reversa-fisico:#{reversion.id}:#{d.id}", reversa_de: fisico)
        end
        reversar_asiento!(posting, reversion, 'recepcion_compra_reversa', fecha, actor, motivo)
        reversion
      end
    rescue StandardError => error
      traducir!(error)
    end

    def revertir_factura!(factura:, atributos:, actor:)
      CabeceraFactura.transaction do
        Ledger.lock!
        exigir_habilitacion!(actor)
        factura.lock!
        fecha, motivo, key, huella = datos_reversa!(atributos, actor, factura.id, 'factura')
        existente = ReversionFacturaRecepcionCompra.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de reversa corresponde a otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        asignaciones = factura.detalle_facturas.includes(:asignacion_recepcion_compra).map(&:asignacion_recepcion_compra)
        raise Error, 'La factura no conserva asignaciones activas completas.' if !factura.estado? || asignaciones.empty? || asignaciones.any?(&:nil?) ||
          ReversionFacturaRecepcionCompra.exists?(cabecera_factura_id: factura.id)
        validar_pagos_revertidos!(factura)
        validar_notas_revertidas!(factura)
        if factura.balance.to_d != factura.total_factura.to_d || factura.detalle_recibos.exists? ||
            factura.metodos_de_pago.exists? || factura.facturas_aplicadas.exists? ||
            AplicacionAnticipoContable.exists?(cabecera_factura_id: factura.id) || RetencionAplicadaContable.exists?(cabecera_factura_id: factura.id) ||
            AjusteCobroContable.exists?(cabecera_factura_id: factura.id)
          raise Error, 'La factura tiene pagos, notas u otras aplicaciones; no se puede revertir por esta vía.'
        end
        validar_fecha_reversa!(fecha, factura.fecha_equivalente.to_date)
        posting = posting!('factura_compra_desde_recepcion', factura)
        reversion = ReversionFacturaRecepcionCompra.create!(cabecera_factura: factura, user: actor, fecha_efectiva: fecha,
          motivo: motivo, request_key: key, request_fingerprint: huella)
        reversar_asiento!(posting, reversion, 'factura_compra_desde_recepcion_reversa', fecha, actor, motivo)
        factura.revertir_factura_desde_recepcion!(reversion)
        reversion
      end
    rescue StandardError => error
      traducir!(error)
    end

    private

    # Un pago revertido conserva sus aplicaciones. Solo se acepta si el asiento
    # compensatorio íntegro y la aplicación histórica pueden verificarse.
    def validar_pagos_revertidos!(factura)
      factura.pago_factura_detalles.order(:id).lock.each do |detalle|
        pago = PagoFactura.lock.find(detalle.pago_factura_id)
        reversa = ReversionPagoContable.find_by(pago_factura_id: pago.id)
        original = reversa&.contabilizacion_original
        evento = original&.evento_key
        salida = { 'pago_suplidor_cheque' => 'pago_suplidor_contable_reversa',
          'pago_suplidor_local_mixto' => 'pago_suplidor_local_mixto_reversa' }[evento]
        asiento = original&.cabeza_asiento_contable
        espejo = reversa&.cabeza_asiento_reverso
        posting_reversa = reversa && ContabilizacionAutomatica.find_by(evento_key: salida,
          origen_type: 'ReversionPagoContable', origen_id: reversa.id, revision: 1, estado: 'procesada')
        valido = !pago.estado? && salida && original&.procesada_historicamente? &&
          original.origen_type == 'PagoFactura' && original.origen_id.to_s == pago.id.to_s &&
          asiento&.estado? && asiento.is_validated? && espejo&.estado? && espejo.is_validated? &&
          posting_reversa&.procesada_historicamente? && posting_reversa.cabeza_asiento_contable_id == espejo.id &&
          reversa.fecha_efectiva.to_date >= pago.fecha_equivalente.to_date
        raise Error, 'La factura tiene un pago sin reversa contable íntegra verificable.' unless valido

        lineas = asiento.detalles_asientos_contables.order(:id).to_a
        reversas = espejo.detalles_asientos_contables.order(:id).to_a
        cxp = lineas.select { |l| l.rol_contable == 'cuenta_por_pagar' && l.origen_detalle_type == 'PagoFacturaDetalle' && l.origen_detalle_id == detalle.id }
        identidades = lineas.all? { |l| l.origen_type == 'PagoFactura' && l.origen_id.to_s == pago.id.to_s } &&
          reversas.all? { |l| l.origen_type == 'ReversionPagoContable' && l.origen_id.to_s == reversa.id.to_s }
        unless identidades && cxp.any? && cxp.all? { |l| l.tercero_type == 'Suplidor' && l.tercero_id == factura.suplidor_id && l.valor_credito.to_d.zero? } &&
            cxp.sum { |l| l.valor_debito.to_d } == detalle.deposito.to_d &&
            firmas_pago(lineas, invertir: true) == firmas_pago(reversas)
          raise Error, 'La reversa del pago no espejea sus líneas y aplicación histórica.'
        end
      end
    end

    def firmas_pago(lineas, invertir: false)
      lineas.map do |l|
        debito, credito = l.valor_debito.to_d, l.valor_credito.to_d
        [l.cuenta_contable_auxiliar_id, l.cuenta_contable_control_id, invertir ? credito : debito,
          invertir ? debito : credito, l.rol_contable.to_s, l.tercero_type.to_s, l.tercero_id.to_s,
          l.entidad_type.to_s, l.entidad_id.to_s, l.cuenta_comun, l.forma_pago.to_s,
          l.origen_detalle_type.to_s, l.origen_detalle_id.to_s]
      end.sort_by(&:to_json)
    end

    def validar_notas_revertidas!(factura)
      factura.notas_credito_compras.order(:id).lock.each do |nota|
        reversa = nota.reversion_local
        raise Error, 'La factura tiene una nota sin reversa contable verificable.' unless reversa && reversa.valid?
      end
    end

    def asignacion_activa(detalle)
      detalle.asignaciones.where.not(detalle_factura_id: DetalleFactura.where(cabecera_factura_id:
        ReversionFacturaRecepcionCompra.select(:cabecera_factura_id)).select(:id)).first
    end

    def posting!(evento, origen)
      posting = ContabilizacionAutomatica.find_by(evento_key: evento, origen_type: origen.class.name, origen_id: origen.id,
        revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      raise Error, 'El asiento histórico no está procesado y validado.' unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      posting
    end

    def reversar_asiento!(posting, reversion, evento, fecha, actor, motivo)
      lineas = posting.cabeza_asiento_contable.detalles_asientos_contables.order(:id).map.with_index do |d, i|
        { orden: i + 1, concepto: "Reversa: #{motivo}"[0, 255], cuenta_contable_auxiliar_id: d.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: d.cuenta_contable_control_id, valor_debito: d.valor_credito, valor_credito: d.valor_debito,
          cuenta_comun: d.cuenta_comun, tercero_type: d.tercero_type, tercero_id: d.tercero_id,
          entidad_type: d.entidad_type, entidad_id: d.entidad_id, rol_contable: d.rol_contable,
          origen_type: reversion.class.name, origen_id: reversion.id, origen_detalle_type: reversion.class.name, origen_detalle_id: reversion.id }
      end
      identidad = { evento_key: evento, origen_type: reversion.class.name, origen_id: reversion.id, revision: 1 }
      propuesta = identidad.merge(plantilla_key: posting.plantilla_key, plantilla_version: posting.plantilla_version,
        fecha: fecha, lineas: lineas, total_debito: lineas.sum { |l| l[:valor_debito].to_d }, total_credito: lineas.sum { |l| l[:valor_credito].to_d })
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      publicar!(propuesta, actor, motivo)
    end

    def datos_reversa!(atributos, actor, id, tipo)
      fecha = fecha!(atributos[:fecha_efectiva])
      motivo = texto!(atributos[:motivo], 'El motivo es obligatorio.')
      key = texto!(atributos[:request_key], 'La clave de reversa es obligatoria.', 128)
      [fecha, motivo, key, Ledger.fingerprint(tipo: tipo, id: id, fecha: fecha, motivo: motivo, key: key, actor: actor.id)]
    end

    def validar_fecha_reversa!(fecha, origen)
      raise Error, 'La reversa no puede ser anterior al origen.' if fecha < origen.to_date
      PeriodoFiscal.with_open_period_for!(fecha)
    end

    def exigir_habilitacion!(actor)
      raise Error, 'La recepción previa a factura está cerrada para uso productivo.' unless RecepcionCompra.habilitada?
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.persisted?
    end

    def plantilla!(key, fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(key, fecha).limit(2).to_a
      raise Error, "Configure una única plantilla vigente para #{key}." unless plantillas.one?
      plantillas.first
    end

    def publicar!(propuesta, actor, comentario)
      Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id, comentario: comentario)
    end

    def fisico!(recepcion, detalle, articulo, operador, fecha, actor, evento, key, reversa_de: nil)
      resultado = MovimientoFisico.aplicar(movimiento: { 'articulo_id' => articulo.id, 'cantidad_en_unidades' => detalle.cantidad_base,
        'cantidad' => detalle.cantidad_base, 'medida' => articulo.medida || 'Unidad', 'motivo' => recepcion.motivo },
        operador: operador, fecha_movimiento: fecha, accion: 'movimiento', padre: nil, origen: recepcion, detalle_origen: detalle,
        actor: actor, evento: evento, reversa_de: reversa_de, request_key: key,
        request_fingerprint: Ledger.fingerprint(key: key, recepcion_id: recepcion.id, detalle_id: detalle.id, fecha: fecha))
      raise Error, resultado.get_msgs.to_a.to_sentence.presence || 'No se pudo registrar el movimiento físico.' unless resultado.status_valid
      resultado.get_data
    end

    def fecha!(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      raise Error, 'La fecha debe usar el formato AAAA-MM-DD.'
    end

    def texto!(value, message, limit = 1000)
      text = value.to_s.strip
      raise Error, message if text.blank? || text.length > limit
      text
    end

    def decimal!(value, scale)
      number = BigDecimal(value.to_s)
      raise Error, 'La cantidad o costo no es válido.' unless number.finite? && number == number.round(scale) && number >= 0 && number < 10**14
      number
    rescue ArgumentError, TypeError
      raise Error, 'La cantidad o costo no es válido.'
    end

    def traducir!(error)
      raise error if error.is_a?(Error)
      raise Error, error.message if error.is_a?(ActiveRecord::RecordInvalid) || error.is_a?(LedgerValorizado::Error) ||
        error.is_a?(MovimientoFisico::Error) || error.is_a?(PeriodoFiscal::PeriodoCerradoError) ||
        error.is_a?(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) ||
        error.is_a?(Contabilidad::AsientosAutomaticos::CuentaNoResueltaError) ||
        error.is_a?(Contabilidad::AsientosAutomaticos::ErrorPersistencia) || error.is_a?(ArgumentError)
      raise error
    end
  end
end
