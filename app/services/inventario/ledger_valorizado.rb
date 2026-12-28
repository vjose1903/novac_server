require 'bigdecimal'

module Inventario
  class LedgerValorizado
    DECIMALES_CANTIDAD = 12
    DECIMALES_COSTO = 10
    DECIMALES_COSTO_MOVIMIENTO = 27
    DECIMALES_VALOR = 8
    DECIMALES_PROMEDIO = 12
    DIGITOS_ENTEROS_CANTIDAD = 18
    DIGITOS_ENTEROS_COSTO = 14
    DIGITOS_ENTEROS_VALOR = 16
    TIPOS = %w[apertura compra recepcion_compra venta ajuste_inicial ajuste_inventario devolucion_venta devolucion_compra transferencia_produccion regularizacion_faltante reversa reversa_parcial_regularizacion asignacion_faltante_regularizada].freeze

    class Error < StandardError; end
    Resultado = Struct.new(:movimiento, :saldo, keyword_init: true)

    def self.registrar!(articulo:, origen:, origen_detalle:, direccion:, tipo:, fecha_efectiva:,
      cantidad_base:, actor:, request_key:, costo_unitario_funcional: nil,
      movimiento_venta_origen: nil,
      reversa_de: nil, apertura_inventario_detalle: nil,
      reversion_asignacion_regularizacion_faltante: nil, valor_funcional_snapshot: nil,
      asignacion_faltante_nota_credito: nil)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        validar_fuentes!(articulo, origen, origen_detalle, actor)
        request_key = validar_key!(request_key)
        fecha = parsear_fecha(fecha_efectiva)
        Contabilidad::ReconocimientoVentaElectronica.validar_fecha_inventario!(articulo.id, fecha)
        tipo = tipo.to_s
        direccion = direccion.to_s
        validar_tipo!(tipo, direccion, origen, origen_detalle, articulo, apertura_inventario_detalle, reversa_de,
          movimiento_venta_origen, reversion_asignacion_regularizacion_faltante, valor_funcional_snapshot,
          asignacion_faltante_nota_credito, costo_unitario_funcional, cantidad_base)
        cantidad = decimal_no_negativo(cantidad_base, 'La cantidad base no es válida.')
        validar_precision!(cantidad, DECIMALES_CANTIDAD, DIGITOS_ENTEROS_CANTIDAD, 'La cantidad base')
        costo = costo_unitario_funcional.nil? ? nil : decimal_no_negativo(costo_unitario_funcional, 'El costo unitario funcional no es válido.')
        valor_funcional_snapshot = if valor_funcional_snapshot.nil?
          nil
        else
          decimal_no_negativo(valor_funcional_snapshot, 'El valor WAC snapshot no es válido.')
        end
        decimales_costo = %w[compra recepcion_compra venta ajuste_inventario devolucion_venta devolucion_compra transferencia_produccion reversa reversa_parcial_regularizacion asignacion_faltante_regularizada].include?(tipo) ? DECIMALES_COSTO_MOVIMIENTO : DECIMALES_COSTO
        validar_precision!(costo, decimales_costo, DIGITOS_ENTEROS_COSTO, 'El costo unitario funcional') if costo
        if tipo == 'reversa_parcial_regularizacion'
          reversion = reversion_asignacion_regularizacion_faltante
          raise Error, 'Cantidad, costo y valor WAC deben coincidir con los snapshots de la reversa parcial.' unless
            reversion && reversion.cantidad_base.to_d == cantidad &&
            reversion.costo_unitario_funcional_snapshot.to_d == costo &&
            reversion.valor_wac_snapshot.to_d == valor_funcional_snapshot.to_d && valor_funcional_snapshot.to_d.positive?
          validar_precision!(valor_funcional_snapshot, DECIMALES_VALOR, DIGITOS_ENTEROS_VALOR, 'El valor WAC histórico')
        elsif tipo == 'asignacion_faltante_regularizada'
          asignacion = asignacion_faltante_nota_credito
          raise Error, 'Cantidad, costo y valor WAC deben coincidir con los snapshots de asignación regularizada.' unless
            asignacion&.persisted? && asignacion.estado == 'pendiente' && asignacion.segmento == 'regularizado' &&
            asignacion.cantidad_base.to_d == cantidad && asignacion.costo_unitario_wac_snapshot.to_d == costo &&
            asignacion.valor_wac_snapshot.to_d == valor_funcional_snapshot.to_d && valor_funcional_snapshot.to_d.positive?
          validar_precision!(valor_funcional_snapshot, DECIMALES_VALOR, DIGITOS_ENTEROS_VALOR, 'El valor WAC asignado')
        elsif tipo == 'transferencia_produccion' && direccion == 'entrada' && valor_funcional_snapshot.present?
          detalle = origen_detalle
          ingredientes = detalle.is_a?(DetalleProduccion) ? detalle.ingredientes_produccion.to_a : []
          movimientos = ingredientes.map do |i|
            MovimientoInventarioValorizado.find_by(origen_type: 'Produccion', origen_id: origen.id,
              origen_detalle_type: i.class.name, origen_detalle_id: i.id, tipo: 'transferencia_produccion', direccion: 'salida')
          end
          esperado = movimientos.compact.sum { |m| m.valor_funcional.to_d } + (detalle.costo_conversion_funcional || 0).to_d
          esperado -= ingredientes.sum { |i| (i.valor_desperdicio_funcional || 0).to_d } if detalle.tratamiento_desperdicio == 'gasto'
          raise Error, 'El valor de producción no coincide con los componentes históricos.' unless
            ingredientes.any? && movimientos.all? && esperado == valor_funcional_snapshot
          validar_precision!(valor_funcional_snapshot, DECIMALES_VALOR, DIGITOS_ENTEROS_VALOR, 'El valor terminado')
        end
        if reversa_de && (reversa_de.cantidad_base.to_d != cantidad || reversa_de.costo_unitario_funcional.to_d != costo)
          raise Error, 'Cantidad y costo de la reversa deben coincidir exactamente con el movimiento original.'
        end
        validar_cantidad!(cantidad, tipo)

        fingerprint = fingerprint_for(origen, origen_detalle, articulo, fecha, tipo, direccion, cantidad, costo,
          reversa_de, actor, movimiento_venta_origen, reversion_asignacion_regularizacion_faltante,
          valor_funcional_snapshot, asignacion_faltante_nota_credito)
        existente = Inventario::Ledger.buscar_reintento!(request_key: request_key, fingerprint: fingerprint)
        if existente
          saldo_existente = SaldoInventarioValorizado.find_by!(articulo_id: articulo.id)
          next Resultado.new(movimiento: existente, saldo: saldo_existente)
        end

        PeriodoFiscal.with_open_period_for!(fecha)
        saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: articulo.id)
        if tipo == 'apertura'
          if saldo || MovimientoInventarioValorizado.where(articulo_id: articulo.id).exists?
            raise Error, 'El artículo ya tiene saldo valorizado o movimientos; no se puede registrar otra apertura.'
          end
          saldo = SaldoInventarioValorizado.new(articulo: articulo, cantidad_base: 0, valor_funcional: 0, costo_promedio_funcional: 0)
        else
          if tipo == 'ajuste_inicial'
            unless ajuste_inicial_permitido?(articulo: articulo, ajuste: origen, fecha: fecha, saldo: saldo)
              raise Error, 'El ajuste inicial no cumple las condiciones para iniciar el saldo valorizado.'
            end
            saldo ||= SaldoInventarioValorizado.new(articulo: articulo, cantidad_base: 0, valor_funcional: 0, costo_promedio_funcional: 0)
          end
          if tipo == 'recepcion_compra' && saldo.nil?
            raise Error, 'La recepción requiere una apertura de inventario aprobada para el artículo.' unless apertura_aprobada_para?(articulo)
            saldo = SaldoInventarioValorizado.new(articulo: articulo, cantidad_base: 0, valor_funcional: 0, costo_promedio_funcional: 0)
          end
          if tipo == 'compra' && saldo.nil?
            unless compra_inicial_permitida?(articulo: articulo, factura: origen, fecha: fecha, saldo: nil)
              raise Error, 'El artículo no tiene saldo valorizado inicial. Después de la apertura, registre primero una compra con la política Compra inicial o complete un ajuste aprobado.'
            end
            saldo = SaldoInventarioValorizado.new(articulo: articulo, cantidad_base: 0, valor_funcional: 0, costo_promedio_funcional: 0)
          end
          raise Error, 'El artículo no tiene saldo valorizado inicial aprobado.' unless saldo
          if tipo == 'compra' && !apertura_aprobada_para?(articulo) && !compra_inicial_permitida?(articulo: articulo, factura: origen, fecha: fecha, saldo: saldo)
            raise Error, 'El artículo no tiene una apertura inicial aprobada ni un saldo inicial creado mediante su primera compra valorizada.'
          end
          validar_saldo_existente!(saldo)
        end

        ultimo = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(fecha_efectiva: :desc, id: :desc).first
        if ultimo && fecha < ultimo.fecha_efectiva
          raise Error, "No se permite el movimiento retroactivo del artículo ##{articulo.id}: el movimiento valorizado ##{ultimo.id} tiene fecha #{ultimo.fecha_efectiva}. Use una corrección autorizada en un período abierto."
        end

        if direccion == 'salida' && (saldo.nil? || cantidad > saldo.cantidad_base.to_d)
          raise Error, ConfiguracionCosteo.mensaje_bloqueo_salida_negativa
        end

        resultado_saldo = calcular_saldo!(saldo, tipo, direccion, cantidad, costo, reversa_de, valor_funcional_snapshot)
        if tipo == 'apertura'
          detalle = apertura_inventario_detalle
          consistente = detalle.cantidad_base.to_d == cantidad &&
            detalle.costo_unitario_funcional.to_d == resultado_saldo.fetch(:costo_movimiento) &&
            detalle.valor_funcional.to_d == resultado_saldo.fetch(:valor_movimiento)
          raise Error, 'La cantidad o el costo no coincide con el detalle aprobado de apertura.' unless consistente
        end
        saldo.assign_attributes(
          cantidad_base: resultado_saldo.fetch(:cantidad_base),
          valor_funcional: resultado_saldo.fetch(:valor_funcional),
          costo_promedio_funcional: resultado_saldo.fetch(:costo_promedio_funcional)
        )
        saldo.save!

        movimiento = MovimientoInventarioValorizado.create!(
          articulo: articulo,
          apertura_inventario_detalle: apertura_inventario_detalle,
          movimiento_venta_origen: movimiento_venta_origen,
          reversion_asignacion_regularizacion_faltante: reversion_asignacion_regularizacion_faltante,
          asignacion_faltante_nota_credito: asignacion_faltante_nota_credito,
          origen: origen,
          origen_detalle: origen_detalle,
          reversa_de: reversa_de,
          fecha_efectiva: fecha,
          tipo: tipo,
          direccion: direccion,
          cantidad_base: cantidad,
          costo_unitario_funcional: resultado_saldo.fetch(:costo_movimiento),
          valor_funcional: resultado_saldo.fetch(:valor_movimiento),
          user: actor,
          request_key: request_key,
          request_fingerprint: fingerprint
        )
        Resultado.new(movimiento: movimiento, saldo: saldo)
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    rescue Inventario::Ledger::Error => error
      raise Error, error.message
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.revertir!(movimiento:, fecha_efectiva:, actor:, request_key:, lote_ids: nil, sufijo_neutro_reversa_ids: nil)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        original = MovimientoInventarioValorizado.lock.find(movimiento.id)
        if EvidenciaUltimoCosto.exists?(movimiento_fuente_id: original.id, tipo: 'provisional')
          raise Error, 'La entrada respalda costos provisionales históricos; requiere una corrección compensatoria autorizada.'
        end
        raise Error, 'No se puede revertir una reversa; no se permiten reversas encadenadas.' if original.tipo == 'reversa'
        if original.tipo == 'apertura' && original.cantidad_base.to_d.zero?
          raise Error, 'La apertura no tiene cantidad ni valor que se deban revertir.'
        end
        request_key = validar_key!(request_key)
        fecha = parsear_fecha(fecha_efectiva)
        direccion = original.direccion == 'entrada' ? 'salida' : 'entrada'
        fingerprint = fingerprint_for(
          original.origen, original.origen_detalle, original.articulo, fecha, 'reversa', direccion,
          BigDecimal(original.cantidad_base.to_s), BigDecimal(original.costo_unitario_funcional.to_s), original, actor
        )
        existente = Inventario::Ledger.buscar_reintento!(request_key: request_key, fingerprint: fingerprint)
        if existente
          saldo_existente = SaldoInventarioValorizado.find_by!(articulo_id: original.articulo_id)
          next Resultado.new(movimiento: existente, saldo: saldo_existente)
        end

        PeriodoFiscal.with_open_period_for!(fecha)
        raise Error, 'El movimiento ya tiene una reversa.' if original.reverso.present?
        raise Error, 'La fecha de reversa no puede ser anterior al movimiento.' if fecha < original.fecha_efectiva
        ultimo = MovimientoInventarioValorizado.where(articulo_id: original.articulo_id).order(fecha_efectiva: :desc, id: :desc).first
        reversa_del_lote = ultimo&.tipo == 'reversa' && (
          (lote_ids.present? && lote_ids.include?(ultimo.reversa_de_id)) ||
          Array(sufijo_neutro_reversa_ids).include?(ultimo.id)
        )
        reversa_regularizada_hermana = ultimo&.tipo == 'reversa_parcial_regularizacion' &&
          Array(sufijo_neutro_reversa_ids).include?(ultimo.id) &&
          (reversion = ReversionAsignacionRegularizacionFaltante.find_by(movimiento_wac_id: ultimo.id))&.then do |row|
            row.exacta_para_asignacion_nc?(row.asignacion_faltante_nota_credito)
          end
        unless ultimo&.id == original.id || reversa_del_lote
          unless reversa_regularizada_hermana
            raise Error, 'Solo se puede revertir el último movimiento valorizado del artículo; los reprocesos retroactivos aún no están habilitados.'
          end
        end

        registrar!(
          articulo: original.articulo,
          origen: original.origen,
          origen_detalle: original.origen_detalle,
          direccion: direccion,
          tipo: 'reversa',
          fecha_efectiva: fecha,
          cantidad_base: original.cantidad_base,
          costo_unitario_funcional: original.costo_unitario_funcional,
          actor: actor,
          request_key: request_key,
          reversa_de: original
        )
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    rescue Inventario::Ledger::Error => error
      raise Error, error.message
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.revertir_lote!(movimientos:, fecha_efectiva:, actor:, request_key_prefix:, tipo_esperado: 'devolucion_venta', &clave)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        filas = Array(movimientos).compact.uniq { |movimiento| movimiento.id }
        raise Error, 'No hay movimientos valorizados para revertir.' if filas.empty?
        unless %w[devolucion_venta devolucion_compra].include?(tipo_esperado) && filas.all? { |movimiento| movimiento.tipo == tipo_esperado }
          raise Error, 'El lote debe contener únicamente devoluciones del tipo esperado.'
        end

        neutral_reversals_by_article = {}
        filas.group_by(&:articulo_id).each do |articulo_id, movimientos_articulo|
          ids_lote = movimientos_articulo.map(&:id).sort
          sufijo = MovimientoInventarioValorizado.where(articulo_id: articulo_id)
            .where('id >= ?', ids_lote.first).order(:id).lock.to_a
          sufijo_ids = sufijo.map(&:id)
          raise Error, 'La devolución seleccionada ya tiene movimientos reversados.' unless (ids_lote & sufijo_ids).length == ids_lote.length

          reversas_neutras = []
          filas_por_id = sufijo.index_by(&:id)
          sufijo.each do |fila|
            if ids_lote.include?(fila.id)
              unless fila.tipo == tipo_esperado && fila.reverso.blank?
                raise Error, 'La devolución seleccionada ya está reversada o no es un movimiento de devolución.'
              end
              next
            end

            if fila.tipo == 'reversa'
              anterior = fila.reversa_de
              unless anterior && filas_por_id.key?(anterior.id) && !ids_lote.include?(anterior.id) &&
                     anterior.reverso&.id == fila.id && reversa_exacta?(anterior, fila)
                raise Error, 'No se puede cancelar la devolución: el ledger contiene una reversa sin su movimiento compensado dentro del sufijo.'
              end
              next
            end

            reversa = fila.reverso
            unless reversa && filas_por_id.key?(reversa.id) && reversa.tipo == 'reversa' &&
                   reversa_exacta?(fila, reversa)
              raise Error, 'No se puede cancelar la devolución: existen movimientos posteriores o intercalados no compensados para el artículo.'
            end
            reversas_neutras << reversa.id
          end
          neutral_reversals_by_article[articulo_id] = reversas_neutras
        end

        filas.sort_by { |movimiento| [movimiento.articulo_id, movimiento.id] }.reverse_each.map do |movimiento|
          ids_articulo = filas.select { |fila| fila.articulo_id == movimiento.articulo_id }.map(&:id)
          revertir!(
            movimiento: movimiento,
            fecha_efectiva: fecha_efectiva,
            actor: actor,
            request_key: clave ? clave.call(movimiento) : "#{request_key_prefix}:#{movimiento.id}",
            lote_ids: ids_articulo,
            sufijo_neutro_reversa_ids: neutral_reversals_by_article.fetch(movimiento.articulo_id)
          )
        end
      end
    end

    def self.revertir_ventas_lote!(movimientos:, fecha_efectiva:, actor:, request_key_prefix:)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        filas = Array(movimientos).compact.uniq { |movimiento| movimiento.id }
        raise Error, 'No hay salidas de venta valorizadas para revertir.' if filas.empty?
        raise Error, 'El lote solo admite salidas WAC de venta.' unless filas.all? { |movimiento| movimiento.tipo == 'venta' && movimiento.direccion == 'salida' }

        neutral_reversals_by_article = {}
        filas.group_by(&:articulo_id).each do |articulo_id, movimientos_articulo|
          ids_lote = movimientos_articulo.map(&:id).sort
          sufijo = MovimientoInventarioValorizado.where(articulo_id: articulo_id)
            .where('id >= ?', ids_lote.first).order(:id).lock.to_a
          ids_sufijo = sufijo.map(&:id)
          raise Error, 'Una salida WAC seleccionada ya no está en el historial activo.' unless (ids_lote & ids_sufijo).length == ids_lote.length

          reversas_neutras = []
          filas_por_id = sufijo.index_by(&:id)
          sufijo.each do |fila|
            if ids_lote.include?(fila.id)
              unless fila.tipo == 'venta' && fila.direccion == 'salida' && fila.reverso.blank?
                raise Error, 'Una salida WAC seleccionada ya está reversada o no corresponde a una venta.'
              end
              next
            end

            if fila.tipo == 'reversa'
              anterior = fila.reversa_de
              unless anterior && filas_por_id.key?(anterior.id) && !ids_lote.include?(anterior.id) &&
                     anterior.reverso&.id == fila.id && reversa_exacta?(anterior, fila)
                raise Error, 'No se puede revertir el despacho: el historial contiene una reversa no emparejada dentro del sufijo.'
              end
              next
            end

            reversa = fila.reverso
            unless reversa && filas_por_id.key?(reversa.id) && reversa.tipo == 'reversa' && reversa_exacta?(fila, reversa)
              raise Error, 'No se puede revertir el despacho: hay movimientos WAC posteriores no compensados o intercalados.'
            end
            reversas_neutras << reversa.id
          end
          neutral_reversals_by_article[articulo_id] = reversas_neutras
        end

        filas.sort_by { |movimiento| [movimiento.articulo_id, movimiento.id] }.reverse_each.map do |movimiento|
          ids_articulo = filas.select { |fila| fila.articulo_id == movimiento.articulo_id }.map(&:id)
          revertir!(
            movimiento: movimiento,
            fecha_efectiva: fecha_efectiva,
            actor: actor,
            request_key: "#{request_key_prefix}:#{movimiento.id}",
            lote_ids: ids_articulo,
            sufijo_neutro_reversa_ids: neutral_reversals_by_article.fetch(movimiento.articulo_id)
          )
        end
      end
    end

    def self.revertir_transferencias_produccion_lote!(movimientos:, fecha_efectiva:, actor:, request_key_prefix:)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        filas = Array(movimientos).compact.uniq { |movimiento| movimiento.id }
        raise Error, 'No hay movimientos WAC de producción para revertir.' if filas.empty?
        unless filas.all? { |movimiento| movimiento.tipo == 'transferencia_produccion' && %w[entrada salida].include?(movimiento.direccion) }
          raise Error, 'El lote solo admite movimientos de transferencia WAC de producción.'
        end

        neutral_reversals_by_article = {}
        filas.group_by(&:articulo_id).each do |articulo_id, movimientos_articulo|
          ids_lote = movimientos_articulo.map(&:id).sort
          sufijo = MovimientoInventarioValorizado.where(articulo_id: articulo_id)
            .where('id >= ?', ids_lote.first).order(:id).lock.to_a
          raise Error, 'Una transferencia WAC de producción ya no está en el historial activo.' unless (ids_lote & sufijo.map(&:id)).length == ids_lote.length

          filas_por_id = sufijo.index_by(&:id)
          reversas_neutras = []
          sufijo.each do |fila|
            if ids_lote.include?(fila.id)
              unless fila.tipo == 'transferencia_produccion' && fila.reverso.blank?
                raise Error, 'Una transferencia WAC de producción ya está reversada o no pertenece al lote.'
              end
              next
            end

            if fila.tipo == 'reversa'
              original = fila.reversa_de
              exacta = original && !ids_lote.include?(original.id) &&
                original.reverso&.id == fila.id && fila.reversa_de_id == original.id &&
                fila.articulo_id == original.articulo_id && fila.origen_type == original.origen_type &&
                fila.origen_id == original.origen_id && fila.origen_detalle_type == original.origen_detalle_type &&
                fila.origen_detalle_id == original.origen_detalle_id && fila.direccion != original.direccion &&
                fila.cantidad_base.to_d == original.cantidad_base.to_d &&
                fila.costo_unitario_funcional.to_d == original.costo_unitario_funcional.to_d &&
                fila.valor_funcional.to_d == original.valor_funcional.to_d
              raise Error, 'No se puede revertir la producción: existe una reversa posterior sin su origen compensado en el ledger.' unless exacta
              reversas_neutras << fila.id
              next
            end

            reversa = fila.reverso
            exacta = reversa && filas_por_id.key?(reversa.id) && reversa.tipo == 'reversa' &&
              reversa.reversa_de_id == fila.id && reversa.articulo_id == fila.articulo_id &&
              reversa.origen_type == fila.origen_type && reversa.origen_id == fila.origen_id &&
              reversa.origen_detalle_type == fila.origen_detalle_type && reversa.origen_detalle_id == fila.origen_detalle_id &&
              reversa.direccion != fila.direccion && reversa.cantidad_base.to_d == fila.cantidad_base.to_d &&
              reversa.costo_unitario_funcional.to_d == fila.costo_unitario_funcional.to_d && reversa.valor_funcional.to_d == fila.valor_funcional.to_d
            raise Error, 'No se puede revertir la producción: hay movimientos WAC posteriores o intercalados sin compensación exacta.' unless exacta
            reversas_neutras << reversa.id
          end
          neutral_reversals_by_article[articulo_id] = reversas_neutras
        end

        filas.sort_by { |movimiento| [movimiento.articulo_id, movimiento.id] }.reverse_each.map do |movimiento|
          ids_articulo = filas.select { |fila| fila.articulo_id == movimiento.articulo_id }.map(&:id)
          revertir!(
            movimiento: movimiento, fecha_efectiva: fecha_efectiva, actor: actor,
            request_key: "#{request_key_prefix}:#{movimiento.id}", lote_ids: ids_articulo,
            sufijo_neutro_reversa_ids: neutral_reversals_by_article.fetch(movimiento.articulo_id)
          )
        end
      end
    end

    def self.reversa_exacta?(original, reversa)
      reversa.reversa_de_id == original.id && reversa.articulo_id == original.articulo_id &&
        reversa.origen_type == original.origen_type && reversa.origen_id == original.origen_id &&
        reversa.origen_detalle_type == original.origen_detalle_type && reversa.origen_detalle_id == original.origen_detalle_id &&
        reversa.direccion != original.direccion && reversa.cantidad_base.to_d == original.cantidad_base.to_d &&
        reversa.costo_unitario_funcional.to_d == original.costo_unitario_funcional.to_d &&
        reversa.valor_funcional.to_d == original.valor_funcional.to_d
    end
    private_class_method :reversa_exacta?

    def self.calcular_saldo!(saldo, tipo, direccion, cantidad, costo, reversa_de, valor_funcional_snapshot = nil)
      cantidad_actual = BigDecimal(saldo.cantidad_base.to_s)
      valor_actual = BigDecimal(saldo.valor_funcional.to_s)
      promedio_actual = BigDecimal(saldo.costo_promedio_funcional.to_s)

      if reversa_de
        unless reversa_de.articulo_id == saldo.articulo_id && reversa_de.cantidad_base.to_d == cantidad
          raise Error, 'La reversa debe coincidir con el artículo y cantidad del movimiento original.'
        end
        valor_movimiento = BigDecimal(reversa_de.valor_funcional.to_s)
        costo_movimiento = BigDecimal(reversa_de.costo_unitario_funcional.to_s)
      elsif tipo == 'transferencia_produccion' && direccion == 'entrada' && valor_funcional_snapshot.present?
        raise Error, 'La entrada de producción requiere cantidad, costo y valor explícitos.' unless
          cantidad.positive? && costo&.positive? && valor_funcional_snapshot.positive? &&
          (cantidad * costo).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP) == valor_funcional_snapshot
        costo_movimiento = costo
        valor_movimiento = valor_funcional_snapshot
      elsif %w[reversa_parcial_regularizacion asignacion_faltante_regularizada].include?(tipo) ||
          (tipo == 'devolucion_compra' && costo.present? && valor_funcional_snapshot.present?)
        direccion_esperada = %w[reversa_parcial_regularizacion devolucion_compra].include?(tipo) ? 'salida' : 'entrada'
        unless direccion == direccion_esperada && cantidad.positive? && costo&.positive? && valor_funcional_snapshot&.positive?
          raise Error, "El movimiento WAC especial requiere #{direccion_esperada}, cantidad, costo y valor histórico positivos."
        end
        costo_movimiento = costo
        valor_movimiento = valor_funcional_snapshot
      elsif direccion == 'entrada'
        if cantidad.positive? && (costo.nil? || !costo.positive?)
          raise Error, 'El costo unitario debe ser mayor que cero para una entrada valorizada.'
        end
        if cantidad.zero? && (tipo != 'apertura' || costo.nil? || !costo.zero?)
          raise Error, 'Una entrada sin cantidad solo se permite para una apertura con costo cero.'
        end
        costo_movimiento = costo || BigDecimal('0')
        valor_movimiento = (cantidad * costo_movimiento).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        if cantidad.positive? && !valor_movimiento.positive?
          raise Error, 'La entrada produce un valor funcional menor a la precisión contable permitida.'
        end
      else
        raise Error, 'No se puede valorar una salida sin saldo positivo.' unless cantidad.positive? && cantidad_actual.positive? && promedio_actual.positive?
        raise Error, 'La cantidad de salida supera el saldo valorizado disponible.' if cantidad > cantidad_actual
        costo_historico_autorizado = %w[reversa_parcial_regularizacion devolucion_compra].include?(tipo)
        raise Error, 'No se acepta costo enviado para una salida; el costo debe derivarse del promedio vigente.' if
          costo.present? && tipo != 'reversa' && !costo_historico_autorizado
        valor_movimiento = cantidad == cantidad_actual ? valor_actual : (cantidad * promedio_actual).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        costo_movimiento = (valor_movimiento / cantidad).round(DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
      end
      validar_precision!(costo_movimiento, DECIMALES_COSTO_MOVIMIENTO, DIGITOS_ENTEROS_COSTO, 'El costo unitario del movimiento')

      if direccion == 'entrada'
        cantidad_nueva = cantidad_actual + cantidad
        valor_nuevo = valor_actual + valor_movimiento
      else
        cantidad_nueva = cantidad_actual - cantidad
        valor_nuevo = valor_actual - valor_movimiento
        if tipo == 'devolucion_compra' && cantidad_nueva.zero? && !valor_nuevo.zero?
          raise Error, 'La devolución dejaría valor WAC sin unidades. Concilie el costo de origen con el saldo o use la política de promedio vigente.'
        end
        raise Error, 'La salida excede el valor funcional del saldo valorizado.' if valor_nuevo.negative?
      end

      if cantidad_nueva.zero?
        valor_nuevo = BigDecimal('0')
        promedio_nuevo = BigDecimal('0')
      else
        raise Error, 'El saldo valorizado no puede quedar con valor cero y cantidad positiva.' unless valor_nuevo.positive?
        promedio_nuevo = (valor_nuevo / cantidad_nueva).round(DECIMALES_PROMEDIO, BigDecimal::ROUND_HALF_UP)
      end

      validar_precision!(cantidad_nueva, DECIMALES_CANTIDAD, DIGITOS_ENTEROS_CANTIDAD, 'El saldo de cantidad')
      validar_precision!(valor_nuevo, DECIMALES_VALOR, DIGITOS_ENTEROS_VALOR, 'El saldo de valor')
      {
        cantidad_base: cantidad_nueva,
        valor_funcional: valor_nuevo,
        costo_promedio_funcional: promedio_nuevo,
        valor_movimiento: valor_movimiento,
        costo_movimiento: costo_movimiento
      }
    end
    private_class_method :calcular_saldo!

    def self.validar_saldo_existente!(saldo)
      return unless saldo.cantidad_base.to_d.positive?
      return if saldo.valor_funcional.to_d.positive? && saldo.costo_promedio_funcional.to_d.positive?

      raise Error, 'El saldo valorizado existente tiene cantidad sin valor o costo promedio válido; debe corregirse antes de registrar movimientos.'
    end
    private_class_method :validar_saldo_existente!

    def self.validar_fuentes!(articulo, origen, origen_detalle, actor)
      raise Error, 'El artículo debe estar registrado.' unless articulo&.persisted?
      raise Error, 'El origen y su detalle deben estar registrados.' unless origen&.persisted? && origen_detalle&.persisted?
      raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
      if origen_detalle.respond_to?(:articulo_id) && origen_detalle.articulo_id != articulo.id
        raise Error, 'El detalle origen no corresponde al artículo indicado.'
      end
    end
    private_class_method :validar_fuentes!

    def self.validar_tipo!(tipo, direccion, origen, origen_detalle, articulo, apertura_detalle, reversa_de,
      movimiento_venta_origen, reversion_parcial, valor_snapshot, asignacion_nc, costo, cantidad_base)
      cantidad = decimal_no_negativo(cantidad_base, 'La cantidad base no es válida.')
      raise Error, 'El tipo de movimiento valorizado no es válido.' unless TIPOS.include?(tipo)
      raise Error, 'La dirección del movimiento valorizado no es válida.' unless %w[entrada salida].include?(direccion)
      if tipo == 'apertura'
        consistente = direccion == 'entrada' && origen.is_a?(AperturaInventario) &&
          origen_detalle.is_a?(AperturaInventarioDetalle) &&
          origen_detalle.apertura_inventario_id == origen.id &&
          origen_detalle.articulo_id == articulo.id && apertura_detalle&.id == origen_detalle.id && reversa_de.nil?
        raise Error, 'La identidad del movimiento de apertura no coincide con su detalle y artículo.' unless consistente
      elsif tipo == 'compra'
        consistente = direccion == 'entrada' && origen.is_a?(CabeceraFactura) &&
          origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
          origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id &&
          origen_detalle.articulo_id == articulo.id && apertura_detalle.nil? && reversa_de.nil?
        raise Error, 'La identidad del movimiento valorizado de compra no coincide con su factura y línea.' unless consistente
      elsif tipo == 'recepcion_compra'
        consistente = direccion == 'entrada' && origen.is_a?(RecepcionCompra) && origen_detalle.is_a?(RecepcionCompraDetalle) &&
          origen_detalle.recepcion_compra_id == origen.id && origen_detalle.articulo_id == articulo.id &&
          origen_detalle.cantidad_base.to_d == cantidad && origen_detalle.costo_unitario_funcional.to_d == costo.to_d &&
          apertura_detalle.nil? && reversa_de.nil?
        raise Error, 'La recepción WAC requiere el detalle de recepción y costo exactos.' unless consistente
      elsif tipo == 'venta'
        adelantada_al_facturar = origen.is_a?(CabeceraFactura) && origen.is_adelantada? &&
          Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(origen)
        factura_adelantada_al_conducir = origen.is_a?(CabeceraConduce) && origen_detalle.is_a?(DetalleConduce) &&
          origen_detalle.cabecera_conduce_id == origen.id && origen_detalle.evento_salida_factura_adelantada == 'al_conducir' &&
          origen_detalle.detalle_factura&.cabecera_factura&.then do |factura|
            factura.is_adelantada? && factura.estado? && factura.tipo.to_s.downcase == 'venta' &&
              factura.evento_salida_factura_adelantada == 'al_conducir' &&
              origen_detalle.detalle_factura_id.present? && origen_detalle.detalle_factura.articulo_id == articulo.id
          end
        conduce_independiente = origen.is_a?(CabeceraConduce) && origen_detalle.is_a?(DetalleConduce) &&
          origen_detalle.cabecera_conduce_id == origen.id && origen_detalle.articulo_id == articulo.id &&
          ConducesIndependientesDisponibles.fuente_fisica_exacta?(origen_detalle, fecha: origen.fecha_equivalente)
        factura_normal_o_al_facturar = origen.is_a?(CabeceraFactura) && origen.tipo.to_s.downcase == 'venta' &&
          (!origen.is_adelantada? || adelantada_al_facturar) && !origen.is_nota? && origen.pre_factura.blank? &&
          origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id &&
          origen_detalle.articulo_id == articulo.id
        consistente = direccion == 'salida' && (factura_normal_o_al_facturar || factura_adelantada_al_conducir || conduce_independiente) &&
          apertura_detalle.nil? && reversa_de.nil?
        raise Error, 'La identidad de la salida valorizada no coincide con una factura o conduce y su salida física verificable.' unless consistente
      elsif tipo == 'ajuste_inventario'
        consistente = origen.is_a?(AjusteInventario) && origen.estado == 'aprobada' &&
          origen.articulo_id == articulo.id && origen_detalle == origen && apertura_detalle.nil? && reversa_de.nil? &&
          !origen.diferencia.zero? && direccion == (origen.diferencia.positive? ? 'entrada' : 'salida')
        raise Error, 'La identidad y dirección del movimiento deben coincidir con el ajuste aprobado.' unless consistente
      elsif tipo == 'ajuste_inicial'
        consistente = direccion == 'entrada' && origen.is_a?(AjusteExistenciaInicial) &&
          origen.estado == 'aprobada' && origen.articulo_id == articulo.id &&
          origen_detalle.is_a?(AjusteExistenciaInicial) && origen_detalle.id == origen.id &&
          origen_detalle.articulo_id == articulo.id && apertura_detalle.nil? && reversa_de.nil?
        raise Error, 'La identidad del movimiento valorizado no coincide con el ajuste inicial aprobado.' unless consistente
      elsif tipo == 'devolucion_venta'
        nota_credito = origen.is_a?(Nota) &&
          [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.include?(origen.tipo_factura_id) &&
          origen_detalle.is_a?(DetalleFacturaNota) && origen_detalle.factura_aplicada&.nota_id == origen.id &&
          origen_detalle.articulo_id == articulo.id
        fuente_factura = nota_credito && origen_detalle.factura_aplicada.cabecera_factura_id == origen_detalle.detalle_factura&.cabecera_factura_id &&
          movimiento_venta_origen&.persisted? && movimiento_venta_origen.tipo == 'venta' &&
          movimiento_venta_origen.direccion == 'salida' && movimiento_venta_origen.articulo_id == articulo.id &&
          movimiento_venta_origen.origen_detalle_type == 'DetalleFactura' &&
          movimiento_venta_origen.origen_detalle_id == origen_detalle.detalle_factura_id &&
          origen_detalle.cantidad_en_unidades.to_d == cantidad
        fuente_conduce_asignado = nota_credito &&
          origen_detalle.factura_aplicada.cabecera_factura&.is_adelantada? &&
          origen_detalle.factura_aplicada.cabecera_factura&.evento_salida_factura_adelantada == 'al_conducir' &&
          movimiento_venta_origen&.persisted? && movimiento_venta_origen.tipo == 'venta' &&
          movimiento_venta_origen.direccion == 'salida' && movimiento_venta_origen.articulo_id == articulo.id &&
          movimiento_venta_origen.origen_type == 'CabeceraConduce' && movimiento_venta_origen.origen_detalle_type == 'DetalleConduce' &&
          AsignacionDespachoNotaCredito.exists?(
            detalle_factura_nota_id: origen_detalle.id,
            detalle_conduce_id: movimiento_venta_origen.origen_detalle_id,
            cantidad_base: cantidad
          )
        fuente_conduce_asignado ||= nota_credito && AsignacionDespachoNotaCredito.fuente_independiente_valida?(
          detalle: origen_detalle, movimiento: movimiento_venta_origen, articulo_id: articulo.id, cantidad: cantidad
        )
        consistente = direccion == 'entrada' && (fuente_factura || fuente_conduce_asignado) && reversa_de.nil? && apertura_detalle.nil?
        raise Error, 'La devolución valorizada debe enlazarse a una nota de crédito, su línea y la salida WAC original.' unless consistente
      elsif tipo == 'devolucion_compra'
        detalle = origen_detalle
        fuente = origen.is_a?(NotaCreditoCompra) && detalle.is_a?(DetalleNotaCreditoCompra) &&
          detalle.nota_credito_compra_id == origen.id && detalle.naturaleza == 'devolucion_fisica' &&
          detalle.detalle_factura&.cabecera_factura_id == origen.cabecera_factura_id &&
          detalle.articulo_id == articulo.id && detalle.cantidad_base.to_d.positive? &&
          Inventario::FuenteDevolucionCompra.valida?(detalle.detalle_factura, detalle.movimiento_inventario_valorizado)
        costo_origen = costo.present? && valor_snapshot.present? &&
          costo.to_d == detalle.costo_unitario_wac_funcional_snapshot.to_d &&
          valor_snapshot.to_d == (costo.to_d * detalle.cantidad_base.to_d).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        consistente = direccion == 'salida' && fuente && apertura_detalle.nil? && reversa_de.nil? &&
          movimiento_venta_origen.nil? && reversion_parcial.nil? && asignacion_nc.nil? &&
          ((costo.nil? && valor_snapshot.nil?) || costo_origen)
        raise Error, 'La devolución de compra requiere la nota, cantidad y movimiento WAC de compra exactos.' unless consistente
      elsif tipo == 'transferencia_produccion'
        detalle_terminado = origen_detalle.is_a?(DetalleProduccion) && origen_detalle.produccion_id == origen.id &&
          origen_detalle.articulo_id == articulo.id
        detalle_ingrediente = origen_detalle.is_a?(DetalleProduccionIngrediente) &&
          origen_detalle.detalle_produccion&.produccion_id == origen.id && origen_detalle.articulo_id == articulo.id
        consistente = origen.is_a?(Produccion) && reversa_de.nil? && apertura_detalle.nil? &&
          ((direccion == 'entrada' && detalle_terminado) || (direccion == 'salida' && detalle_ingrediente))
        raise Error, 'La transferencia valorizada debe enlazarse a la producción y al detalle exacto de producto terminado o ingrediente.' unless consistente
      elsif tipo == 'regularizacion_faltante'
        fuente = origen.is_a?(CabeceraFactura) && origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
          origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id &&
          origen_detalle.articulo_id == articulo.id && ::FuenteAsientoInventarioCompra.exists?(
            cabecera_factura_id: origen.id, detalle_factura_id: origen_detalle.id,
            articulo_id: articulo.id
          )
        autorizado = AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
          Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true
        consistente = direccion == 'salida' && fuente && autorizado && apertura_detalle.nil? && reversa_de.nil?
        raise Error, 'La salida WAC de regularización solo acepta una asignación interna habilitada y la evidencia exacta de su compra.' unless consistente
      elsif tipo == 'reversa'
        consistente = reversa_de&.persisted? && reversa_de.articulo_id == articulo.id &&
          reversa_de.tipo != 'reversa' &&
          reversa_de.origen_type == origen.class.name && reversa_de.origen_id == origen.id &&
          reversa_de.origen_detalle_type == origen_detalle.class.name && reversa_de.origen_detalle_id == origen_detalle.id &&
          reversa_de.direccion != direccion && reversa_de.reverso.blank? && apertura_detalle.nil?
        raise Error, 'La reversa debe usar el origen, detalle y artículo del movimiento original y dirección inversa.' unless consistente
      elsif tipo == 'reversa_parcial_regularizacion'
        asignacion_revertida = reversion_parcial&.asignacion_faltante_nota_credito
        original = asignacion_revertida&.movimiento_wac
        consistente = reversion_parcial&.persisted? && reversion_parcial.estado == 'pendiente' &&
          ReversionAsignacionRegularizacionFaltante::HABILITADA &&
          Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
          Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] == true &&
          asignacion_revertida&.persisted? && asignacion_revertida.estado == 'sellada' && asignacion_revertida.segmento == 'regularizado' &&
          original&.persisted? && original.tipo == AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO && original.direccion == 'entrada' &&
          original.reverso.blank? && original.asignacion_faltante_nota_credito_id == asignacion_revertida.id &&
          direccion == 'salida' && reversa_de.nil? && apertura_detalle.nil? && movimiento_venta_origen.nil? &&
          asignacion_revertida.asignacion_regularizacion_faltante_id == reversion_parcial.asignacion_regularizacion_faltante_id &&
          reversion_parcial.asignacion_regularizacion_faltante.faltante_inventario_valorizado.articulo_id == articulo.id &&
          reversion_parcial.valor_wac_snapshot.to_d == valor_snapshot.to_d &&
          origen.class.name == original.origen_type && origen.id == original.origen_id &&
          origen_detalle.class.name == original.origen_detalle_type && origen_detalle.id == original.origen_detalle_id
        raise Error, 'La salida WAC compensatoria requiere una asignación NC exacta y autorizada por el gate interno.' unless consistente
      elsif tipo == 'asignacion_faltante_regularizada'
        regularizacion = asignacion_nc&.asignacion_regularizacion_faltante
        consistente = asignacion_nc&.persisted? && asignacion_nc.estado == 'pendiente' &&
          asignacion_nc.segmento == 'regularizado' && asignacion_nc.tipo == 'asignacion' &&
          AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA &&
          Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] == true &&
          Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] == true &&
          origen.is_a?(Nota) && origen.id == asignacion_nc.nota_id &&
          origen_detalle.is_a?(DetalleFacturaNota) && origen_detalle.id == asignacion_nc.detalle_factura_nota_id &&
          origen_detalle.factura_aplicada&.nota_id == origen.id &&
          articulo.id == asignacion_nc.faltante_inventario_valorizado&.articulo_id &&
          regularizacion&.tipo == 'regularizacion' && regularizacion.reversa.blank? &&
          regularizacion.movimiento_wac&.reverso.blank? && direccion == 'entrada' && apertura_detalle.nil? &&
          reversa_de.nil? && movimiento_venta_origen.nil? && reversion_parcial.nil? &&
          origen_detalle.articulo_id == articulo.id
        raise Error, 'El WAC de asignación regularizada requiere una fila pendiente exacta y autorizada por su gate interno.' unless consistente
      elsif apertura_detalle.present?
        raise Error, 'El detalle de apertura solo puede pertenecer a un movimiento de apertura.'
      end
      raise Error, 'La reversa debe usar el tipo reversa y referir el movimiento original.' if tipo == 'reversa' && reversa_de.blank?
      raise Error, 'Solo un movimiento de reversa puede referir un movimiento anterior.' if tipo != 'reversa' && reversa_de.present?
      raise Error, 'El vínculo de reversa parcial solo se permite con el tipo reversa_parcial_regularizacion.' if
        tipo != 'reversa_parcial_regularizacion' && reversion_parcial.present?
      raise Error, 'La reversa parcial debe tener un vínculo explícito.' if
        tipo == 'reversa_parcial_regularizacion' && reversion_parcial.blank?
      raise Error, 'El snapshot de valor no está permitido para este movimiento.' if
        !%w[reversa_parcial_regularizacion devolucion_compra asignacion_faltante_regularizada transferencia_produccion].include?(tipo) && valor_snapshot.present?
      raise Error, 'La asignación NC directa solo se permite con el tipo asignacion_faltante_regularizada.' if
        tipo != 'asignacion_faltante_regularizada' && asignacion_nc.present?
      raise Error, 'El tipo asignacion_faltante_regularizada requiere un vínculo explícito a la asignación NC.' if
        tipo == 'asignacion_faltante_regularizada' && asignacion_nc.blank?
      raise Error, 'Solo una devolución de venta puede enlazarse a una salida WAC original.' if tipo != 'devolucion_venta' && movimiento_venta_origen.present?
    end
    private_class_method :validar_tipo!

    def self.ajuste_inicial_permitido?(articulo:, ajuste:, fecha:, saldo:)
      apertura = AperturaInventario.find_by(estado: 'aprobada')
      configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
      return false unless ajuste.is_a?(AjusteExistenciaInicial) && ajuste.estado == 'aprobada'
      return false unless configuracion&.existencia_inicial_articulo == 'ajuste_aprobado_con_costo'
      return false unless apertura&.aprobada_at && articulo.created_at && articulo.created_at > apertura.aprobada_at
      return false if fecha < apertura.fecha_corte || fecha < articulo.created_at.to_date
      return false unless articulo.existencia.to_d.zero?
      return false if saldo && (!saldo.cantidad_base.to_d.zero? || !saldo.valor_funcional.to_d.zero?)

      movimientos_valorizados = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(:fecha_efectiva, :id).to_a
      return false unless ciclos_ajuste_revertidos(movimientos_valorizados)&.empty?
      movimientos_fisicos = MovimientosInventario.where(articulo_id: articulo.id).order(:id).to_a
      return false unless fisicos_ajuste_revertidos?(movimientos_fisicos, articulo.id)

      true
    end
    private_class_method :ajuste_inicial_permitido?

    def self.apertura_aprobada_para?(articulo)
      MovimientoInventarioValorizado.joins(
        'INNER JOIN apertura_inventario_detalles ON apertura_inventario_detalles.id = movimientos_inventario_valorizados.apertura_inventario_detalle_id',
        'INNER JOIN apertura_inventarios ON apertura_inventarios.id = apertura_inventario_detalles.apertura_inventario_id'
      ).where(
        movimientos_inventario_valorizados: { articulo_id: articulo.id },
        tipo: 'apertura',
        direccion: 'entrada',
        apertura_inventario_detalles: { articulo_id: articulo.id },
        apertura_inventarios: { estado: 'aprobada' }
      ).exists?
    end
    private_class_method :apertura_aprobada_para?

    # La primera factura puede iniciar el ledger de un artículo creado luego
    # del balance general solo bajo la política elegida y si su entrada física
    # no está mezclada con movimientos sin valoración.
    def self.compra_inicial_permitida?(articulo:, factura:, fecha:, saldo:)
      return false unless factura.is_a?(CabeceraFactura) && factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase

      apertura = AperturaInventario.find_by(estado: 'aprobada')
      return false unless apertura&.aprobada_at && articulo.created_at && articulo.created_at > apertura.aprobada_at
      return false if fecha < apertura.fecha_corte || fecha < articulo.created_at.to_date

      movimientos_valorizados = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(:fecha_efectiva, :id).to_a
      movimientos_activos = ciclos_ajuste_revertidos(movimientos_valorizados)
      return false if movimientos_activos.nil?
      if movimientos_activos.empty?
        configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
        saldo_transitorio_cero = saldo.nil? || (saldo.cantidad_base.to_d.zero? && saldo.valor_funcional.to_d.zero?)
        return false unless configuracion&.existencia_inicial_articulo == 'compra_inicial' && saldo_transitorio_cero
      else
        primer_movimiento = movimientos_activos.first
        primer_movimiento_fecha_valida = primer_movimiento.fecha_efectiva >= articulo.created_at.to_date &&
          primer_movimiento.fecha_efectiva >= apertura.fecha_corte
        return false unless primer_movimiento_fecha_valida
        baseline_compra = primer_movimiento.tipo == 'compra' && primer_movimiento.direccion == 'entrada'
        baseline_ajuste = ajuste_inicial_valido?(primer_movimiento, articulo)
        return false unless baseline_compra || baseline_ajuste
        return false unless movimientos_activos.each_with_index.all? do |movimiento, indice|
          (indice.zero? && baseline_ajuste && movimiento.equal?(primer_movimiento)) ||
          movimiento.tipo == 'compra' && movimiento.direccion == 'entrada' ||
            movimiento.tipo == 'venta' && movimiento.direccion == 'salida' ||
            movimiento.tipo == 'reversa' && movimiento.reversa_de&.tipo == 'compra'
        end

        # Si todas las compras anteriores fueron revertidas y el saldo quedó
        # en cero, volver a iniciar el ledger requiere que la política vigente
        # siga autorizando la ruta de compra inicial.
        if saldo.nil? || saldo.cantidad_base.to_d.zero?
          configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
          return false unless configuracion&.existencia_inicial_articulo == 'compra_inicial'
        end
      end

      filas_factura = factura.detalle_facturas.where(articulo_id: articulo.id).pluck(:id)
      return false if filas_factura.empty?

      movimientos_fisicos = MovimientosInventario.where(articulo_id: articulo.id).order(:id).to_a
      movimientos_pendientes = []
      movimientos_fisicos.each do |fisico|
        direccion_fisica = OperadoresMovimiento.return_operador(fisico.accion) == '+' ? 'entrada' : 'salida'
        tipo_fisico = if fisico.evento == 'factura_entrada'
          'compra'
        elsif fisico.evento == 'factura_salida'
          'venta'
        elsif fisico.evento == 'factura_reversa'
          'reversa'
        elsif fisico.evento == 'ajuste_existencia_inicial'
          'ajuste_inicial'
        elsif fisico.evento == 'reversa_ajuste_existencia_inicial'
          'reversa'
        end
        valorizado = movimientos_valorizados.find do |movimiento|
          movimiento.origen_type == fisico.origen_type && movimiento.origen_id == fisico.origen_id &&
            movimiento.origen_detalle_type == fisico.origen_detalle_type && movimiento.origen_detalle_id == fisico.origen_detalle_id &&
            movimiento.tipo == tipo_fisico && movimiento.direccion == direccion_fisica &&
            movimiento.cantidad_base.to_d == fisico.cantidad_en_unidades.to_d && fisico.fecha_efectiva.present? &&
            fisico.fecha_efectiva.to_date == movimiento.fecha_efectiva
        end
        if valorizado
          next
        end

        detalle_factura_actual = fisico.origen_type == 'CabeceraFactura' && fisico.origen_id == factura.id &&
          fisico.origen_detalle_type == 'DetalleFactura' && filas_factura.include?(fisico.origen_detalle_id) &&
          fisico.evento == 'factura_entrada' && OperadoresMovimiento.return_operador(fisico.accion) == '+'
        return false unless detalle_factura_actual

        movimientos_pendientes << fisico
      end
      return false if movimientos_pendientes.empty?

      cantidad_pendiente = movimientos_pendientes.sum do |fisico|
        OperadoresMovimiento.return_operador(fisico.accion) == '+' ? fisico.cantidad_en_unidades.to_d : -fisico.cantidad_en_unidades.to_d
      end
      existencia_previa = articulo.existencia.to_d - cantidad_pendiente
      cantidad_valorizada = saldo&.cantidad_base&.to_d || BigDecimal('0')
      existencia_previa == cantidad_valorizada
    end
    private_class_method :compra_inicial_permitida?

    def self.ajuste_inicial_valido?(movimiento, articulo)
      return false unless movimiento.tipo == 'ajuste_inicial' && movimiento.direccion == 'entrada'

      ajuste = AjusteExistenciaInicial.find_by(id: movimiento.origen_id)
      ajuste&.estado == 'aprobada' && ajuste.articulo_id == articulo.id &&
        movimiento.origen_type == AjusteExistenciaInicial.name &&
        movimiento.origen_detalle_type == AjusteExistenciaInicial.name &&
        movimiento.origen_detalle_id == ajuste.id
    end
    private_class_method :ajuste_inicial_valido?

    def self.ciclos_ajuste_revertidos(movimientos)
      indice = 0
      while indice < movimientos.length
        original = movimientos[indice]
        break unless original.tipo == 'ajuste_inicial' && original.reverso.present?

        reversa = original.reverso
        return nil unless movimientos[indice + 1]&.id == reversa.id && reversa.tipo == 'reversa' && reversa.reversa_de_id == original.id
        indice += 2
      end
      movimientos.drop(indice)
    end
    private_class_method :ciclos_ajuste_revertidos

    def self.fisicos_ajuste_revertidos?(movimientos, articulo_id)
      return movimientos.empty? if movimientos.empty?
      return false if movimientos.length.odd?

      movimientos.each_slice(2).all? do |original, reversa|
        original.articulo_id == articulo_id && original.evento == 'ajuste_existencia_inicial' &&
          reversa.articulo_id == articulo_id && reversa.evento == 'reversa_ajuste_existencia_inicial' &&
          reversa.reversa_de_id == original.id
      end
    end
    private_class_method :fisicos_ajuste_revertidos?

    def self.validar_cantidad!(cantidad, tipo)
      raise Error, 'La cantidad del movimiento valorizado debe ser mayor que cero.' if cantidad.zero? && tipo != 'apertura'
    end
    private_class_method :validar_cantidad!

    def self.validar_key!(key)
      text = key.to_s.strip
      raise Error, 'La clave del movimiento valorizado es obligatoria.' if text.empty? || text.length > 128
      text
    end
    private_class_method :validar_key!

    def self.parsear_fecha(value)
      fecha = if value.is_a?(String)
        Date.iso8601(value)
      elsif value.respond_to?(:to_date)
        value.to_date
      end
      raise Error, 'La fecha efectiva del movimiento valorizado no es válida.' unless fecha.is_a?(Date)
      fecha
    rescue ArgumentError, TypeError, Date::Error
      raise Error, 'La fecha efectiva del movimiento valorizado no es válida.'
    end
    private_class_method :parsear_fecha

    def self.fingerprint_for(origen, origen_detalle, articulo, fecha, tipo, direccion, cantidad, costo, reversa_de, actor,
      movimiento_venta_origen = nil, reversion_parcial = nil, valor_snapshot = nil, asignacion_nc = nil)
      payload = {
        source_type: origen.class.name,
        source_id: origen.id,
        source_detail_type: origen_detalle.class.name,
        source_detail_id: origen_detalle.id,
        articulo_id: articulo.id,
        fecha_efectiva: fecha,
        tipo: tipo,
        direccion: direccion,
        cantidad_base: cantidad,
        costo_unitario_funcional: costo,
        reversa_de_id: reversa_de&.id,
        actor_id: actor&.id
      }
      payload[:movimiento_venta_origen_id] = movimiento_venta_origen.id if movimiento_venta_origen
      payload[:reversion_asignacion_regularizacion_faltante_id] = reversion_parcial.id if reversion_parcial
      payload[:valor_funcional_snapshot] = valor_snapshot if valor_snapshot
      payload[:asignacion_faltante_nota_credito_id] = asignacion_nc.id if asignacion_nc
      Inventario::Ledger.fingerprint(payload)
    end
    private_class_method :fingerprint_for

    def self.decimal_no_negativo(value, message)
      number = BigDecimal(value.to_s)
      raise Error, message unless number.finite? && number >= 0
      number
    rescue ArgumentError, TypeError
      raise Error, message
    end
    private_class_method :decimal_no_negativo

    def self.validar_precision!(number, decimals, integer_digits, label)
      return if number.nil?
      if number.round(decimals, BigDecimal::ROUND_HALF_UP) != number || number.abs >= BigDecimal("1e#{integer_digits}")
        raise Error, "#{label} excede el rango o precisión permitida."
      end
    end
    private_class_method :validar_precision!
  end
end
