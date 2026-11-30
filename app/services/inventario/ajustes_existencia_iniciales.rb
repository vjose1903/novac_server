require 'bigdecimal'

module Inventario
  class AjustesExistenciaIniciales
    DECIMALES_VALOR = 8
    EVENTO_ASIENTO = 'inventario_ajuste_inicial'.freeze
    EVENTO_ASIENTO_REVERSA = 'inventario_ajuste_inicial_reversa'.freeze
    EVENTO_FISICO = 'ajuste_existencia_inicial'.freeze
    EVENTO_FISICO_REVERSA = 'reversa_ajuste_existencia_inicial'.freeze

    class Error < StandardError; end

    def mostrar
      apertura = AperturaInventario.find_by(estado: 'aprobada')
      ajustes = AjusteExistenciaInicial.includes(:articulo, :reversion).order(:id).index_by(&:articulo_id)
      articulos = if apertura&.aprobada_at
        Articulo.joins(:tipo_articulo)
          .where(estado: true)
          .where.not(nombre: Inventario::Apertura::ARTICULO_EXCLUIDO)
          .where.not(tipo_articulos: { tipo: TipoArticuloType.servicio })
          .where('articulos.created_at > ?', apertura.aprobada_at)
          .includes(:tipo_articulo)
          .order(:id)
      else
        Articulo.none
      end
      articulos_con_movimientos_fisicos = MovimientosInventario.select(:articulo_id)
      articulos_con_movimientos_valorizados = MovimientoInventarioValorizado.select(:articulo_id)
      articulos_sin_movimientos = articulos
        .where.not(id: articulos_con_movimientos_fisicos)
        .where.not(id: articulos_con_movimientos_valorizados)
      articulos = articulos_sin_movimientos.or(articulos.where(id: ajustes.keys))

      {
        politica: ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)&.existencia_inicial_articulo,
        apertura_aprobada: apertura.present?,
        articulos: articulos.map do |articulo|
          ajuste = ajustes[articulo.id]
          {
            id: articulo.id,
            codigo: articulo.codigo,
            nombre: articulo.nombre,
            medida_base: articulo.medida,
            existencia_actual: decimal(articulo.existencia).to_s('F'),
            articulo_updated_at_actual: articulo.updated_at&.iso8601(6),
            ajuste: serializar_ajuste(ajuste)
          }
        end
      }
    end

    def crear!(atributos:, actor:)
      AjusteExistenciaInicial.transaction do
        Inventario::Ledger.lock!
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        articulo = Articulo.lock.find_by(id: entero(atributos[:articulo_id], 'El artículo es obligatorio.'))
        raise Error, 'El artículo no existe o no maneja inventario.' unless articulo
        filas = normalizar(atributos)
        key = texto_requerido(atributos[:request_key], 'La clave de creación es obligatoria.')
        fingerprint = Inventario::Ledger.fingerprint(filas.merge(articulo_id: articulo.id, request_key: key))
        existente = AjusteExistenciaInicial.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de creación ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        validar_articulo!(articulo)
        validar_politica_ajuste!
        validar_sin_movimientos_previos!(articulo)
        ajuste_pendiente = AjusteExistenciaInicial.where(articulo_id: articulo.id)
          .where.not(id: ReversionAjusteExistenciaInicial.select(:ajuste_existencia_inicial_id)).exists?
        raise Error, 'Ya existe un ajuste inicial activo para este artículo; actualice el borrador existente.' if ajuste_pendiente

        ajuste = AjusteExistenciaInicial.new(
          articulo: articulo,
          fecha_efectiva: filas.fetch(:fecha_efectiva),
          cantidad_base: filas.fetch(:cantidad_base),
          costo_unitario_funcional: filas.fetch(:costo_unitario_funcional),
          valor_funcional: filas.fetch(:valor_funcional),
          existencia_snapshot: decimal(articulo.existencia),
          articulo_updated_at_snapshot: articulo.updated_at,
          motivo: filas.fetch(:motivo),
          estado: 'borrador',
          request_key: key,
          request_fingerprint: fingerprint,
          user_creador: actor
        )
        ajuste.save!
        ajuste
      end
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def actualizar!(ajuste:, atributos:, actor:)
      AjusteExistenciaInicial.transaction do
        Inventario::Ledger.lock!
        ajuste.lock!
        raise Error, 'Solo se puede editar un borrador de ajuste.' unless ajuste.estado == 'borrador'
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        validar_articulo!(Articulo.lock.find(ajuste.articulo_id))
        validar_politica_ajuste!
        filas = normalizar(atributos)
        validar_sin_movimientos_previos!(ajuste.articulo)

        ajuste.assign_attributes(filas)
        ajuste.existencia_snapshot = decimal(ajuste.articulo.existencia)
        ajuste.articulo_updated_at_snapshot = ajuste.articulo.updated_at
        ajuste.user_actualizador = actor
        ajuste.save!
        ajuste
      end
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def aprobar!(ajuste:, request_key:, actor:)
      AjusteExistenciaInicial.transaction do
        Inventario::Ledger.lock!
        ajuste.lock!
        key = texto_requerido(request_key, 'La clave de aprobación es obligatoria.')
        if ajuste.estado == 'aprobada'
          next ajuste if ajuste.approval_request_key == key
          raise Error, 'El ajuste ya fue aprobado con otra clave de solicitud.'
        end
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?

        articulo = Articulo.lock.find(ajuste.articulo_id)
        validar_articulo!(articulo)
        validar_snapshot!(ajuste, articulo)
        validar_sin_movimientos_previos!(articulo)
        validar_politica_y_fecha!(ajuste, articulo)
        PeriodoFiscal.with_open_period_for!(ajuste.fecha_efectiva)
        plantilla = plantilla_vigente!(ajuste.fecha_efectiva)

        # Estado, movimiento físico, saldo WAC y asiento se confirman en una
        # sola transacción. Cualquier error revierte toda la aprobación.
        ajuste.assign_attributes(estado: 'aprobada', user_aprobador: actor, aprobada_at: Time.current, approval_request_key: key)
        ajuste.save!

        LedgerValorizado.registrar!(
          articulo: articulo,
          origen: ajuste,
          origen_detalle: ajuste,
          direccion: 'entrada',
          tipo: 'ajuste_inicial',
          fecha_efectiva: ajuste.fecha_efectiva,
          cantidad_base: ajuste.cantidad_base,
          costo_unitario_funcional: ajuste.costo_unitario_funcional,
          actor: actor,
          request_key: "ajuste-inicial:#{ajuste.id}:#{key}"
        )

        movimiento_fisico = MovimientoFisico.aplicar(
          movimiento: {
            'articulo_id' => articulo.id,
            'cantidad' => ajuste.cantidad_base,
            'cantidad_en_unidades' => ajuste.cantidad_base,
            'medida' => articulo.medida || 'Unidad',
            'motivo' => ajuste.motivo
          },
          operador: '+',
          fecha_movimiento: ajuste.fecha_efectiva.strftime('%d/%m/%Y'),
          accion: 'movimiento',
          padre: nil,
          origen: ajuste,
          detalle_origen: ajuste,
          evento: EVENTO_FISICO,
          request_key: "ajuste-inicial-fisico:#{ajuste.id}:#{key}",
          request_fingerprint: Inventario::Ledger.fingerprint(
            ajuste_id: ajuste.id, articulo_id: articulo.id, cantidad: ajuste.cantidad_base,
            fecha: ajuste.fecha_efectiva, approval_request_key: key
          )
        )
        raise Error, movimiento_fisico.get_msgs.to_a.join(' ').presence || 'No se pudo sincronizar la existencia física.' unless movimiento_fisico.status_valid

        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla,
          fecha: ajuste.fecha_efectiva,
          evento_key: EVENTO_ASIENTO,
          origen_type: ajuste.class.name,
          origen_id: ajuste.id,
          revision: 1,
          importes: { valor_funcional: ajuste.valor_funcional },
          contexto: { entidad: articulo }
        )
        Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta,
          usuario_creador_id: actor.id,
          comentario: ajuste.motivo
        )
        ajuste
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, MovimientoFisico::Error,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError, Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia, ActiveRecord::RecordInvalid => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
    end

    def eliminar_borrador!(ajuste:, actor:)
      AjusteExistenciaInicial.transaction do
        Inventario::Ledger.lock!
        ajuste.lock!
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        raise Error, 'Solo se puede cancelar un borrador de ajuste.' unless ajuste.estado == 'borrador'
        raise Error, 'El borrador ya tiene movimientos asociados y no se puede retirar.' if
          MovimientoInventarioValorizado.where(origen: ajuste).exists? || MovimientosInventario.where(origen: ajuste).exists?

        ajuste.destroy!
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
    end

    def revertir!(ajuste:, atributos:, actor:)
      ReversionAjusteExistenciaInicial.transaction do
        Inventario::Ledger.lock!
        ajuste.lock!
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        raise Error, 'Solo se pueden revertir ajustes aprobados.' unless ajuste.estado == 'aprobada'

        fecha = Date.iso8601(atributos[:fecha_efectiva].to_s)
        motivo = texto_requerido(atributos[:motivo], 'El motivo de reversa es obligatorio.')
        raise Error, 'El motivo no puede superar 1000 caracteres.' if motivo.length > 1000
        key = texto_requerido(atributos[:request_key], 'La clave de reversa es obligatoria.')
        fingerprint = Inventario::Ledger.fingerprint(
          ajuste_id: ajuste.id, fecha_efectiva: fecha, motivo: motivo, request_key: key, user_id: actor.id
        )
        existente = ReversionAjusteExistenciaInicial.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de reversa ya fue utilizada con otros datos.' unless existente.request_fingerprint == fingerprint
          next existente
        end
        raise Error, 'El ajuste ya fue revertido.' if ajuste.reversion

        articulo = Articulo.lock.find(ajuste.articulo_id)
        validar_reversion_del_ultimo_saldo!(ajuste, articulo, fecha)
        PeriodoFiscal.with_open_period_for!(fecha)
        asiento_original = contabilizacion_original!(ajuste)
        reversion = ReversionAjusteExistenciaInicial.create!(
          ajuste_existencia_inicial: ajuste,
          fecha_efectiva: fecha,
          motivo: motivo,
          request_key: key,
          request_fingerprint: fingerprint,
          user: actor
        )

        movimiento_valorizado = MovimientoInventarioValorizado.find_by!(
          articulo_id: articulo.id, origen: ajuste, origen_detalle: ajuste, tipo: 'ajuste_inicial', direccion: 'entrada'
        )
        LedgerValorizado.revertir!(
          movimiento: movimiento_valorizado,
          fecha_efectiva: fecha,
          actor: actor,
          request_key: "ajuste-inicial-reversa-wac:#{reversion.id}:#{key}"
        )

        movimiento_fisico = MovimientosInventario.find_by!(
          articulo_id: articulo.id, origen: ajuste, origen_detalle: ajuste, evento: EVENTO_FISICO
        )
        resultado_fisico = MovimientoFisico.aplicar(
          movimiento: {
            'articulo_id' => articulo.id,
            'cantidad' => movimiento_fisico.cantidad_en_unidades,
            'cantidad_en_unidades' => movimiento_fisico.cantidad_en_unidades,
            'medida' => movimiento_fisico.medida || articulo.medida || 'Unidad',
            'motivo' => motivo
          },
          operador: '-',
          fecha_movimiento: fecha.strftime('%d/%m/%Y'),
          accion: 'movimiento',
          padre: nil,
          origen: ajuste,
          detalle_origen: ajuste,
          reversa_de: movimiento_fisico,
          evento: EVENTO_FISICO_REVERSA,
          request_key: "ajuste-inicial-reversa-fisico:#{reversion.id}:#{key}",
          request_fingerprint: Inventario::Ledger.fingerprint(
            reversion_id: reversion.id, movimiento_fisico_id: movimiento_fisico.id,
            fecha: fecha, approval_request_key: key
          )
        )
        unless resultado_fisico.status_valid
          raise Error, resultado_fisico.get_msgs.to_a.join(' ').presence || 'No se pudo revertir la existencia física.'
        end

        persistir_asiento_reverso!(ajuste, reversion, asiento_original, actor)
        reversion
      end
    rescue Date::Error, ArgumentError, TypeError => error
      raise Error, error.message.presence || 'La fecha de reversa no es válida.'
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, MovimientoFisico::Error,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia, Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      Contabilidad::AsientosAutomaticos::ConflictoIdempotenciaError,
      ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def serializar_ajuste(ajuste)
      return nil unless ajuste

      {
        id: ajuste.id,
        estado: ajuste.estado,
        fecha_efectiva: ajuste.fecha_efectiva,
        cantidad_base: ajuste.cantidad_base,
        costo_unitario_funcional: ajuste.costo_unitario_funcional,
        valor_funcional: ajuste.valor_funcional,
        motivo: ajuste.motivo,
        request_key: ajuste.request_key,
        approval_request_key: ajuste.approval_request_key,
        usuario_creador_id: ajuste.user_creador_id,
        usuario_aprobador_id: ajuste.user_aprobador_id,
        aprobada_at: ajuste.aprobada_at,
        existencia_snapshot: ajuste.existencia_snapshot.to_s('F'),
        articulo_updated_at_snapshot: ajuste.articulo_updated_at_snapshot&.iso8601(6),
        reversion: serializar_reversion(ajuste.reversion)
      }
    end

    def serializar_reversion(reversion)
      return nil unless reversion

      { id: reversion.id, fecha_efectiva: reversion.fecha_efectiva, motivo: reversion.motivo, user_id: reversion.user_id }
    end

    def validar_reversion_del_ultimo_saldo!(ajuste, articulo, fecha)
      raise Error, 'La fecha de reversa no puede ser anterior al ajuste aprobado.' if fecha < ajuste.fecha_efectiva
      raise Error, 'El artículo debe conservar exactamente la existencia física del ajuste antes de revertirlo.' unless
        decimal(articulo.existencia) == decimal(ajuste.cantidad_base)

      movimientos = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(:fecha_efectiva, :id).to_a
      original = movimientos.find { |movimiento| movimiento.tipo == 'ajuste_inicial' && movimiento.origen_id == ajuste.id }
      raise Error, 'No existe el movimiento valorizado original del ajuste.' unless original
      raise Error, 'El ajuste ya fue revertido.' if original.reverso
      raise Error, 'Solo se puede revertir si el ajuste sigue siendo el último movimiento valorizado del artículo.' unless movimientos.last&.id == original.id

      saldo = SaldoInventarioValorizado.find_by(articulo_id: articulo.id)
      consistente = saldo && saldo.cantidad_base.to_d == original.cantidad_base.to_d && saldo.valor_funcional.to_d == original.valor_funcional.to_d
      raise Error, 'El saldo WAC cambió después del ajuste; no se puede aplicar una reversa directa.' unless consistente

      fisicos = MovimientosInventario.where(articulo_id: articulo.id).order(:id).to_a
      original_fisico = fisicos.find { |movimiento| movimiento.evento == EVENTO_FISICO && movimiento.origen_id == ajuste.id }
      raise Error, 'No existe el movimiento físico original del ajuste.' unless original_fisico
      raise Error, 'El ajuste ya tiene una reversa física.' if original_fisico.reversa
      raise Error, 'Solo se puede revertir si el ajuste sigue siendo el último movimiento físico del artículo.' unless fisicos.last&.id == original_fisico.id
    end

    def contabilizacion_original!(ajuste)
      evento = ContabilizacionAutomatica.find_by(
        evento_key: EVENTO_ASIENTO, origen_type: ajuste.class.name, origen_id: ajuste.id, estado: 'procesada'
      )
      asiento = evento&.cabeza_asiento_contable
      raise Error, 'No existe el asiento automático procesado del ajuste; no se puede revertir parcialmente.' unless asiento
      asiento.detalles_asientos_contables.load
      raise Error, 'El asiento original no tiene líneas para revertir.' if asiento.detalles_asientos_contables.empty?

      asiento
    end

    def persistir_asiento_reverso!(ajuste, reversion, asiento_original, actor)
      evento_original = asiento_original.contabilizacion_automatica
      lineas = asiento_original.detalles_asientos_contables.map do |detalle|
        {
          orden: detalle.orden,
          concepto: "Reverso: #{detalle.concepto}"[0, 255],
          cuenta_contable_auxiliar_id: detalle.cuenta_contable_auxiliar_id,
          cuenta_contable_control_id: detalle.cuenta_contable_control_id,
          valor_debito: detalle.valor_credito,
          valor_credito: detalle.valor_debito,
          cuenta_comun: detalle.cuenta_comun,
          tercero_type: detalle.tercero_type,
          tercero_id: detalle.tercero_id,
          origen_type: reversion.class.name,
          origen_id: reversion.id,
          origen_detalle_type: reversion.class.name,
          origen_detalle_id: reversion.id,
          entidad_type: detalle.entidad_type,
          entidad_id: detalle.entidad_id
        }
      end
      total_debito = lineas.sum { |linea| linea[:valor_debito].to_d }
      total_credito = lineas.sum { |linea| linea[:valor_credito].to_d }
      identidad = {
        evento_key: EVENTO_ASIENTO_REVERSA,
        origen_type: reversion.class.name,
        origen_id: reversion.id,
        revision: 1
      }
      propuesta = identidad.merge(
        plantilla_key: evento_original.plantilla_key,
        plantilla_version: evento_original.plantilla_version,
        fecha: reversion.fecha_efectiva,
        total_debito: total_debito,
        total_credito: total_credito,
        lineas: lineas
      )
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
        propuesta: propuesta,
        usuario_creador_id: actor.id,
        comentario: "Reversa compensatoria del ajuste inicial #{ajuste.id}: #{reversion.motivo}"[0, 255]
      )
    end

    def validar_articulo!(articulo)
      raise Error, 'El artículo está inactivo o no maneja inventario.' unless articulo.estado && MovimientoFisico.inventariable?(articulo)
      apertura = AperturaInventario.find_by(estado: 'aprobada')
      raise Error, 'Debe aprobar la apertura general antes de ajustar existencias nuevas.' unless apertura&.aprobada_at
      raise Error, 'El ajuste inicial solo aplica a artículos registrados después de la apertura general.' unless articulo.created_at && articulo.created_at > apertura.aprobada_at
    end

    def validar_sin_movimientos_previos!(articulo)
      movimientos_valorizados = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(:fecha_efectiva, :id).to_a
      movimientos_fisicos = MovimientosInventario.where(articulo_id: articulo.id).order(:id).to_a
      if movimientos_valorizados.any? || movimientos_fisicos.any?
        unless historial_ajustes_revertidos?(articulo, movimientos_valorizados, movimientos_fisicos)
          raise Error, 'El artículo tiene movimientos posteriores a la apertura que no son una reversa completa de ajuste inicial.'
        end
      end
      raise Error, 'El artículo debe tener existencia física cero antes de registrar el ajuste inicial.' unless decimal(articulo.existencia).zero?
    end

    def historial_ajustes_revertidos?(articulo, valorizados, fisicos)
      return false if valorizados.empty? || fisicos.empty? || valorizados.length.odd? || fisicos.length.odd?

      pares_valorizados = valorizados.each_slice(2).all? do |original, reversa|
        original.tipo == 'ajuste_inicial' && original.direccion == 'entrada' &&
          original.origen.is_a?(AjusteExistenciaInicial) && original.origen.estado == 'aprobada' &&
          original.origen.reversion.present? &&
          original.articulo_id == articulo.id && reversa.tipo == 'reversa' && reversa.direccion == 'salida' &&
          reversa.reversa_de_id == original.id
      end
      pares_fisicos = fisicos.each_slice(2).all? do |original, reversa|
        original.evento == EVENTO_FISICO && reversa.evento == EVENTO_FISICO_REVERSA &&
          reversa.reversa_de_id == original.id && original.articulo_id == articulo.id && reversa.articulo_id == articulo.id
      end
      pares_valorizados && pares_fisicos &&
        valorizados.map(&:reversa_de_id).compact.sort == valorizados.select { |movimiento| movimiento.tipo == 'ajuste_inicial' }.map(&:id).sort &&
        fisicos.map(&:reversa_de_id).compact.sort == fisicos.select { |movimiento| movimiento.evento == EVENTO_FISICO }.map(&:id).sort
    end

    def validar_snapshot!(ajuste, articulo)
      consistente = ajuste.existencia_snapshot.to_d == decimal(articulo.existencia) &&
        ajuste.articulo_updated_at_snapshot == articulo.updated_at
      raise Error, 'El artículo cambió desde la captura; actualice el borrador antes de aprobar.' unless consistente
    end

    def validar_politica_y_fecha!(ajuste, articulo)
      validar_politica_ajuste!
      apertura = AperturaInventario.find_by!(estado: 'aprobada')
      if ajuste.fecha_efectiva < apertura.fecha_corte || ajuste.fecha_efectiva < articulo.created_at.to_date
        raise Error, 'La fecha del ajuste no puede ser anterior a la apertura ni al registro del artículo.'
      end
    end

    def validar_politica_ajuste!
      politica = ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)&.existencia_inicial_articulo
      raise Error, 'La política actual no permite el ajuste inicial aprobado.' unless politica == 'ajuste_aprobado_con_costo'
    end

    def plantilla_vigente!(fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO_ASIENTO, fecha).to_a
      raise Error, 'No existe una plantilla automática publicada y vigente para el ajuste inicial de inventario.' if plantillas.empty?
      raise Error, 'Hay más de una plantilla vigente para el ajuste inicial de inventario.' if plantillas.length > 1
      plantillas.first
    end

    def normalizar(atributos)
      fecha = Date.iso8601(atributos[:fecha_efectiva].to_s)
      cantidad = decimal_positivo(atributos[:cantidad_base], 'La cantidad base debe ser mayor que cero.')
      costo = decimal_positivo(atributos[:costo_unitario_funcional], 'El costo unitario funcional debe ser mayor que cero.')
      valor = (cantidad * costo).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
      validar_precision!(cantidad, 12, 18, 'La cantidad base', 30)
      validar_precision!(costo, 10, 14, 'El costo unitario funcional', 24)
      validar_precision!(valor, 8, 16, 'El valor funcional', 24)
      motivo = texto_requerido(atributos[:motivo], 'El motivo del ajuste es obligatorio.')
      raise Error, 'El motivo no puede superar 1000 caracteres.' if motivo.length > 1000
      raise Error, 'El valor funcional del ajuste debe ser mayor que cero.' unless valor.positive?

      {
        fecha_efectiva: fecha,
        cantidad_base: cantidad,
        costo_unitario_funcional: costo,
        valor_funcional: valor,
        motivo: motivo
      }
    rescue ArgumentError, TypeError
      raise Error, 'La fecha o los importes del ajuste no son válidos.'
    end

    def decimal_positivo(value, message)
      numero = BigDecimal(value.to_s)
      raise Error, message unless numero.finite? && numero.positive?
      numero
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, message
    end

    def decimal(value)
      BigDecimal(value.to_s)
    rescue ArgumentError, TypeError, FloatDomainError
      BigDecimal('0')
    end

    def entero(value, message)
      Integer(value.to_s, 10)
    rescue ArgumentError, TypeError
      raise Error, message
    end

    def validar_precision!(numero, decimales, enteros, nombre, precision)
      limite = BigDecimal("1#{'0' * enteros}")
      raise Error, "#{nombre} excede el rango NUMERIC(#{precision},#{decimales})." if numero.abs >= limite
      fractional = numero.frac.abs.to_s('F').split('.').last.to_s.sub(/0+\z/, '')
      raise Error, "#{nombre} excede la precisión de #{decimales} decimales." if fractional.length > decimales
    end

    def texto_requerido(value, message)
      texto = value.to_s.strip
      raise Error, message if texto.empty?
      texto
    end
  end
end
