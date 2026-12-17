module Inventario
  # Read-only net capacity source for normal credit notes. The response never
  # exposes quantities while any part of the shortfall/NC lifecycle is gated.
  class CapacidadesFaltantesNotaCredito
    CAPACIDADES_HABILITADAS = PoliticaFaltantes::HABILITADA

    class Error < StandardError; end

    def self.call(factura_ids)
      ids = Array(factura_ids).compact.map(&:to_i).select(&:positive?).uniq
      return {} if ids.empty?

      faltantes = FaltanteInventarioValorizado.where(
        tipo: 'faltante', origen_type: 'CabeceraFactura', origen_id: ids,
        origen_detalle_type: 'DetalleFactura'
      ).includes(:movimiento_fisico, :movimiento_wac, :reversas,
        asignaciones_regularizacion: %i[reversa movimiento_fisico movimiento_wac],
        asignaciones_nota_credito: %i[reversa reversion_regularizacion_parcial movimiento_fisico movimiento_wac])
        .order(:id).to_a

      faltantes.group_by { |faltante| [faltante.origen_id.to_i, faltante.origen_detalle_id.to_i] }
        .each_with_object({}) do |((factura_id, detalle_id), filas), result|
          result[factura_id] ||= {}
          result[factura_id][detalle_id] = capacidad_detalle(filas)
        end
    end

    def self.capacidad_detalle(filas)
      return indeterminada unless filas.one?

      habilitado = CAPACIDADES_HABILITADAS &&
        Inventario::SalidaValorizada::CAPTURA_FALTANTES_CERO_HABILITADA &&
        AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
        AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA

      return bloqueada unless habilitado

      netos = calcular_netos!(filas.first)

      {
        habilitado: true,
        estado: 'disponible',
        capacidades: netos
      }
    rescue Error
      indeterminada
    rescue StandardError
      indeterminada
    end

    def self.calcular_netos!(faltante)
      raise Error, 'El faltante no conserva una identidad física y documental verificable.' unless faltante.valid?

      reversas = faltante.reversas.to_a
      unless reversas.all? { |fila| fila.valid? && fila.tipo == 'reversa' && fila.reversa_de_id == faltante.id }
        raise Error, 'Existe una reversa física, WAC o contable pendiente o inconsistente.'
      end
      cantidad_revertida = reversas.sum { |fila| fila.cantidad_faltante_base.to_d }
      pendiente = faltante.cantidad_faltante_base.to_d - cantidad_revertida
      raise Error, 'Las reversas exceden la cantidad original del faltante.' if pendiente.negative?

      regularizaciones = regularizaciones_netas!(faltante)
      pendiente -= regularizaciones.sum { |fila| fila[:cantidad] }
      raise Error, 'Las regularizaciones exceden el saldo del faltante.' if pendiente.negative?

      asignaciones = asignaciones_netas!(faltante)
      cubierto_disponible = faltante.cantidad_wac_cubierta_base.to_d -
        asignaciones.fetch('cubierto_wac')
      pendiente_disponible = pendiente - asignaciones.fetch('pendiente_no_entregado')
      raise Error, 'Las notas de crédito exceden la capacidad WAC o pendiente.' if
        cubierto_disponible.negative? || pendiente_disponible.negative?

      regularizaciones.each do |fila|
        fila[:cantidad_disponible] -= asignaciones.fetch('regularizado_por_id').fetch(fila[:id], 0.to_d)
        raise Error, 'Las notas de crédito exceden la regularización disponible.' if fila[:cantidad_disponible].negative?
      end

      {
        'cubierto_wac' => cubierto_disponible,
        'pendiente_no_entregado' => pendiente_disponible,
        'regularizaciones' => regularizaciones.index_by { |fila| fila[:id] }.transform_values { |fila| fila[:cantidad_disponible] }
      }
    end
    private_class_method :calcular_netos!

    def self.regularizaciones_netas!(faltante)
      filas = AsignacionRegularizacionFaltante.where(faltante_inventario_valorizado_id: faltante.id).includes(
        :reversa, :movimiento_compra_valorizado, :fuente_asiento_inventario_compra, :movimiento_fisico,
        :movimiento_wac, :contabilizacion_automatica, :cabeza_asiento_contable
      ).order(:id).to_a
      originales = filas.select { |fila| fila.tipo == 'regularizacion' }
      reversas = filas.select { |fila| fila.tipo == 'reversa' }
      raise Error, 'Hay filas de regularización con tipo desconocido.' unless originales.length + reversas.length == filas.length

      originales.map do |original|
        compra = original.movimiento_compra_valorizado
        fisico = original.movimiento_fisico
        wac = original.movimiento_wac
        fuente = original.fuente_asiento_inventario_compra
        consistente = compra&.persisted? && compra.tipo == 'compra' && compra.direccion == 'entrada' &&
          compra.articulo_id == faltante.articulo_id && fuente&.persisted? && fuente.valid? &&
          fuente.movimiento_inventario_valorizado_id == compra.id && fuente.cabecera_factura_id.to_s == compra.origen_id.to_s &&
          fuente.detalle_factura_id.to_s == compra.origen_detalle_id.to_s &&
          original.fecha_efectiva&.to_date == compra.fecha_efectiva&.to_date &&
          original.cantidad_base.to_d.positive? && original.cantidad_base.to_d <= compra.cantidad_base.to_d &&
          fisico&.persisted? && fisico.articulo_id == faltante.articulo_id &&
          OperadoresMovimiento.return_operador(fisico.accion) == '-' && fisico.evento == 'regularizacion_faltante' &&
          fisico.cantidad_en_unidades.to_d == original.cantidad_base.to_d &&
          fisico.fecha_efectiva&.to_date == original.fecha_efectiva.to_date &&
          wac&.persisted? && wac.articulo_id == faltante.articulo_id && wac.tipo == 'regularizacion_faltante' &&
          wac.direccion == 'salida' && wac.cantidad_base.to_d == original.cantidad_base.to_d &&
          wac.valor_funcional.to_d == original.valor_wac_snapshot.to_d &&
          wac.fecha_efectiva&.to_date == original.fecha_efectiva.to_date &&
          [fisico, wac].all? { |movimiento| movimiento.origen_type == compra.origen_type &&
            movimiento.origen_id.to_s == compra.origen_id.to_s &&
            movimiento.origen_detalle_type == compra.origen_detalle_type &&
            movimiento.origen_detalle_id.to_s == compra.origen_detalle_id.to_s } &&
          fisico.reversa_de_id.nil? && fisico.reversa.blank? && wac.reversa_de_id.nil? && wac.reverso.blank? &&
          original.send(:posting_contable_propio_verificado?)
        unless compra&.persisted? && original.fuente_asiento_inventario_compra&.valid? &&
            original.fuente_asiento_inventario_compra.movimiento_inventario_valorizado_id == compra.id &&
            consistente
          raise Error, 'Una regularización no tiene movimientos o posting histórico verificables.'
        end

        reversa = original.reversa
        if reversa
          unless reversa.reversa_de_id == original.id && reversa.send(:reversa_completa_verificada?)
            raise Error, 'Una reversa de regularización no es exacta.'
          end
          cantidad = 0.to_d
        else
          cantidad = original.cantidad_base.to_d
        end
        {
          id: original.id,
          cantidad: cantidad,
          cantidad_disponible: cantidad
        }
      end.tap do |netas|
        raise Error, 'Hay una reversa sin regularización original.' unless
          reversas.all? { |fila| originales.any? { |original| original.id == fila.reversa_de_id } }
        raise Error, 'Las regularizaciones superan el faltante neto.' if
          netas.sum { |fila| fila[:cantidad] } > faltante.cantidad_faltante_base.to_d - faltante.reversas.sum(:cantidad_faltante_base).to_d
      end
    end
    private_class_method :regularizaciones_netas!

    def self.asignaciones_netas!(faltante)
      filas = faltante.asignaciones_nota_credito.to_a
      originales = filas.select { |fila| fila.tipo == 'asignacion' }
      reversas = filas.select { |fila| fila.tipo == 'reversa' }
      raise Error, 'Hay asignaciones NC con tipo desconocido.' unless originales.length + reversas.length == filas.length

      cantidades = Hash.new(0.to_d)
      regularizado = Hash.new(0.to_d)
      originales.each do |fila|
        neta = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
        raise Error, 'Existe una asignación NC pendiente o con reversa inconsistente.' if neta.nil?

        case fila.segmento
        when 'cubierto_wac', 'pendiente_no_entregado'
          cantidades[fila.segmento] += neta
        when 'regularizado'
          raise Error, 'Una asignación regularizada no identifica su origen.' unless fila.asignacion_regularizacion_faltante_id
          regularizado[fila.asignacion_regularizacion_faltante_id] += neta
        else
          raise Error, 'Existe un segmento de NC desconocido.'
        end
      end
      raise Error, 'Hay una reversa NC sin asignación original.' unless
        reversas.all? { |fila| originales.any? { |original| original.id == fila.reversa_de_id } }
      cantidades['regularizado_por_id'] = regularizado
      cantidades
    end
    private_class_method :asignaciones_netas!

    def self.bloqueada
      {
        habilitado: false,
        estado: 'bloqueado',
        disponible: false
      }
    end
    private_class_method :bloqueada

    def self.indeterminada
      { habilitado: false, estado: 'indeterminado', disponible: false }
    end
    private_class_method :indeterminada
  end
end
