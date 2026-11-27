require 'bigdecimal'

module Inventario
  class Apertura
    ARTICULO_EXCLUIDO = 'Transporte'.freeze
    DECIMALES_CANTIDAD = 6
    DECIMALES_COSTO = 10
    DECIMALES_VALOR = 8

    class Error < StandardError; end

    def mostrar
      apertura = AperturaInventario.includes(detalles: :articulo).order(id: :desc).first
      aprobada = AperturaInventario.find_by(estado: 'aprobada')
      detalles_por_articulo = apertura&.detalles&.index_by(&:articulo_id) || {}

      {
        apertura: serializar_apertura(apertura),
        apertura_aprobada: aprobada.present?,
        articulos: articulos_inventariables.map do |articulo|
          detalle = detalles_por_articulo[articulo.id]
          {
            id: articulo.id,
            codigo: articulo.codigo,
            nombre: articulo.nombre,
            medida_base: medida_base(articulo),
            cantidad_base: detalle&.cantidad_base,
            costo_unitario_funcional: detalle&.costo_unitario_funcional,
            valor_funcional: detalle&.valor_funcional,
            existencia_actual: decimal_existencia(articulo.existencia).to_s('F'),
            articulo_updated_at_actual: articulo.updated_at&.iso8601(6),
            existencia_snapshot: (detalle&.existencia_snapshot || decimal_existencia(articulo.existencia)).to_s('F'),
            articulo_updated_at_snapshot: detalle&.articulo_updated_at_snapshot&.iso8601(6) || articulo.updated_at&.iso8601(6),
            snapshot_vigente: detalle ? snapshot_vigente?(detalle, articulo) : true
          }
        end
      }
    end

    def crear!(atributos:, actor:)
      AperturaInventario.transaction do
        Inventario::Ledger.lock!
        bloquear_cambios_articulos!
        request_key = texto_requerido(atributos[:request_key], 'La clave de solicitud es obligatoria.')
        fecha = parsear_fecha(atributos[:fecha_corte])
        filas = normalizar_detalles(atributos[:detalles])
        existente = AperturaInventario.includes(:detalles).find_by(request_key: request_key)
        if existente
          next existente if misma_solicitud?(existente, fecha, filas)

          raise Error, 'La clave de solicitud ya fue utilizada con otros datos.'
        end
        raise Error, 'Ya existe una apertura aprobada para el inventario.' if AperturaInventario.exists?(estado: 'aprobada')
        raise Error, 'Ya existe un borrador de apertura; actualícelo antes de crear otro.' if AperturaInventario.exists?(estado: 'borrador')
        validar_snapshots_vigentes!(filas)

        apertura = AperturaInventario.new(
          estado: 'borrador',
          fecha_corte: fecha,
          request_key: request_key,
          user_creador: actor
        )
        asignar_detalles!(apertura, filas)
        apertura.save!
        apertura
      end
    end

    def actualizar!(apertura:, atributos:, actor:)
      AperturaInventario.transaction do
        Inventario::Ledger.lock!
        bloquear_cambios_articulos!
        apertura.lock!
        raise Error, 'Solo se puede editar un borrador de apertura.' unless apertura.estado == 'borrador'
        raise Error, 'El usuario debe estar autenticado.' unless actor
        raise Error, 'No se puede cambiar la clave de creación del borrador.' if atributos[:request_key].present? && atributos[:request_key].to_s != apertura.request_key

        anteriores = apertura.detalles.includes(:articulo).index_by(&:articulo_id)
        recapturar = booleano_verdadero?(atributos[:recapturar_snapshot])
        unless recapturar
          raise Error, 'El inventario cambió desde la captura; recapture los saldos antes de guardar.' unless detalles_snapshot_vigentes?(anteriores)
        end
        filas = normalizar_detalles(atributos[:detalles])
        filas.each do |fila|
          anterior = anteriores[fila[:articulo].id]
          if recapturar
            fila[:existencia_snapshot] = decimal_existencia(fila[:articulo].existencia)
            fila[:articulo_updated_at_snapshot] = fila[:articulo].updated_at
          elsif anterior
            fila[:existencia_snapshot] = anterior.existencia_snapshot
            fila[:articulo_updated_at_snapshot] = anterior.articulo_updated_at_snapshot
          end
        end
        validar_snapshots_vigentes!(filas)
        apertura.fecha_corte = parsear_fecha(atributos[:fecha_corte]) if atributos.key?(:fecha_corte)
        apertura.user_actualizador = actor
        apertura.detalles.destroy_all
        asignar_detalles!(apertura, filas)
        apertura.save!
        apertura
      end
    end

    def aprobar!(apertura:, request_key:, actor:)
      AperturaInventario.transaction do
        Inventario::Ledger.lock!
        apertura.lock!
        key = texto_requerido(request_key, 'La clave de aprobación es obligatoria.')

        if apertura.estado == 'aprobada'
          next apertura if apertura.approval_request_key == key

          raise Error, 'La apertura ya fue aprobada con otra clave de solicitud.'
        end
        raise Error, 'El usuario debe estar autenticado.' unless actor

        # Evita que se agregue o retire un artículo inventariable mientras se aprueba
        # una foto inicial que debe contener el conjunto completo de artículos.
        AperturaInventario.connection.execute('LOCK TABLE articulos IN SHARE ROW EXCLUSIVE MODE')
        articulos = articulos_inventariables.lock.order(:id).to_a
        detalles = apertura.detalles.includes(:articulo).index_by(&:articulo_id)
        ids_requeridos = articulos.map(&:id).sort
        raise Error, 'El conjunto de artículos inventariables cambió; actualice el borrador antes de aprobar.' unless detalles.keys.sort == ids_requeridos
        raise Error, 'Ya existe una apertura de inventario aprobada.' if AperturaInventario.where(estado: 'aprobada').where.not(id: apertura.id).exists?

        validar_fecha_apertura!(apertura.fecha_corte)
        PeriodoFiscal.with_open_period_for!(apertura.fecha_corte)
        raise Error, 'El inventario cambió desde la captura; recapture los saldos antes de aprobar.' unless detalles_snapshot_vigentes?(detalles)

        articulos.each do |articulo|
          detalle = detalles.fetch(articulo.id)
          saldo = SaldoInventarioValorizado.create!(
            articulo: articulo,
            cantidad_base: detalle.cantidad_base,
            valor_funcional: detalle.valor_funcional,
            costo_promedio_funcional: detalle.costo_unitario_funcional
          )
          MovimientoInventarioValorizado.create!(
            articulo: articulo,
            apertura_inventario_detalle: detalle,
            origen: apertura,
            origen_detalle: detalle,
            fecha_efectiva: apertura.fecha_corte,
            tipo: 'apertura',
            direccion: 'entrada',
            cantidad_base: detalle.cantidad_base,
            costo_unitario_funcional: detalle.costo_unitario_funcional,
            valor_funcional: detalle.valor_funcional,
            user: actor,
            request_key: "#{key}:#{articulo.id}",
            request_fingerprint: Inventario::Ledger.fingerprint({
              source_type: 'AperturaInventario',
              source_id: apertura.id,
              source_detail_type: 'AperturaInventarioDetalle',
              source_detail_id: detalle.id,
              articulo_id: articulo.id,
              fecha_efectiva: apertura.fecha_corte,
              tipo: 'apertura',
              direccion: 'entrada',
              cantidad_base: detalle.cantidad_base,
              costo_unitario_funcional: detalle.costo_unitario_funcional,
              valor_funcional: detalle.valor_funcional
            })
          )
          respuesta_stock = Inventario::MovimientoFisico.sincronizar_existencia!(
            articulo: articulo,
            existencia_objetivo: saldo.cantidad_base,
            fecha_movimiento: apertura.fecha_corte.strftime('%d/%m/%Y'),
            accion: 'movimiento',
            padre: nil,
            motivo: "Sincronización de existencia por apertura de inventario ##{apertura.id}"
          )
          unless respuesta_stock.status_valid
            raise Error, respuesta_stock.get_msgs.join(' ').presence || 'No se pudo sincronizar la existencia del artículo.'
          end
        end

        apertura.update!(
          estado: 'aprobada',
          user_aprobador: actor,
          aprobada_at: Time.current,
          approval_request_key: key
        )
        apertura
      end
    end

    def serializar_apertura(apertura)
      return nil unless apertura

      {
        id: apertura.id,
        estado: apertura.estado,
        fecha_corte: apertura.fecha_corte,
        request_key: apertura.request_key,
        approval_request_key: apertura.approval_request_key,
        usuario_creador_id: apertura.user_creador_id,
        usuario_actualizador_id: apertura.user_actualizador_id,
        usuario_aprobador_id: apertura.user_aprobador_id,
        aprobada_at: apertura.aprobada_at,
        detalles: apertura.detalles.order(:articulo_id).map do |detalle|
          {
            id: detalle.id,
            articulo_id: detalle.articulo_id,
            cantidad_base: detalle.cantidad_base,
            costo_unitario_funcional: detalle.costo_unitario_funcional,
            valor_funcional: detalle.valor_funcional,
            existencia_snapshot: detalle.existencia_snapshot.to_s('F'),
            articulo_updated_at_snapshot: detalle.articulo_updated_at_snapshot
          }
        end
      }
    end

    private

    def articulos_inventariables
      Articulo.joins(:tipo_articulo)
        .where(estado: true)
        .where.not(nombre: ARTICULO_EXCLUIDO)
        .where.not(tipo_articulos: { tipo: TipoArticuloType.servicio })
        .includes(:tipo_articulo)
        .order(:id)
    end

    def normalizar_detalles(detalles)
      raise Error, 'Debe enviar las líneas de apertura.' unless detalles.is_a?(Array)

      articulos = articulos_inventariables.index_by(&:id)
      raise Error, 'No hay artículos inventariables activos para abrir.' if articulos.empty?
      rows = detalles.map do |row|
        raise Error, 'Las líneas de apertura deben ser objetos.' unless row.respond_to?(:[])

        articulo_id = Integer(valor_hash(row, :articulo_id).to_s, 10)
        articulo = articulos[articulo_id]
        raise Error, "El artículo #{articulo_id} no existe o no maneja inventario." unless articulo

        cantidad = decimal_no_negativo(valor_hash(row, :cantidad_base), "La cantidad base del artículo #{articulo_id} no es válida.")
        costo = decimal_no_negativo(valor_hash(row, :costo_unitario_funcional), "El costo funcional del artículo #{articulo_id} no es válido.")
        existencia_snapshot = decimal_no_negativo(valor_hash(row, :existencia_snapshot), "La existencia de referencia del artículo #{articulo_id} no es válida.")
        articulo_updated_at_snapshot = parsear_timestamp(valor_hash(row, :articulo_updated_at_snapshot))
        raise Error, "La cantidad del artículo #{articulo_id} excede la precisión permitida." if precision_excede?(cantidad, DECIMALES_CANTIDAD)
        raise Error, "El costo del artículo #{articulo_id} excede la precisión permitida." if precision_excede?(costo, DECIMALES_COSTO)
        raise Error, "La existencia de referencia del artículo #{articulo_id} excede el rango permitido." if excede_rango?(existencia_snapshot, 18)
        raise Error, "La existencia de referencia del artículo #{articulo_id} excede la precisión permitida." if precision_excede?(existencia_snapshot, 12)
        raise Error, "La cantidad del artículo #{articulo_id} excede el rango NUMERIC(20,6)." if excede_rango?(cantidad, 14)
        raise Error, "El costo del artículo #{articulo_id} excede el rango NUMERIC(24,10)." if excede_rango?(costo, 14)
        raise Error, "El costo debe ser cero cuando la cantidad del artículo #{articulo_id} sea cero." if cantidad.zero? && !costo.zero?
        valor = (cantidad * costo).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        raise Error, "El valor funcional del artículo #{articulo_id} excede el rango NUMERIC(24,8)." if excede_rango?(valor, 16)

        {
          articulo: articulo,
          cantidad_base: cantidad,
          costo_unitario_funcional: costo,
          valor_funcional: valor,
          existencia_snapshot: existencia_snapshot,
          articulo_updated_at_snapshot: articulo_updated_at_snapshot
        }
      rescue ArgumentError, TypeError
        raise Error, 'Las líneas de apertura contienen un artículo inválido.'
      end

      ids = rows.map { |row| row[:articulo].id }
      raise Error, 'No se permiten artículos repetidos en la apertura.' unless ids.uniq.length == ids.length
      faltantes = articulos.keys - ids
      raise Error, 'Debe incluir todos los artículos inventariables activos.' if faltantes.any?
      rows
    end

    def asignar_detalles!(apertura, filas)
      filas.each do |fila|
        apertura.detalles.build(
          articulo: fila[:articulo],
          cantidad_base: fila[:cantidad_base],
          costo_unitario_funcional: fila[:costo_unitario_funcional],
          valor_funcional: fila[:valor_funcional],
          existencia_snapshot: fila[:existencia_snapshot],
          articulo_updated_at_snapshot: fila[:articulo_updated_at_snapshot]
        )
      end
    end

    def misma_solicitud?(apertura, fecha, filas)
      return false unless apertura.fecha_corte == fecha

      existentes = apertura.detalles.index_by(&:articulo_id)
      return false unless existentes.keys.sort == filas.map { |fila| fila[:articulo].id }.sort

      filas.all? do |fila|
        detalle = existentes.fetch(fila[:articulo].id)
        detalle.cantidad_base == fila[:cantidad_base] &&
          detalle.costo_unitario_funcional == fila[:costo_unitario_funcional] &&
          detalle.valor_funcional == fila[:valor_funcional] &&
          detalle.existencia_snapshot == fila[:existencia_snapshot] &&
          detalle.articulo_updated_at_snapshot == fila[:articulo_updated_at_snapshot]
      end
    end

    def decimal_no_negativo(value, error_message)
      number = BigDecimal(value.to_s)
      raise Error, error_message unless number.finite? && number >= 0
      number
    rescue ArgumentError, TypeError
      raise Error, error_message
    end

    def texto_requerido(value, error_message)
      text = value.to_s.strip
      raise Error, error_message if text.empty? || text.length > 120
      text
    end

    def valor_hash(hash, key)
      hash[key] || hash[key.to_s]
    end

    def precision_excede?(number, places)
      number.round(places, BigDecimal::ROUND_HALF_UP) != number
    end

    def excede_rango?(number, integer_digits)
      number.abs >= BigDecimal("1e#{integer_digits}")
    end

    def bloquear_cambios_articulos!
      AperturaInventario.connection.execute('LOCK TABLE articulos IN SHARE ROW EXCLUSIVE MODE')
    end

    def validar_snapshots_vigentes!(filas)
      raise Error, 'El inventario cambió mientras se capturaban los saldos; vuelva a cargar la pantalla.' unless filas.all? do |fila|
        snapshot_vigente?(fila, fila[:articulo])
      end
    end

    def detalles_snapshot_vigentes?(detalles)
      detalles.values.all? { |detalle| snapshot_vigente?(detalle, detalle.articulo) }
    end

    def snapshot_vigente?(snapshot, articulo)
      existencia_snapshot = snapshot.respond_to?(:existencia_snapshot) ? snapshot.existencia_snapshot : snapshot[:existencia_snapshot]
      updated_at_snapshot = snapshot.respond_to?(:articulo_updated_at_snapshot) ? snapshot.articulo_updated_at_snapshot : snapshot[:articulo_updated_at_snapshot]
      decimal_existencia(articulo.existencia) == existencia_snapshot && articulo.updated_at == updated_at_snapshot
    end

    def decimal_existencia(value)
      BigDecimal(value.to_s).round(12, BigDecimal::ROUND_HALF_UP)
    rescue ArgumentError, TypeError
      BigDecimal('0')
    end

    def parsear_timestamp(value)
      timestamp = value.is_a?(Time) ? value : Time.zone.parse(value.to_s)
      raise Error, 'La fecha de referencia del artículo no es válida.' unless timestamp
      timestamp
    rescue ArgumentError, TypeError
      raise Error, 'La fecha de referencia del artículo no es válida.'
    end

    def booleano_verdadero?(value)
      value == true || value.to_s.casecmp('true').zero? || value.to_s == '1'
    end

    def validar_fecha_apertura!(fecha)
      raise Error, 'La fecha de apertura debe ser hoy; no se puede aplicar sobre un inventario posterior.' unless fecha == Date.current
    end

    def parsear_fecha(value)
      Date.parse(value.to_s)
    rescue ArgumentError, TypeError, Date::Error
      raise Error, 'La fecha de corte no es válida.'
    end

    def medida_base(articulo)
      articulo.medida.presence || articulo.tipo_articulo&.tipo&.titleize || 'Unidad'
    end
  end
end
