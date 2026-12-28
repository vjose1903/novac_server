require 'bigdecimal'

module Inventario
  class ConducesIndependientesDisponibles
    class Error < StandardError; end

    def self.consultar(cliente_id:, articulo_id:)
      response = Response.new
      client_id = positive_id!(cliente_id, 'cliente')
      article_id = positive_id!(articulo_id, 'artículo')
      articulo = Articulo.find_by(id: article_id)
      cliente = Cliente.find_by(id: client_id)
      raise Error, 'No se encontró el cliente o artículo solicitado.' unless cliente && articulo
      raise Error, 'Solo se consultan despachos de artículos inventariables.' unless MovimientoFisico.inventariable?(articulo)

      dispatches = DetalleConduce.joins(:cabecera_conduce)
        .where(
          cabecera_conduces: { cliente_id: client_id, estado: true },
          articulo_id: article_id,
          detalle_factura_id: nil,
          evento_salida_factura_adelantada: nil
        )
        .includes(:cabecera_conduce)
        .order('cabecera_conduces.fecha_equivalente ASC, cabecera_conduces.id ASC, detalle_conduces.id ASC')
        .to_a
      dispatches.select! { |dispatch| politica_cogs_habilitada?(dispatch) }

      ids = dispatches.map(&:id)
      invoice_allocations = cantidades_facturadas(ids)
      credit_allocations = cantidades_devuelta_o_reservada(ids)
      rows = dispatches.map do |dispatch|
        shipped = decimal!(dispatch.cantidad_en_unidades, 'cantidad despachada')
        physical_ok, wac_ok = fuentes_exactas?(dispatch)
        invoiced = invoice_allocations[dispatch.id]
        credited_or_reserved = credit_allocations[dispatch.id]
        available = shipped - invoiced - credited_or_reserved
        source_ok = physical_ok && wac_ok
        eligible = source_ok && available.positive?
        reason = if !physical_ok
          'La salida física del despacho no tiene una fuente exacta, única y activa.'
        elsif !wac_ok
          'El despacho aún no tiene una salida WAC exacta, única y activa.'
        elsif available.negative?
          'Las facturas, devoluciones o reservas exceden las unidades despachadas; requiere revisión.'
        elsif available.zero?
          'No quedan unidades disponibles para facturar.'
        end

        {
          detalle_conduce_id: dispatch.id,
          conduce_id: dispatch.cabecera_conduce_id,
          numero_conduce: dispatch.cabecera_conduce.numero_conduce,
          fecha_conduce: dispatch.cabecera_conduce.fecha_equivalente,
          articulo_id: dispatch.articulo_id,
          unidad: dispatch.unidad,
          cantidad_despachada_base: shipped,
          cantidad_facturada_base: invoiced,
          cantidad_devuelta_o_reservada_base: credited_or_reserved,
          cantidad_disponible_base: [available, BigDecimal('0')].max,
          movimiento_fisico_verificado: physical_ok,
          movimiento_wac_verificado: wac_ok,
          elegible: eligible,
          motivo_no_elegible: reason
        }
      end
      response.set_data(rows)
      response
    rescue ArgumentError, TypeError
      Response.new.tap do |invalid|
        invalid.add_msg('Los IDs de cliente y artículo deben ser enteros positivos.')
        invalid.set_status(HTTP_STATUS_CODE[:bad_request])
      end
    rescue Error => error
      Response.new.tap do |invalid|
        invalid.add_msg(error.message)
        invalid.set_status(HTTP_STATUS_CODE[:unprocessable_entity])
      end
    end

    def self.identidad_coincide?(detalle_factura:, detalle_conduce:)
      invoice = detalle_factura&.cabecera_factura
      dispatch = detalle_conduce&.cabecera_conduce
      return false unless invoice&.persisted? && dispatch&.persisted? && dispatch.estado?
      autorizado = invoice.serie.to_s == SerieFactura.electronica.to_s &&
        ENV.fetch('NOVAC_VENTA_CONDUCES_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true' &&
        (Thread.current[:novac_conduces_electronicos] == true ||
          (Thread.current[:novac_aplicando_reconocimiento_electronico] == invoice.id &&
            ReconocimientoVentaElectronica.exists?(cabecera_factura_id: invoice.id, estado: 'pendiente')))
      return false unless invoice.estado? || autorizado
      return false unless invoice.tipo.to_s.downcase == 'venta' && !invoice.is_adelantada? && !invoice.is_nota? && invoice.pre_factura.blank?
      return false if invoice.is_external == true
      if invoice.serie.to_s == SerieFactura.electronica.to_s
        return false unless autorizado
      end
      return false unless invoice.cliente_id.present? && invoice.cliente_id == dispatch.cliente_id
      return false unless detalle_factura.articulo_id == detalle_conduce.articulo_id
      invoice_unit = detalle_factura.unidad.to_s.strip
      dispatch_unit = detalle_conduce.unidad.to_s.strip
      return false if invoice_unit.blank? || dispatch_unit.blank?
      return false unless invoice_unit.casecmp(dispatch_unit).zero?
      return false unless detalle_conduce.detalle_factura_id.nil? && detalle_conduce.evento_salida_factura_adelantada.blank?
      return false unless MovimientoFisico.inventariable?(detalle_conduce.articulo)
      return false unless politica_cogs_habilitada?(detalle_conduce)

      physical_ok, wac_ok = fuentes_exactas?(detalle_conduce)
      physical_ok && wac_ok
    end

    def self.politica_cogs_habilitada?(detalle_conduce)
      policy = detalle_conduce&.cogs_conduce_independiente_snapshot
      return false unless ConfiguracionInventarioCosteo::COGS_CONDUCE_INDEPENDIENTE.include?(policy)
      return false unless [true, false].include?(detalle_conduce.contabilidad_habilitada_snapshot)
      return false if policy == 'al_facturar' && !ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?

      true
    end

    # Se verifica antes de escribir WAC; no depende de que el WAC exista aún.
    def self.fuente_fisica_exacta?(detalle_conduce, fecha: nil)
      return false unless detalle_conduce&.persisted? && detalle_conduce.detalle_factura_id.nil? &&
        detalle_conduce.evento_salida_factura_adelantada.blank? &&
        detalle_conduce.cabecera_conduce&.estado? && detalle_conduce.cabecera_conduce.cliente_id.present? &&
        detalle_conduce.articulo&.persisted? && MovimientoFisico.inventariable?(detalle_conduce.articulo) &&
        politica_cogs_habilitada?(detalle_conduce)

      quantity = decimal!(detalle_conduce.cantidad_en_unidades, 'cantidad despachada')
      physical_rows = MovimientosInventario.where(
        origen_type: 'CabeceraConduce', origen_id: detalle_conduce.cabecera_conduce_id,
        origen_detalle_type: 'DetalleConduce', origen_detalle_id: detalle_conduce.id,
        articulo_id: detalle_conduce.articulo_id
      ).order(:id).to_a
      physical_rows.length == 1 && begin
        movement = physical_rows.first
        movement.reversa_de_id.nil? && !movement.reversa && movement.evento == 'conduce_salida' &&
          OperadoresMovimiento.return_operador(movement.accion) == '-' &&
          decimal!(movement.cantidad_en_unidades, 'movimiento físico') == quantity &&
          (fecha.nil? || movement.fecha_efectiva&.to_date == fecha.to_date)
      end
    rescue Error
      false
    end

    def self.fuentes_exactas?(detalle_conduce)
      quantity = decimal!(detalle_conduce.cantidad_en_unidades, 'cantidad despachada')
      physical_ok = fuente_fisica_exacta?(detalle_conduce)

      wac_rows = MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraConduce', origen_id: detalle_conduce.cabecera_conduce_id,
        origen_detalle_type: 'DetalleConduce', origen_detalle_id: detalle_conduce.id,
        articulo_id: detalle_conduce.articulo_id, tipo: 'venta', direccion: 'salida'
      ).order(:id).to_a
      wac_ok = wac_rows.length == 1 && begin
        movement = wac_rows.first
        movement.reversa_de_id.nil? && !movement.reverso && decimal!(movement.cantidad_base, 'movimiento WAC') == quantity
      end
      [physical_ok, wac_ok]
    rescue Error
      [false, false]
    end

    def self.cantidades_facturadas(dispatch_ids)
      totals = Hash.new { |hash, key| hash[key] = BigDecimal('0') }
      return totals if dispatch_ids.empty?

      AsignacionConduceFactura.joins(detalle_factura: :cabecera_factura)
        .where(detalle_conduce_id: dispatch_ids)
        .where("cabecera_facturas.estado = TRUE OR cabecera_facturas.id IN (SELECT cabecera_factura_id FROM reconocimientos_ventas_electronicas WHERE estado = 'pendiente')")
        .order(:id).each do |assignment|
          totals[assignment.detalle_conduce_id] += decimal!(assignment.cantidad_base, 'cantidad previamente facturada')
        end
      totals
    end

    def self.cantidades_devuelta_o_reservada(dispatch_ids)
      totals = Hash.new { |hash, key| hash[key] = BigDecimal('0') }
      return totals if dispatch_ids.empty?

      credit_types = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact
      AsignacionDespachoNotaCredito.joins(detalle_factura_nota: { factura_aplicada: :nota })
        .where(detalle_conduce_id: dispatch_ids, notas: { tipo_factura_id: credit_types })
        .where('(notas.estado = TRUE OR notas.id IN (?))', Nota.credit_note_pending_ids)
        .order(:id).each do |assignment|
          totals[assignment.detalle_conduce_id] += decimal!(assignment.cantidad_base, 'cantidad devuelta o reservada')
        end
      totals
    end

    def self.positive_id!(value, label)
      id = Integer(value.to_s, 10)
      raise Error, "El ID de #{label} debe ser positivo." unless id.positive?

      id
    end

    def self.decimal!(value, label)
      decimal = BigDecimal(value.to_s)
      raise Error, "La #{label} debe ser un decimal finito." unless decimal.finite?

      decimal
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, "La #{label} no es válida."
    end
  end
end
