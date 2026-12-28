module Inventario
  # La nota invierte las cuentas de la compra publicada, conservando el alcance
  # del asiento original: bienes y servicios por detalle, e ITBIS según su origen.
  class DistribucionAsientoNotaCompra
    def initialize(nota:, factura:, detalles:, lineas:, evento:, importes_por_detalle:)
      @nota, @factura, @detalles, @lineas, @evento = nota, factura, detalles, lineas, evento.to_s
      @roles = lineas.group_by { |linea| linea.rol_contable_semantico(@evento) }
    end

    def validar!
      @desde_recepcion = @evento == 'nota_credito_compra_local' &&
        @factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
      return validar_recepcion! if @desde_recepcion

      evento_origen = @evento == 'nota_credito_compra_local' ? 'factura_compra' : 'factura_compra_credito_extranjera'
      posting = ContabilizacionAutomatica.find_by(evento_key: evento_origen, origen_type: 'CabeceraFactura',
        origen_id: @factura.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      bloquear!('La compra no conserva un asiento histórico activo y validado.') unless
        posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      @historicas = asiento.detalles_asientos_contables.where(
        rol_contable: %w[inventario compras descuento_compras itbis_compras]
      ).to_a
      @por_detalle = @historicas.select { |l| l.origen_detalle_type == 'DetalleFactura' }
        .group_by { |l| [l.origen_detalle_id, l.rol_contable] }
      @fiscal_documento = @historicas.select { |l| l.rol_contable == 'itbis_compras' && l.origen_detalle_id.nil? }
      @fiscal_detalle = @historicas.select { |l| l.rol_contable == 'itbis_compras' && l.origen_detalle_id.present? }
      if @fiscal_documento.any? && @fiscal_detalle.any?
        bloquear!('La compra mezcla ITBIS por documento y detalle; no se puede asignar una cuenta fiscal inequívoca.')
      end
      if @fiscal_documento.any? && (@fiscal_documento.size != 1 || !debito_unico?(@fiscal_documento))
        bloquear!('El ITBIS histórico del documento no conserva una cuenta única.')
      end
      @detalles.each do |detalle|
        origen = detalle.detalle_factura_id
        inventario = filas(origen, 'inventario')
        compras = filas(origen, 'compras')
        descuento = filas(origen, 'descuento_compras')
        if inventario.any? && compras.any?
          bloquear!('Una línea de compra mezcla inventario y servicios sin una distribución histórica verificable.')
        end
        if inventario.any?
          bloquear!('Los bienes requieren devolución física con WAC; un ajuste no físico desajustaría el inventario y el mayor.') unless
            detalle.naturaleza == 'devolucion_fisica' && detalle.movimiento_wac_devolucion.present?
          exigir_rol!('inventario', inventario, 'debito')
        elsif compras.any?
          bloquear!('Un servicio no admite devolución física.') unless detalle.naturaleza == 'ajuste_no_fisico'
          exigir_rol!('compras', compras, 'debito')
        else
          bloquear!('La línea acreditada no conserva una cuenta histórica de inventario o compras.')
        end
        if descuento.any? && detalle.importe_descuento.to_d.positive?
          exigir_rol!('descuento_compras', descuento, 'credito')
          bloquear!('Configure el descuento histórico de compras para acreditar esta línea.') unless @roles.key?('descuento_compras')
        end
        rol = inventario.any? ? 'inventario' : 'compras'
        bloquear!("Configure el rol histórico #{rol} para la nota.") unless @roles.key?(rol)
        next unless detalle.importe_itbis.to_d.positive?

        if tratamiento(detalle) == 'separar_credito_fiscal'
          fiscal = @fiscal_documento.any? ? @fiscal_documento : filas(origen, 'itbis_compras')
          exigir_rol!('itbis_compras', fiscal, 'debito')
          linea = @roles.fetch('itbis_compras', []).first
          unless linea && linea.ambito == (@fiscal_documento.any? ? 'documento' : 'detalle')
            bloquear!('Configure el ITBIS de la nota con el mismo alcance que el asiento de compra.')
          end
        elsif filas(origen, 'itbis_compras').any?
          bloquear!('El ITBIS histórico de esta línea contradice su tratamiento de compra.')
        end
      end
      true
    end

    def incluir?(linea, detalle)
      rol = linea.rol_contable_semantico(@evento)
      return false unless %w[inventario compras descuento_compras itbis_compras].include?(rol)

      historicas = filas(detalle.detalle_factura_id, rol)
      return false if historicas.empty?

      exigir_rol!(rol, historicas, rol == 'descuento_compras' ? 'credito' : 'debito')
      return false if rol == 'itbis_compras' && @fiscal_documento.any?
      return false if rol == 'descuento_compras' && detalle.importe_descuento.to_d.zero?

      true
    end

    def importes_para(linea, detalle, importes)
      return importes unless linea.rol_contable_semantico(@evento) == 'compras'

      tasa = detalle.tasa_factura_snapshot.to_d
      base = detalle.importe_base.to_d
      base -= detalle.importe_descuento.to_d if filas(detalle.detalle_factura_id, 'descuento_compras').empty?
      base += detalle.importe_itbis.to_d if tratamiento(detalle) == 'incluir_en_costo'
      importes.merge(valor_funcional: (base * tasa).round(6, BigDecimal::ROUND_HALF_UP))
    end

    def omitir_documento?(linea)
      linea.ambito == 'documento' && linea.rol_contable_semantico(@evento) == 'itbis_compras' && @fiscal_documento.empty?
    end

    def importe_documento(linea)
      return nil unless linea.rol_contable_semantico(@evento) == 'itbis_compras' && @fiscal_documento.any?

      @detalles.sum(0.to_d) do |detalle|
        next 0.to_d unless detalle.importe_itbis.to_d.positive?
        next 0.to_d unless tratamiento(detalle) == 'separar_credito_fiscal'

        (detalle.importe_itbis.to_d * detalle.tasa_factura_snapshot.to_d).round(6, BigDecimal::ROUND_HALF_UP)
      end
    end

    private

    def tratamiento(detalle)
      ItbisCompra.historico!(politica: @factura.itbis_recuperable_compra_snapshot, detalle: detalle.detalle_factura)
    rescue ItbisCompra::Error => error
      bloquear!(error.message)
    end

    def validar_recepcion!
      @fiscal_documento = []
      @por_detalle = {}
      @detalles.each do |detalle|
        asignacion = detalle.detalle_factura.asignacion_recepcion_compra
        historica = asignacion&.linea_inventario_historica
        bloquear!('La devolución requiere inventario histórico de recepción y una devolución física vinculada.') unless
          historica && detalle.naturaleza == 'devolucion_fisica' && detalle.movimiento_wac_devolucion.present? &&
            detalle.importe_itbis.to_d.zero? && detalle.importe_descuento.to_d.zero? && detalle.importe_otros.to_d.zero?
        bloquear!('Configure el rol inventario para devolver la recepción.') unless @roles.key?('inventario')
        @por_detalle[[detalle.detalle_factura_id, 'inventario']] = [historica]
      end
      true
    end

    def filas(id, rol)
      @por_detalle.fetch([id, rol], [])
    end

    def debito_unico?(lineas)
      lineas.one? && lineas.first.valor_debito.to_d.positive? && lineas.first.valor_credito.to_d.zero?
    end

    def exigir_rol!(rol, lineas, lado)
      valida = lineas.one? && (lado == 'debito' ? debito_unico?(lineas) :
        (lineas.first.valor_credito.to_d.positive? && lineas.first.valor_debito.to_d.zero?))
      bloquear!("El rol histórico #{rol} no tiene una única línea verificable.") unless valida
    end

    def bloquear!(mensaje)
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, [mensaje]
    end
  end
end
