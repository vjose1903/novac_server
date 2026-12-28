require 'bigdecimal'
require 'digest'

module Inventario
  class FuenteAsientoInventarioCompra
    class Error < StandardError; end

    def self.rol_configurado?(plantilla)
      plantilla.lineas_plantillas_asientos_automaticos.any? do |linea|
        linea.rol_contable_semantico == 'inventario'
      end
    end

    def self.importes_por_detalle!(factura:, detalles:)
      movimientos = movimientos_wac_compra!(factura: factura, detalles: detalles)
      movimientos_por_detalle = movimientos.index_by(&:origen_detalle_id)
      Array(detalles).each_with_object({}) do |detalle, importes|
        movimiento = movimientos_por_detalle[detalle.id]
        valor = movimiento ? BigDecimal(movimiento.valor_funcional.to_s) : BigDecimal('0')
        importes[detalle.id.to_s] = { valor_funcional: valor }
      end
    end

    def self.registrar_lote!(factura:, plantilla:, asiento:, detalles:, importes_por_detalle:, configuracion:)
      return [] unless rol_configurado?(plantilla)

      fecha = factura.fecha_equivalente&.to_date
      raise Error, 'La compra no conserva una fecha válida para sellar su fuente de inventario.' unless fecha
      postings = ContabilizacionAutomatica.where(cabeza_asiento_contable_id: asiento.id).order(:id).to_a
      posting = postings.one? ? postings.first : nil
      unless posting&.procesada? && posting.procesada_historicamente? && posting.evento_key == plantilla.key &&
          posting.origen_type == 'CabeceraFactura' && posting.origen_id == factura.id &&
          posting.plantilla_key == plantilla.key && posting.plantilla_version == plantilla.version &&
          posting.revision == 1 && posting.fecha.to_date == fecha
        raise Error, 'No se pudo comprobar el posting automático procesado de la factura de compra.'
      end
      unless asiento.estado && asiento.is_validated && asiento.detalles_asientos_contables.exists?
        raise Error, 'El asiento de compra debe estar validado antes de sellar la fuente de inventario.'
      end

      movimientos = movimientos_wac_compra!(factura: factura, detalles: detalles)
      return [] if movimientos.empty?

      reglas_itbis = configuracion
      raise Error, 'No se encontró la configuración de costeo aplicada a la compra.' unless reglas_itbis

      movimientos.map do |movimiento|
        detalle = movimiento.origen_detalle
        lineas = asiento.detalles_asientos_contables.where(
          rol_contable: 'inventario', origen_type: 'CabeceraFactura', origen_id: factura.id,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id
        ).order(:id).to_a
        raise Error, "La línea de compra #{detalle.id} requiere exactamente un débito de inventario por artículo." unless lineas.one?

        linea = lineas.first
        tratamiento_itbis = ItbisCompra.historico!(politica: factura.itbis_recuperable_compra_snapshot, detalle: detalle)
        valor_wac = BigDecimal(movimiento.valor_funcional.to_s)
        valor_gl = BigDecimal((linea.valor_debito || 0).to_s)
        unless linea.valor_credito.nil? && linea.entidad_type == 'Articulo' && linea.entidad_id == detalle.articulo_id &&
            linea.cuenta_contable_auxiliar_id.present? && linea.cuenta_contable_control_id.present? &&
            valor_gl == valor_wac.round(6, BigDecimal::ROUND_HALF_UP)
          raise Error, "El débito de inventario de la línea #{detalle.id} no coincide con su importe WAC en moneda funcional."
        end

        ::FuenteAsientoInventarioCompra.create!(
          movimiento_inventario_valorizado: movimiento,
          detalle_asiento_contable: linea,
          contabilizacion_automatica: posting,
          cabeza_asiento_contable: asiento,
          cabecera_factura: factura,
          detalle_factura: detalle,
          articulo_id: detalle.articulo_id,
          cuenta_contable_auxiliar_id: linea.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: linea.cuenta_contable_control_id,
          divisa_id: factura.divisa_id,
          tasa_cambio_id: factura.tasa_cambio_id,
          divisa_codigo_snapshot: factura.divisa_codigo_snapshot,
          tasa_aplicada_snapshot: factura.tasa_aplicada,
          tasa_fecha_aplicada_snapshot: factura.tasa_fecha_aplicada,
          itbis_recuperable_snapshot: tratamiento_itbis,
          itbis_moneda_factura_snapshot: detalle.itbis.to_d.positive? ? detalle.itbis : BigDecimal('0'),
          itbis_incluido_en_costo_snapshot: tratamiento_itbis == 'incluir_en_costo',
          configuracion_costeo_revision_snapshot: reglas_itbis.revision,
          valor_wac_snapshot: valor_wac,
          valor_funcional_contable_snapshot: valor_gl,
          fecha_efectiva: fecha,
          plantilla_key: plantilla.key,
          plantilla_version: plantilla.version,
          revision: posting.revision,
          request_key: "compra-inventario-fuente:#{movimiento.id}",
          request_fingerprint: Digest::SHA256.hexdigest([
            factura.id, detalle.id, movimiento.id, linea.id, posting.id, valor_wac.to_s('F'), valor_gl.to_s('F'),
            reglas_itbis.revision, tratamiento_itbis, detalle.itbis.to_d.to_s('F')
          ].join(':'))
        )
      end
    rescue ItbisCompra::Error => error
      raise Error, error.message
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.movimientos_wac_compra!(factura:, detalles:)
      inventariables = Array(detalles).select do |detalle|
        detalle.articulo && MovimientoFisico.inventariable?(detalle.articulo)
      end
      movimientos = MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraFactura', origen_id: factura.id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: inventariables.map(&:id),
        tipo: 'compra', direccion: 'entrada', reversa_de_id: nil
      ).order(:id).lock.to_a
      por_detalle = movimientos.group_by(&:origen_detalle_id)

      inventariables.each do |detalle|
        filas = por_detalle[detalle.id] || []
        unless filas.one? && filas.first.articulo_id == detalle.articulo_id &&
            filas.first.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d &&
            filas.first.valor_funcional.to_d.positive?
          raise Error, "La línea inventariable #{detalle.id} no tiene una única entrada WAC verificable; no puede sellarse su evidencia contable."
        end
      end
      raise Error, 'La factura tiene movimientos WAC de compra adicionales o ambiguos.' unless movimientos.length == inventariables.length

      movimientos
    end
    private_class_method :movimientos_wac_compra!
  end
end
