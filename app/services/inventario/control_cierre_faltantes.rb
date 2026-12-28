module Inventario
  # Consulta histórica del saldo no entregado. No modifica los faltantes ni sus políticas.
  class ControlCierreFaltantes
    class Error < StandardError; end

    def verificar!(fecha_corte:)
      unless ActiveRecord::Base.connection.transaction_open?
        raise Error, 'La revisión de faltantes requiere una transacción y el lock del ledger.'
      end

      corte = fecha_corte.to_date
      Ledger.lock!
      posiciones = FaltanteInventarioValorizado.where(tipo: 'faltante')
        .where('fecha_efectiva <= ?', corte).order(:fecha_efectiva, :id).filter_map do |faltante|
          cantidad = saldo_al_corte!(faltante, corte)
          if faltante.politica_snapshot == 'permitir_con_ultimo_costo'
            UltimoCosto.verificar_cierre!(faltante: faltante, fecha: corte, cantidad_pendiente: cantidad)
          end
          next unless cantidad.positive?

          { faltante_id: faltante.id, articulo_id: faltante.articulo_id,
            cantidad_pendiente: cantidad, tratamiento: faltante.tratamiento_cierre_snapshot }
        end

      bloqueante = posiciones.find { |fila| fila[:tratamiento] == 'bloquear_cierre_con_faltantes' }
      if bloqueante
        raise Error, "No se puede cerrar: faltante #{bloqueante[:faltante_id]} tiene " \
          "#{bloqueante[:cantidad_pendiente].to_s('F')} unidades pendientes al #{corte}."
      end

      posiciones
    rescue UltimoCosto::Error => error
      raise Error, error.message
    end

    private

    def saldo_al_corte!(faltante, corte)
      unless faltante.tipo == 'faltante' && faltante.valid? && faltante.cantidad_wac_cubierta_base.present? &&
          ConfiguracionInventarioCosteo::TRATAMIENTO_FALTANTES_CIERRE.include?(faltante.tratamiento_cierre_snapshot)
        raise Error, "El faltante #{faltante.id} no conserva evidencia y política de cierre verificables."
      end

      # No hay un verificador de reversa física/WAC/GL para este tipo de fila.
      # Una reversa histórica no puede disminuir el saldo hasta que se acredite.
      if faltante.reversas.any? { |fila| fecha_fila!(fila) <= corte }
        raise Error, "El faltante #{faltante.id} tiene una reversa física sin evidencia verificable."
      end

      regularizaciones = faltante.asignaciones_regularizacion.to_a.select { |fila| fecha_fila!(fila) <= corte }
      originales = regularizaciones.select { |fila| fila.tipo == 'regularizacion' }
      reversas = regularizaciones.select { |fila| fila.tipo == 'reversa' }
      unless originales.length + reversas.length == regularizaciones.length &&
          reversas.all? { |fila| originales.any? { |original| original.id == fila.reversa_de_id } } &&
          reversas.map(&:reversa_de_id).uniq.length == reversas.length
        raise Error, "El faltante #{faltante.id} tiene regularizaciones sin origen único."
      end

      regularizado = originales.sum(0.to_d) do |fila|
        verificar_regularizacion!(faltante, fila)
        reversa = reversas.find { |item| item.reversa_de_id == fila.id }
        if reversa
          unless fecha_fila!(reversa) >= fecha_fila!(fila) && reversa.send(:reversa_completa_verificada?)
            raise Error, "La reversa de regularización #{reversa.id} no es verificable."
          end
          0.to_d
        else
          fila.cantidad_base.to_d
        end
      end

      asignaciones = faltante.asignaciones_nota_credito.to_a.select { |fila| fecha_fila!(fila) <= corte }
      unless asignaciones.all? { |fila| AsignacionFaltanteNotaCredito::SEGMENTOS.include?(fila.segmento) &&
          AsignacionFaltanteNotaCredito::TIPOS.include?(fila.tipo) }
        raise Error, "El faltante #{faltante.id} tiene tramos de nota desconocidos."
      end
      asignaciones.select { |fila| fila.tipo == 'reversa' }.each do |reversa|
        original = asignaciones.find { |fila| fila.id == reversa.reversa_de_id && fila.tipo == 'asignacion' }
        unless original && original.segmento == reversa.segmento
          raise Error, "La reversa de nota #{reversa.id} no identifica su tramo original."
        end
      end
      pendientes = asignaciones.select { |fila| fila.segmento == 'pendiente_no_entregado' }
      nc_originales = pendientes.select { |fila| fila.tipo == 'asignacion' }
      nc_reversas = pendientes.select { |fila| fila.tipo == 'reversa' }
      unless nc_reversas.all? { |fila| nc_originales.any? { |original| original.id == fila.reversa_de_id } } &&
          nc_reversas.map(&:reversa_de_id).uniq.length == nc_reversas.length
        raise Error, "El faltante #{faltante.id} tiene reversas de notas sin origen único."
      end

      no_entregado = nc_originales.sum(0.to_d) do |fila|
        verificar_nc_pendiente!(faltante, fila)
        reversa = nc_reversas.find { |item| item.reversa_de_id == fila.id }
        if reversa
          unless fecha_fila!(reversa) >= fecha_fila!(fila) &&
              ReversionAsignacionRegularizacionFaltante.reversa_total_exacta_para_nc?(fila, reversa)
            raise Error, "La reversa de nota #{reversa.id} no es verificable."
          end
          0.to_d
        else
          fila.cantidad_base.to_d
        end
      end
      saldo = faltante.cantidad_faltante_base.to_d - regularizado - no_entregado
      raise Error, "El faltante #{faltante.id} tiene un saldo negativo al corte." if saldo.negative?

      saldo
    end

    def verificar_regularizacion!(faltante, fila)
      compra = fila.movimiento_compra_valorizado
      fuente = fila.fuente_asiento_inventario_compra
      fisico = fila.movimiento_fisico
      wac = fila.movimiento_wac
      consistente = fila.reversa_de_id.nil? && fila.cantidad_base.to_d.positive? && compra&.persisted? &&
        compra.tipo == 'compra' && compra.direccion == 'entrada' && compra.articulo_id == faltante.articulo_id &&
        fila.cantidad_base.to_d <= compra.cantidad_base.to_d &&
        fuente&.persisted? && fuente.valid? && fuente.movimiento_inventario_valorizado_id == compra.id &&
        fuente.cabecera_factura_id.to_s == compra.origen_id.to_s && fuente.detalle_factura_id.to_s == compra.origen_detalle_id.to_s &&
        fecha_fila!(fila) >= fecha_fila!(faltante) && fecha_fila!(fila) == compra.fecha_efectiva&.to_date &&
        fisico&.persisted? && fisico.articulo_id == faltante.articulo_id && fisico.evento == 'regularizacion_faltante' &&
        OperadoresMovimiento.return_operador(fisico.accion) == '-' && fisico.cantidad_en_unidades.to_d == fila.cantidad_base.to_d &&
        fisico.fecha_efectiva&.to_date == fecha_fila!(fila) && wac&.persisted? && wac.articulo_id == faltante.articulo_id &&
        wac.tipo == 'regularizacion_faltante' && wac.direccion == 'salida' && wac.cantidad_base.to_d == fila.cantidad_base.to_d &&
        wac.valor_funcional.to_d == fila.valor_wac_snapshot.to_d &&
        wac.costo_unitario_funcional.to_d == fila.costo_unitario_funcional_snapshot.to_d &&
        wac.fecha_efectiva&.to_date == fecha_fila!(fila) &&
        [fisico, wac].all? { |mov| mov.origen_type == compra.origen_type && mov.origen_id == compra.origen_id &&
          mov.origen_detalle_type == compra.origen_detalle_type && mov.origen_detalle_id == compra.origen_detalle_id } &&
        fila.send(:posting_contable_propio_verificado?)
      raise Error, "La regularización #{fila.id} no conserva evidencia física, WAC y contable verificable." unless consistente
    end

    def verificar_nc_pendiente!(faltante, fila)
      nota = fila.nota
      detalle = fila.detalle_factura_nota
      factura_detalle = detalle&.detalle_factura
      reversa = fila.reversa
      nota_verificable = nota&.persisted? && (nota.estado? || (reversa &&
        ReversionAsignacionRegularizacionFaltante.reversa_total_exacta_para_nc?(fila, reversa)))
      consistente = nota_verificable && nota.tipo_factura_id.to_i == TiposNotasId.credito&.to_i &&
        nota.serie.to_s != SerieFactura.electronica.to_s && detalle&.factura_aplicada&.nota_id == nota.id &&
        factura_detalle&.persisted? && factura_detalle.id == faltante.origen_detalle_id &&
        faltante.origen_type == 'CabeceraFactura' && factura_detalle.cabecera_factura&.id == faltante.origen_id &&
        detalle.articulo_id == faltante.articulo_id && factura_detalle.articulo_id == faltante.articulo_id &&
        fila.reversa_de_id.nil? && fila.estado == 'sellada' && fila.cantidad_base.to_d.positive? &&
        fecha_fila!(fila) >= fecha_fila!(faltante) && fecha_fila!(fila) == nota.fecha_equivalente&.to_date &&
        fila.asignacion_regularizacion_faltante_id.nil? && fila.movimiento_fisico_id.nil? && fila.movimiento_wac_id.nil? &&
        fila.valor_wac_snapshot.to_d.zero? && fila.valor_funcional_cogs_snapshot.to_d.zero? &&
        fila.cuenta_contable_inventario_id.nil? && fila.cuenta_contable_costo_ventas_id.nil? &&
        fila.contabilidad_habilitada_snapshot == faltante.contabilidad_habilitada_snapshot
      if !consistente || fila.reversion_regularizacion_parcial.present?
        raise Error, "La asignación de nota #{fila.id} no conserva evidencia verificable del tramo no entregado."
      end
    end

    def fecha_fila!(fila)
      raise Error, 'Hay un movimiento de faltante sin fecha efectiva.' unless fila.fecha_efectiva

      fila.fecha_efectiva.to_date
    end
  end
end
