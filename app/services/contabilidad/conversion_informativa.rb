module Contabilidad
  class ConversionInformativa
    class Error < StandardError; end

    def self.electronica_habilitada?
      ENV.fetch('NOVAC_CONVERSION_INFORMATIVA_ELECTRONICA_HABILITADA', 'false') == 'true'
    end

    def self.configurar!(atributos:, actor:)
      raise Error, 'Se requiere un usuario activo.' unless actor&.id && User.exists?(id: actor.id, estado: true)
      fecha = Date.iso8601(atributos.fetch(:vigente_desde).to_s)
      raise Error, 'La vigencia debe comenzar el primer día del mes actual o posterior.' unless fecha.day == 1 && fecha >= Date.current.beginning_of_month
      ConfiguracionConversionInformativa.transaction do
        AdvisoryLock.acquire!('configuracion-conversion-informativa')
        anterior = ConfiguracionConversionInformativa.order(version: :desc).first
        raise Error, 'La vigencia debe ser posterior a la última versión.' if anterior && fecha <= anterior.vigente_desde
        ConfiguracionConversionInformativa.create!(atributos.merge(vigente_desde: fecha, actor: actor, version: anterior&.version.to_i + 1))
      end
    rescue KeyError, Date::Error, ActiveRecord::RecordInvalid => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : 'Configuración inválida.'
    end

    def self.preparar!(params)
      p = (params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h).with_indifferent_access
      ids = [p[:pre_factura], p[:cotizacion]].compact.reject(&:blank?)
      return nil if ids.empty?
      raise Error, 'Seleccione un único origen válido.' unless ids.one? && ids.first.to_s.match?(/\A[1-9]\d*\z/)
      unless p[:serie].to_s == SerieFactura.normal ||
          (p[:serie].to_s == SerieFactura.electronica && electronica_habilitada? &&
            p[:condicion].to_s == 'Crédito' && !Array(p[:detalle_facturas]).any? { |d| Array(d[:asignaciones_conduces]).any? })
        raise Error, 'La conversión electrónica requiere un reconocimiento fiscal habilitado para venta local a crédito sin conduces.'
      end
      raise Error, 'Solo se admite una venta normal sin vínculos adicionales.' unless p[:tipo].to_s.casecmp('venta').zero? &&
        !ActiveModel::Type::Boolean.new.cast(p[:is_adelantada]) && !ActiveModel::Type::Boolean.new.cast(p[:is_nota]) &&
        !ActiveModel::Type::Boolean.new.cast(p[:is_viaje]) && !ActiveModel::Type::Boolean.new.cast(p[:is_external])
      fecha = p[:fecha_equivalente].present? ? Date.parse(p[:fecha_equivalente].to_s) : Date.current
      AdvisoryLock.acquire!('configuracion-conversion-informativa')
      config = ConfiguracionConversionInformativa.vigente(fecha)
      raise Error, 'Configure una política vigente de conversión informativa.' unless config&.tratamiento == 'conservar_origen_sin_efectos'
      origen = CabeceraFactura.lock.find_by(id: ids.first)
      tipo = p[:pre_factura].present? ? 'pre_venta' : 'cotizacion'
      unless origen && origen.estado? && origen.tipo.to_s.downcase == tipo && !origen.is_nota? && !origen.is_adelantada? &&
          !origen.is_viaje? && !origen.is_external? && origen.pre_factura.blank? && origen.cotizacion.blank? &&
          origen.serie != SerieFactura.electronica && origen.cliente_id.present? &&
          origen.cliente_id.to_s == p[:cliente_id].to_s && origen.fecha_equivalente.present? &&
          origen.fecha_equivalente.to_date <= fecha && origen.divisa&.is_principal? &&
          (p[:divisa_id].blank? || p[:divisa_id].to_s == origen.divisa_id.to_s) &&
          !::ConversionInformativa.exists?(origen_id: origen.id) &&
          !ReservaConversionInformativa.exists?(origen_id: origen.id, estado: 'pendiente') && !origen.detalle_recibos.exists? &&
          !origen.metodos_de_pago.exists? &&
          !MovimientosInventario.exists?(origen_type: 'CabeceraFactura', origen_id: origen.id) &&
          !MovimientosInventario.exists?(origen_detalle_type: 'DetalleFactura', origen_detalle_id: origen.detalle_facturas.select(:id)) &&
          !MovimientoInventarioValorizado.exists?(origen_type: 'CabeceraFactura', origen_id: origen.id) &&
          !ContabilizacionAutomatica.exists?(origen_type: 'CabeceraFactura', origen_id: origen.id, estado: 'procesada') &&
          !MovimientoInventarioValorizado.exists?(origen_type: 'CabeceraFactura', origen_id: origen.id) &&
          !DocumentReference.exists?(document_origin_type: 'CabeceraFactura', document_origin_id: origen.id) &&
          !DocumentReference.exists?(document_referenced_type: 'CabeceraFactura', document_referenced_id: origen.id)
        raise Error, 'El origen debe ser una cotización o preventa activa sin efectos, pagos ni conversiones previas.'
      end
      { origen: origen, config: config }
    rescue Date::Error, ArgumentError
      raise Error, 'La fecha de conversión es inválida.'
    end

    def self.registrar!(contexto, destino, actor)
      origen, config = contexto.values_at(:origen, :config)
      raise Error, 'El autor de la conversión no es válido.' unless actor&.id && User.exists?(id: actor.id, estado: true)
      lineas = lambda do |factura|
        factura.detalle_facturas.order(:id).map do |d|
          [d.articulo_id, d.unidad, d.cantidad_en_unidades.to_d, d.total.to_d, d.itbis.to_d, d.precio.to_d]
        end.sort_by { |l| l.map(&:to_s) }
      end
      unless origen.total_factura.to_d == destino.total_factura.to_d && origen.itbis.to_d == destino.itbis.to_d &&
          origen.descuento.to_d == destino.descuento.to_d && lineas.call(origen).any? && lineas.call(origen) == lineas.call(destino)
        raise Error, 'La venta debe coincidir íntegramente con los importes y líneas del origen informativo.'
      end
      snapshot = { 'configuracion_id' => config.id, 'origen' => datos(origen), 'destino' => datos(destino) }
      if destino.serie == SerieFactura.electronica
        reconocimiento = ::ReconocimientoVentaElectronica.find_by!(cabecera_factura_id: destino.id, estado: 'pendiente')
        return ReservaConversionInformativa.create!(origen: origen, destino: destino, configuracion_conversion_informativa: config,
          reconocimiento_venta_electronica: reconocimiento, snapshot: snapshot, huella: Inventario::Ledger.fingerprint(snapshot))
      end
      consolidar!(origen: origen, destino: destino, config: config, actor: actor, snapshot: snapshot)
    end

    def self.consolidar!(origen:, destino:, config:, actor:, snapshot:)
      ref = DocumentReference.create_reference(origen, destino)
      raise Error, ref.get_msgs.to_a.join(' ') unless ref.status_valid
      ::ConversionInformativa.create!(origen: origen, destino: destino, actor: actor,
        configuracion_conversion_informativa: config, snapshot: snapshot, huella: Inventario::Ledger.fingerprint(snapshot))
    end

    # Bajo los locks de reconocimiento y origen. Nunca altera el documento informativo.
    def self.resolver_reserva!(reconocimiento:, factura:, actor:, rechazado: false)
      reserva = ReservaConversionInformativa.lock.find_by(reconocimiento_venta_electronica_id: reconocimiento.id)
      return unless reserva
      raise Error, 'La reserva de conversión no está pendiente.' unless reserva.estado == 'pendiente'
      origen = CabeceraFactura.lock.find(reserva.origen_id)
      esperado = reserva.snapshot
      actual = { 'configuracion_id' => reserva.configuracion_conversion_informativa_id,
        'origen' => datos(origen), 'destino' => datos(factura) }
      # El reconocimiento cambia estado y saldo al aplicar; se coteja antes de activar la factura.
      raise Error, 'La conversión no coincide con su evidencia original.' unless
        actual == esperado && Inventario::Ledger.fingerprint(actual) == reserva.huella
      if rechazado
        reserva.update!(estado: 'rechazada', resuelto_at: Time.current)
      else
        consolidar!(origen: origen, destino: factura, config: reserva.configuracion_conversion_informativa,
          actor: actor, snapshot: esperado)
        reserva.update!(estado: 'aplicada', resuelto_at: Time.current)
      end
    end

    def self.origen_protegido?(id)
      ::ConversionInformativa.exists?(origen_id: id) ||
        ReservaConversionInformativa.exists?(origen_id: id, estado: 'pendiente')
    end

    def self.datos(factura)
      factura.attributes.slice(*%w[id tipo tipo_factura_id cliente_id fecha_equivalente total_factura itbis descuento
        divisa_id estado numero_comprobante pre_factura cotizacion]).as_json.merge(
        'detalles' => factura.detalle_facturas.order(:id).map { |d| d.attributes.slice(*%w[id articulo_id cantidad
          cantidad_en_unidades unidad total itbis precio descuento_valor]).as_json })
    end

    def self.protegido?(id)
      origen_protegido?(id) || ::ConversionInformativa.exists?(destino_id: id) ||
        ReservaConversionInformativa.exists?(destino_id: id, estado: 'pendiente')
    end
  end
end
