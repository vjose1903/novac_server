require 'set'

module Inventario
  # Read-only inventory integrity check for a future batch cancellation writer.
  # It does not post, mutate ledgers, release the blanket guard, or authorize
  # cancellation. The caller must hold the shared inventory transaction/lock.
  class PreflightAnulacionNotaConFaltantes
    class Error < StandardError; end

    ANULACION_HABILITADA = false
    RESULTADO_BLOQUEADO = 'preflight_ok_bloqueado'.freeze
    MOTIVO_WRITER_PENDIENTE = 'La anulación por lote de notas con faltantes sigue bloqueada hasta integrar compensaciones físicas/WAC exactas para todos los segmentos.'.freeze

    def self.prevalidar!(nota:, fecha_efectiva:)
      new.prevalidar!(nota: nota, fecha_efectiva: fecha_efectiva)
    end

    def prevalidar!(nota:, fecha_efectiva:)
      raise Error, 'La prevalidación requiere una transacción abierta.' unless ActiveRecord::Base.connection.transaction_open?

      Inventario::Ledger.lock!
      nota = Nota.lock.find(nota.id)
      validar_nota!(nota)
      raise Error, 'Debe indicar una fecha efectiva de anulación.' if fecha_efectiva.blank?
      raise Error, 'La nota no conserva una fecha efectiva verificable.' if nota.fecha_equivalente.blank?
      fecha = fecha_efectiva.to_date
      raise Error, 'La fecha efectiva de anulación no puede ser anterior a la fecha de la nota.' if
        fecha < nota.fecha_equivalente.to_date

      detalles = nota.facturas_aplicadas.includes(detalles_facturas_notas: [:articulo, detalle_factura: :cabecera_factura])
        .flat_map(&:detalles_facturas_notas).sort_by(&:id)
      detalle_ids = detalles.map(&:id)
      asignaciones = AsignacionFaltanteNotaCredito.where(nota_id: nota.id, tipo: 'asignacion')
        .order(:detalle_factura_nota_id, :id).lock.to_a
      extra_ids = asignaciones.map(&:detalle_factura_nota_id).uniq - detalle_ids
      raise Error, 'La nota contiene asignaciones de faltantes ligadas a líneas que no le pertenecen.' if extra_ids.any?

      return {
        nota_id: nota.id,
        fecha_efectiva: fecha,
        resultado: 'sin_faltantes',
        anulacion_habilitada: false,
        lineas: [],
        grupos_por_articulo: []
      } if asignaciones.empty? && detalles.none? { |detalle| AsignadorFaltantesNotaCredito.requiere_asignacion?(detalle.detalle_factura) }

      PeriodoFiscal.with_open_period_for!(fecha)
      planes = detalles.filter_map do |detalle|
        faltante_requerido = AsignadorFaltantesNotaCredito.requiere_asignacion?(detalle.detalle_factura)
        filas = asignaciones.select { |fila| fila.detalle_factura_nota_id == detalle.id }
        if faltante_requerido
          validar_linea!(nota: nota, detalle: detalle, filas: filas)
          {
            detalle_factura_nota_id: detalle.id,
            articulo_id: detalle.articulo_id,
            cantidad_base: detalle.cantidad_en_unidades.to_d,
            asignaciones: filas.map { |fila| plan_asignacion(fila) }
          }
        elsif filas.any?
          raise Error, 'La nota tiene asignaciones de faltantes para una línea que no conserva un faltante fuente verificable.'
        end
      end

      raise Error, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE if planes.empty? && asignaciones.any?
      grupos = planes.group_by { |plan| plan[:articulo_id] }.map do |articulo_id, lineas|
        movimientos = lineas.flat_map { |linea| linea[:asignaciones] }
        validar_sufijo_lote!(articulo_id: articulo_id, movimientos: movimientos)
        {
          articulo_id: articulo_id,
          asignacion_ids: movimientos.map { |row| row[:id] },
          fuentes_fisicas_ids: movimientos.filter_map { |row| row[:movimiento_fisico_id] }.sort,
          fuentes_wac_ids: movimientos.filter_map { |row| row[:movimiento_wac_id] }.sort,
          requiere_compensacion_por_lote: movimientos.length > 1
        }
      end.sort_by { |grupo| grupo[:articulo_id] }

      {
        nota_id: nota.id,
        fecha_efectiva: fecha,
        resultado: RESULTADO_BLOQUEADO,
        anulacion_habilitada: false,
        motivo: MOTIVO_WRITER_PENDIENTE,
        lineas: planes,
        grupos_por_articulo: grupos
      }
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    private

    def validar_nota!(nota)
      raise Error, 'La nota debe estar activa y sin anulación previa.' unless nota.estado? && nota.anulada_at.blank?
      raise Error, 'Este preflight solo admite notas de crédito normales.' unless
        nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i && nota.serie.to_s != SerieFactura.electronica.to_s
    end

    def validar_linea!(nota:, detalle:, filas:)
      raise Error, 'La línea con faltante debe tener asignaciones selladas para poder prevalidar su anulación.' if filas.empty?
      factura = detalle.detalle_factura&.cabecera_factura
      detalle_origen = detalle.detalle_factura
      tiene_conduces_nota = AsignacionDespachoNotaCredito.exists?(detalle_factura_nota_id: detalle.id)
      tiene_conduces_factura_normal = factura && !factura.is_adelantada? &&
        AsignacionConduceFactura.exists?(detalle_factura_id: detalle_origen&.id)
      tiene_conduces_factura_adelantada = factura&.is_adelantada? && factura.evento_salida_factura_adelantada == 'al_conducir'
      raise Error, 'La línea combina un faltante con asignaciones M:N de conduce o despacho adelantado al_conducir, aún no compatible con este lote.' if
        tiene_conduces_nota || tiene_conduces_factura_normal || tiene_conduces_factura_adelantada

      raise Error, 'La línea no conserva una factura de venta fuente.' unless factura&.tipo.to_s.downcase == 'venta'
      fuente = FaltanteInventarioValorizado.where(tipo: 'faltante', origen_type: 'CabeceraFactura',
        origen_id: factura.id, origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_origen&.id).lock.to_a
      raise Error, 'La línea no conserva un único faltante fuente válido.' unless fuente.one? && fuente.first.valid?

      cantidad = 0.to_d
      filas.each do |fila|
        raise Error, 'La asignación de faltante no está sellada, es inválida o no pertenece a esta nota/línea/fuente.' unless
          fila.nota_id == nota.id && fila.detalle_factura_nota_id == detalle.id &&
          fila.faltante_inventario_valorizado_id == fuente.first.id && fila.estado == 'sellada' && fila.valid?
        neta = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
        raise Error, 'La asignación tiene una reversa pendiente/inconsistente o ya fue revertida.' unless neta == fila.cantidad_base.to_d
        raise Error, 'La asignación conserva una reversa previa incompatible con la anulación por lote.' if
          fila.reversa.present? || fila.reversion_regularizacion_parcial.present?

        cantidad += fila.cantidad_base.to_d
      end
      raise Error, 'La suma de asignaciones no coincide con la cantidad devuelta en la línea.' unless
        cantidad == detalle.cantidad_en_unidades.to_d
    end

    def plan_asignacion(fila)
      {
        id: fila.id,
        segmento: fila.segmento,
        cantidad_base: fila.cantidad_base.to_d,
        movimiento_fisico_id: fila.movimiento_fisico_id,
        movimiento_wac_id: fila.movimiento_wac_id,
        asignacion_regularizacion_faltante_id: fila.asignacion_regularizacion_faltante_id
      }
    end

    def validar_sufijo_lote!(articulo_id:, movimientos:)
      fisicos_ids = movimientos.filter_map { |row| row[:movimiento_fisico_id] }.to_set
      wac_ids = movimientos.filter_map { |row| row[:movimiento_wac_id] }.to_set
      fuentes_fisicas = MovimientosInventario.where(id: fisicos_ids.to_a, articulo_id: articulo_id).index_by(&:id)
      fuentes_wac = MovimientoInventarioValorizado.where(id: wac_ids.to_a, articulo_id: articulo_id).index_by(&:id)
      raise Error, 'El lote contiene una fuente física/WAC faltante o de otro artículo.' unless
        fuentes_fisicas.length == fisicos_ids.length && fuentes_wac.length == wac_ids.length

      fuentes_fisicas.each_value do |fuente|
        posteriores = MovimientosInventario.where(articulo_id: articulo_id)
          .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id > :id)',
            fecha: fuente.fecha_efectiva.to_date, id: fuente.id)
          .pluck(:id)
        raise Error, 'Existe un movimiento físico posterior ajeno al lote; el sufijo no puede compensarse de forma segura.' if
          (posteriores - fisicos_ids.to_a).any?
      end
      fuentes_wac.each_value do |fuente|
        posteriores = MovimientoInventarioValorizado.where(articulo_id: articulo_id)
          .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id > :id)',
            fecha: fuente.fecha_efectiva.to_date, id: fuente.id)
          .pluck(:id)
        raise Error, 'Existe un movimiento WAC posterior/intercalado ajeno al lote; el sufijo no puede compensarse de forma segura.' if
          (posteriores - wac_ids.to_a).any?
      end
    end
  end
end
