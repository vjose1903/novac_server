require 'bigdecimal'

module Inventario
  class AjustesInventario
    class Error < StandardError; end

    HABILITADO = ENV.fetch('NOVAC_AJUSTES_INVENTARIO_HABILITADOS', 'false') == 'true'
    EVENTO_ENTRADA = 'inventario_ajuste_entrada'.freeze
    EVENTO_SALIDA = 'inventario_ajuste_salida'.freeze
    EVENTO_FISICO = 'ajuste_inventario'.freeze
    EVENTO_REVERSA = 'reversa_ajuste_inventario'.freeze

    def listar(q: nil, page: nil)
      pagina = [page.to_i, 1].max
      articulos = Articulo.joins(:tipo_articulo)
        .joins('INNER JOIN saldos_inventario_valorizados ON saldos_inventario_valorizados.articulo_id = articulos.id')
        .where(estado: true).where.not(nombre: Apertura::ARTICULO_EXCLUIDO)
        .where.not(tipo_articulos: { tipo: TipoArticuloType.servicio })
      if q.present?
        patron = "%#{Articulo.sanitize_sql_like(q.to_s.strip)}%"
        articulos = articulos.where('articulos.nombre ILIKE :q OR articulos.codigo ILIKE :q', q: patron)
      end
      total = articulos.count
      seleccion = articulos.order('articulos.id').offset((pagina - 1) * 50).limit(50)
      ajustes = AjusteInventario.includes(:articulo, :reversion).order(id: :desc).limit(100)
      { habilitado: HABILITADO && system_has_contabilidad == true, ajustes: ajustes.map { |ajuste| serializar(ajuste) },
        articulos: seleccion.map { |a| { id: a.id, nombre: a.nombre, codigo: a.codigo, existencia: a.existencia } },
        paginacion: { page: pagina, total_paginas: (total / 50.0).ceil, total_registros: total } }
    end

    def crear!(atributos:, actor:)
      AjusteInventario.transaction do
        Inventario::Ledger.lock!
        exigir_habilitacion!
        exigir_actor!(actor)
        datos = normalizar(atributos)
        key = texto!(atributos[:request_key], 'La clave de solicitud es obligatoria.')
        huella = Inventario::Ledger.fingerprint(datos.merge(request_key: key))
        existente = AjusteInventario.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave ya se utilizó con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        articulo, saldo, ultimo = saldo_actual!(datos.fetch(:articulo_id))
        validar_diferencia!(datos, saldo)
        AjusteInventario.create!(
          **datos, cantidad_snapshot: saldo.cantidad_base, valor_snapshot: saldo.valor_funcional,
          ultimo_movimiento_wac_id: ultimo&.id, request_key: key, request_fingerprint: huella,
          user_creador: actor
        )
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : 'La solicitud ya existe.'
    end

    def aprobar!(ajuste:, request_key:, actor:)
      AjusteInventario.transaction do
        Inventario::Ledger.lock!
        exigir_habilitacion!
        ajuste.lock!
        exigir_actor!(actor)
        key = texto!(request_key, 'La clave de aprobación es obligatoria.')
        if ajuste.estado == 'aprobada'
          raise Error, 'El ajuste ya fue aprobado con otra clave.' unless ajuste.approval_request_key == key
          next ajuste
        end
        articulo, saldo, ultimo = saldo_actual!(ajuste.articulo_id)
        unless saldo.cantidad_base == ajuste.cantidad_snapshot && saldo.valor_funcional == ajuste.valor_snapshot &&
            ultimo&.id == ajuste.ultimo_movimiento_wac_id
          raise Error, 'El inventario cambió desde la captura; cree un ajuste con el saldo actualizado.'
        end
        validar_diferencia!({ clase_ajuste: ajuste.clase_ajuste, cantidad_indicada: ajuste.cantidad_indicada,
          costo_entrada: ajuste.costo_entrada }, saldo)
        fecha = ajuste.fecha_efectiva
        PeriodoFiscal.with_open_period_for!(fecha)
        delta = ajuste.diferencia
        evento = delta.positive? ? EVENTO_ENTRADA : EVENTO_SALIDA
        plantilla = plantilla!(evento, fecha)
        ajuste.update!(estado: 'aprobada', user_aprobador: actor, aprobada_at: Time.current, approval_request_key: key)
        movimiento = LedgerValorizado.registrar!(
          articulo: articulo, origen: ajuste, origen_detalle: ajuste, direccion: delta.positive? ? 'entrada' : 'salida',
          tipo: 'ajuste_inventario', fecha_efectiva: fecha, cantidad_base: delta.abs,
          costo_unitario_funcional: delta.positive? ? ajuste.costo_entrada : nil,
          actor: actor, request_key: "ajuste-inventario:#{ajuste.id}:#{key}"
        ).movimiento
        unless movimiento.valor_funcional.to_d.positive? && movimiento.valor_funcional.to_d == movimiento.valor_funcional.to_d.round(6)
          raise Error, 'El valor WAC del ajuste no se puede contabilizar exactamente con la precisión del mayor.'
        end
        fisico!(ajuste, ajuste, articulo, delta, fecha, actor, EVENTO_FISICO, "ajuste-inventario-fisico:#{ajuste.id}:#{key}")
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: evento, origen_type: ajuste.class.name,
          origen_id: ajuste.id, revision: 1, importes: { valor_funcional: movimiento.valor_funcional },
          contexto: { entidad: articulo }
        )
        Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id, comentario: ajuste.motivo
        )
        ajuste
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, MovimientoFisico::Error,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError, Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      raise Error, mensaje(error)
    end

    def revertir!(ajuste:, atributos:, actor:)
      AjusteInventario.transaction do
        Inventario::Ledger.lock!
        exigir_habilitacion!
        ajuste.lock!
        exigir_actor!(actor)
        raise Error, 'Solo se revierte un ajuste aprobado.' unless ajuste.estado == 'aprobada'
        fecha = fecha!(atributos[:fecha_efectiva])
        motivo = texto!(atributos[:motivo], 'El motivo es obligatorio.')
        key = texto!(atributos[:request_key], 'La clave de reversa es obligatoria.')
        huella = Inventario::Ledger.fingerprint(ajuste_id: ajuste.id, fecha: fecha, motivo: motivo, key: key, actor_id: actor.id)
        existente = ReversionAjusteInventario.lock.find_by(request_key: key)
        if existente
          raise Error, 'La clave de reversa corresponde a otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        raise Error, 'El ajuste ya fue revertido.' if ajuste.reversion
        raise Error, 'La reversa no puede preceder al ajuste.' if fecha < ajuste.fecha_efectiva
        PeriodoFiscal.with_open_period_for!(fecha)
        articulo = Articulo.lock.find(ajuste.articulo_id)
        original = MovimientoInventarioValorizado.find_by!(origen: ajuste, tipo: 'ajuste_inventario')
        ultimo = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(:fecha_efectiva, :id).last
        fisico = MovimientosInventario.find_by!(origen: ajuste, evento: EVENTO_FISICO)
        unless ultimo&.id == original.id && !original.reverso && !fisico.reversa &&
            MovimientosInventario.where(articulo_id: articulo.id).order(:id).last&.id == fisico.id
          raise Error, 'El ajuste ya no es el último movimiento; revise los movimientos posteriores antes de corregirlo.'
        end
        evento = ContabilizacionAutomatica.find_by!(origen_type: ajuste.class.name, origen_id: ajuste.id,
          evento_key: ajuste.diferencia.positive? ? EVENTO_ENTRADA : EVENTO_SALIDA, estado: 'procesada')
        asiento = evento.cabeza_asiento_contable
        raise Error, 'No existe asiento histórico verificable del ajuste.' unless asiento && asiento.detalles_asientos_contables.any?
        reversion = ReversionAjusteInventario.create!(ajuste_inventario: ajuste, fecha_efectiva: fecha,
          motivo: motivo, request_key: key, request_fingerprint: huella, user: actor)
        LedgerValorizado.revertir!(movimiento: original, fecha_efectiva: fecha, actor: actor,
          request_key: "ajuste-inventario-reversa:#{reversion.id}:#{key}")
        fisico!(ajuste, ajuste, articulo, -ajuste.diferencia, fecha, actor, EVENTO_REVERSA,
          "ajuste-inventario-reversa-fisico:#{reversion.id}:#{key}", reversa_de: fisico)
        reversar_asiento!(asiento, evento, reversion, actor)
        reversion
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, MovimientoFisico::Error,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia, ActiveRecord::RecordInvalid,
      ActiveRecord::RecordNotFound, ActiveRecord::RecordNotUnique => error
      raise Error, mensaje(error)
    end

    private

    def exigir_habilitacion!
      raise Error, 'Los ajustes contables de inventario no están habilitados.' unless
        HABILITADO && system_has_contabilidad == true
    end

    def saldo_actual!(id)
      articulo = Articulo.lock.find_by(id: id)
      raise Error, 'El artículo no está activo o no maneja inventario.' unless
        articulo&.estado && MovimientoFisico.inventariable?(articulo)
      saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: id)
      ultimo = MovimientoInventarioValorizado.where(articulo_id: id).order(:fecha_efectiva, :id).last
      raise Error, 'El inventario físico y WAC no están conciliados.' unless saldo && ultimo &&
        articulo.existencia.to_d == saldo.cantidad_base.to_d
      [articulo, saldo, ultimo]
    end

    def validar_diferencia!(datos, saldo)
      delta = datos[:clase_ajuste] == 'merma' ? -datos[:cantidad_indicada].to_d :
        datos[:cantidad_indicada].to_d - saldo.cantidad_base.to_d
      raise Error, 'El ajuste no modifica la cantidad.' if delta.zero?
      raise Error, 'La salida supera el inventario disponible.' if delta.negative? && -delta > saldo.cantidad_base.to_d
      if delta.positive?
        raise Error, 'El sobrante requiere un costo unitario funcional explícito.' unless datos[:costo_entrada].to_d.positive?
      elsif datos[:costo_entrada].present?
        raise Error, 'La salida se valora al promedio vigente; no indique costo de entrada.'
      end
    end

    def fisico!(origen, detalle, articulo, delta, fecha, actor, evento, key, reversa_de: nil)
      resultado = MovimientoFisico.aplicar(
        movimiento: { 'articulo_id' => articulo.id, 'cantidad' => delta.abs, 'cantidad_en_unidades' => delta.abs,
          'medida' => articulo.medida || 'Unidad', 'motivo' => origen.respond_to?(:motivo) ? origen.motivo : evento },
        operador: delta.positive? ? '+' : '-', fecha_movimiento: fecha, accion: 'movimiento',
        padre: nil, origen: origen, detalle_origen: detalle, actor: actor, evento: evento, reversa_de: reversa_de,
        request_key: key, request_fingerprint: Inventario::Ledger.fingerprint(key: key, origen_id: origen.id,
          articulo_id: articulo.id, delta: delta, fecha: fecha)
      )
      raise Error, resultado.get_msgs.to_a.to_sentence.presence || 'No se pudo aplicar el movimiento físico.' unless resultado.status_valid
    end

    def plantilla!(evento, fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(evento, fecha).limit(2).to_a
      raise Error, "Configure una única plantilla publicada y vigente para #{evento}." unless plantillas.one?
      plantillas.first
    end

    def reversar_asiento!(asiento, evento, reversion, actor)
      lineas = asiento.detalles_asientos_contables.order(:id).map.with_index do |d, index|
        { orden: index + 1, concepto: "Reverso: #{asiento.comentario}"[0, 255],
          cuenta_contable_auxiliar_id: d.cuenta_contable_auxiliar_id, cuenta_contable_control_id: d.cuenta_contable_control_id,
          valor_debito: d.valor_credito, valor_credito: d.valor_debito, cuenta_comun: d.cuenta_comun,
          tercero_type: d.tercero_type, tercero_id: d.tercero_id, entidad_type: d.entidad_type, entidad_id: d.entidad_id,
          rol_contable: d.rol_contable,
          origen_type: reversion.class.name, origen_id: reversion.id,
          origen_detalle_type: reversion.class.name, origen_detalle_id: reversion.id }
      end
      identidad = { evento_key: 'inventario_ajuste_reversa', origen_type: reversion.class.name, origen_id: reversion.id, revision: 1 }
      propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
        fecha: reversion.fecha_efectiva, lineas: lineas, total_debito: lineas.sum { |l| l[:valor_debito].to_d },
        total_credito: lineas.sum { |l| l[:valor_credito].to_d })
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta,
        usuario_creador_id: actor.id, comentario: reversion.motivo)
    end

    def normalizar(datos)
      clase = datos[:clase_ajuste].to_s
      raise Error, 'Seleccione conteo o merma.' unless %w[conteo merma].include?(clase)
      cantidad = decimal!(datos[:cantidad_indicada], 12)
      raise Error, 'La merma debe ser mayor que cero.' if clase == 'merma' && cantidad.zero?
      costo = datos[:costo_entrada].present? ? decimal!(datos[:costo_entrada], 10) : nil
      motivo = texto!(datos[:motivo], 'El motivo es obligatorio.')
      raise Error, 'El motivo supera 1000 caracteres.' if motivo.length > 1000
      { articulo_id: Integer(datos[:articulo_id]), clase_ajuste: clase, fecha_efectiva: fecha!(datos[:fecha_efectiva]),
        cantidad_indicada: cantidad, costo_entrada: costo, motivo: motivo }
    rescue ArgumentError, TypeError
      raise Error, 'El artículo o los datos del ajuste no son válidos.'
    end

    def decimal!(valor, escala)
      numero = BigDecimal(valor.to_s)
      raise Error, 'La cantidad o el costo no son válidos.' unless numero.finite? && numero >= 0 && numero < 10**14 && numero == numero.round(escala)
      numero
    rescue ArgumentError, TypeError
      raise Error, 'La cantidad o el costo no son válidos.'
    end

    def fecha!(valor)
      Date.iso8601(valor.to_s)
    rescue Date::Error
      raise Error, 'La fecha no es válida.'
    end

    def texto!(valor, mensaje)
      valor.to_s.strip.presence || raise(Error, mensaje)
    end

    def exigir_actor!(actor)
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.persisted?
    end

    def mensaje(error)
      error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message
    end

    def serializar(ajuste)
      ajuste.attributes.merge('articulo' => { id: ajuste.articulo.id, nombre: ajuste.articulo.nombre, codigo: ajuste.articulo.codigo },
        'diferencia' => ajuste.diferencia.to_s('F'), 'reversion' => ajuste.reversion&.attributes)
    end
  end
end
