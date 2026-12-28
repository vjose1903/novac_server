module Inventario
  # Las bases comerciales y los movimientos WAC no son intercambiables:
  # bienes se debitan desde WAC y servicios desde la base del documento.
  class DistribucionAsientoCompra
    def initialize(factura:, detalles:, lineas:, evento:)
      @factura, @detalles, @lineas, @evento = factura, detalles, lineas, evento
      @roles = lineas.group_by { |linea| linea.rol_contable_semantico(evento) }
      @politica_itbis = factura.itbis_recuperable_compra_snapshot
      @politica_cargos = factura.cargos_indirectos_politica_snapshot
    end

    def validar!
      bienes = @detalles.select { |d| inventariable?(d) }
      servicios = @detalles - bienes
      cargos = servicios.select(&:es_cargo_indirecto?)
      impuestos = @detalles.select { |d| d.itbis.to_d.positive? }
      if bienes.any?(&:es_cargo_indirecto?)
        bloquear!('Un cargo indirecto debe ser un servicio y no un artículo inventariable.')
      end
      if bienes.any? && !@roles.key?('inventario')
        bloquear!('La compra contiene bienes y requiere un débito de inventario por detalle desde WAC.')
      end
      if impuestos.any? && !ConfiguracionInventarioCosteo::ITBIS_RECUPERABLE.include?(@politica_itbis)
        bloquear!('La compra no conserva la política histórica de ITBIS.')
      end
      impuestos.each { |d| tratamiento(d) }
      if cargos.any? && !ConfiguracionInventarioCosteo::CARGOS_INDIRECTOS.include?(@politica_cargos)
        bloquear!('La compra no conserva la política histórica de cargos indirectos.')
      end
      if bienes.any?
        ambiguas = @lineas.select do |l|
          rol = l.rol_contable_semantico(@evento)
          (%w[detalle documento].include?(l.ambito) && l.lado == 'debito' &&
            %w[base_neta base_bruta total].include?(l.importe_key) && rol != 'compras') ||
            (%w[detalle documento].include?(l.ambito) && l.lado == 'credito' &&
              l.importe_key == 'descuento_valor' && rol != 'descuento_compras')
        end
        bloquear!('Identifique compras y descuentos de servicios con sus roles explícitos; los bienes ya están valorados netos por WAC.') if ambiguas.any?
      end
      compras = @roles.fetch('compras', [])
      bloquear!('La compra solo admite un rol compras por detalle.') if compras.length > 1
      servicios_contables = servicios.reject { |d| capitaliza_cargo?(d) }
      if servicios_contables.any? { |d| (d.total.to_d - d.itbis.to_d).positive? } && compras.empty?
        bloquear!('Configure el rol compras para contabilizar los servicios de la factura mixta.')
      end
      descuentos = @roles.fetch('descuento_compras', [])
      if descuentos.any? && (descuentos.length != 1 || descuentos.first.ambito != 'detalle' || compras.empty? || compras.first.importe_key != 'base_bruta')
        bloquear!('El descuento de servicios requiere una compra en base bruta y un único rol descuento_compras por detalle.')
      end
      if compras.first&.importe_key == 'base_bruta' && servicios_contables.any? { |d| d.descuento_valor.to_d.positive? } && descuentos.empty?
        bloquear!('La base bruta de servicios requiere el rol descuento_compras para sus descuentos.')
      end
      if servicios_contables.any? { |d| d.itbis.to_d.positive? && tratamiento(d) == 'incluir_en_costo' } && compras.first &&
          !%w[base_neta base_bruta].include?(compras.first.importe_key)
        bloquear!('El costo del servicio debe incorporar su ITBIS no recuperable.')
      end
      if @politica_itbis == ItbisCompra::POR_LINEA && compras.any? && compras.first.ambito != 'detalle'
        bloquear!('El tratamiento de ITBIS por línea requiere el rol compras por detalle.')
      end
      if impuestos.any? { |d| tratamiento(d) == 'separar_credito_fiscal' }
        impuestos_lineas = @roles.fetch('itbis_compras', [])
        bloquear!('El ITBIS recuperable requiere un único rol itbis_compras explícito.') unless impuestos_lineas.one?
      end
      if impuestos.any? && @lineas.any? { |l| l.importe_key == 'itbis' && l.rol_contable_semantico(@evento) != 'itbis_compras' }
        bloquear!('Identifique el ITBIS de compra con el rol itbis_compras para aplicar la política histórica.')
      end
      true
    end

    def incluir?(linea, detalle)
      rol = linea.rol_contable_semantico(@evento)
      case rol
      when 'compras', 'descuento_compras'
        !inventariable?(detalle) && !capitaliza_cargo?(detalle)
      when 'itbis_compras'
        detalle.itbis.to_d.positive? && tratamiento(detalle) == 'separar_credito_fiscal'
      else
        true
      end
    end

    def importes_para(linea, detalle, importes)
      return importes unless linea.rol_contable_semantico(@evento) == 'compras'

      # La base comercial neta/bruta excluye ITBIS; para un servicio no
      # recuperable el impuesto forma parte del gasto de esa misma línea.
      valores = (importes || {}).merge(descuento_valor: detalle.descuento_valor || 0)
      if detalle.itbis.to_d.positive? && tratamiento(detalle) == 'incluir_en_costo'
        valores.merge!(total: detalle.total.to_d, itbis: 0)
      end
      valores
    end

    def omitir_documento?(linea)
      linea.rol_contable_semantico(@evento) == 'itbis_compras' && impuestos_recuperables.empty?
    end

    def importe_documento(linea)
      return nil unless linea.ambito == 'documento' && linea.rol_contable_semantico(@evento) == 'itbis_compras'

      impuestos_recuperables.sum(0.to_d) { |d| d.itbis.to_d }
    end

    private

    def tratamiento(detalle)
      ItbisCompra.historico!(politica: @politica_itbis, detalle: detalle)
    rescue ItbisCompra::Error => error
      bloquear!(error.message)
    end

    def impuestos_recuperables
      @detalles.select { |d| d.itbis.to_d.positive? && tratamiento(d) == 'separar_credito_fiscal' }
    end

    def inventariable?(detalle)
      MovimientoFisico.inventariable?(detalle.articulo)
    end

    def capitaliza_cargo?(detalle)
      detalle.es_cargo_indirecto? && @politica_cargos == 'capitalizar_prorrateados'
    end

    def bloquear!(mensaje)
      raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, [mensaje]
    end
  end
end
