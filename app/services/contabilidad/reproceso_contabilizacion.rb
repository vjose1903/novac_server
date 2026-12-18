module Contabilidad
  class ReprocesoContabilizacion
    class Error < StandardError; end

    EVENTOS = %w[factura_venta_credito factura_venta_contado factura_venta_costo_ventas].freeze

    def diagnostico(evento, factura:)
      return 'La contabilización ya fue procesada.' if evento.procesada_historicamente?
      return 'El evento está en proceso; revise su ejecución antes de reintentar.' if evento.estado == 'procesando'
      return 'No hay un adaptador seguro para este evento.' unless EVENTOS.include?(evento.evento_key) && evento.origen_type == 'CabeceraFactura'
      return 'La factura no es una venta local normal verificable para este evento.' unless fuente_valida?(factura, evento)
      nil
    end

    # Reconstruye exclusivamente desde documentos y reglas persistidos. La huella
    # debe coincidir con la propuesta original antes de escribir cualquier asiento.
    def ejecutar!(id:, actor:)
      raise Error, 'Se requiere un usuario autorizado.' unless actor&.persisted?
      asiento = ActiveRecord::Base.transaction do
        evento = ContabilizacionAutomatica.find(id)
        unless EVENTOS.include?(evento.evento_key) && evento.origen_type == 'CabeceraFactura'
          raise Error, 'No hay un adaptador seguro para este evento.'
        end
        if evento.procesada_historicamente?
          asiento_existente = evento.cabeza_asiento_contable
          raise Error, 'El evento procesado no conserva su asiento vinculado.' unless asiento_existente
          next asiento_existente
        end
        factura = CabeceraFactura.lock.find(evento.origen_id)
        bloqueo = diagnostico(evento, factura: factura)
        raise Error, bloqueo if bloqueo
        AdvisoryLock.acquire!("contabilizacion-automatica:#{evento.idempotency_key}")
        evento.lock!
        if evento.procesada_historicamente?
          asiento_existente = evento.cabeza_asiento_contable
          raise Error, 'El evento procesado no conserva su asiento vinculado.' unless asiento_existente
          next asiento_existente
        end
        bloqueo = diagnostico(evento, factura: factura)
        raise Error, bloqueo if bloqueo
        esperado = Contabilidad::AsientosAutomaticos::Previsualizador.new.evento_key_para!(factura)
        unless evento.evento_key == esperado || evento.evento_key == 'factura_venta_costo_ventas'
          raise Error, 'El evento no corresponde a la factura.'
        end
        PeriodoFiscal.with_open_period_for!(evento.fecha)
        vigentes = PlantillaAsientoAutomatico.vigente(evento.evento_key, evento.fecha).limit(2).to_a
        plantilla = vigentes.first
        unless vigentes.one? && plantilla.publicada_at.present? && plantilla.key == evento.plantilla_key &&
            plantilla.version == evento.plantilla_version
          raise Error, 'La versión original de la plantilla no está disponible para reproceso.'
        end
        detalles = factura.detalle_facturas.includes(:articulo).order(:id).to_a
        costo = evento.evento_key == 'factura_venta_costo_ventas'
        importes_detalle = costo ? Inventario::SalidaValorizada.importes_por_detalle!(factura: factura) : {}
        omitidos = if costo
          asignados = detalles.select { |d| d.asignaciones_despachos_independientes.exists? }.map(&:id)
          importes_detalle = importes_detalle.reject { |id, _| asignados.map(&:to_s).include?(id.to_s) }
          faltantes = FaltanteInventarioValorizado.where(origen_type: 'CabeceraFactura', origen_id: factura.id,
            tipo: 'faltante', cantidad_wac_cubierta_base: 0).pluck(:origen_detalle_id)
          (asignados + faltantes).uniq
        else
          []
        end
        propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
          plantilla: plantilla, fecha: evento.fecha, evento_key: evento.evento_key,
          origen_type: 'CabeceraFactura', origen_id: factura.id, revision: evento.revision,
          importes: costo ? {} : { total: factura.total_factura, itbis: factura.itbis, descuento_valor: factura.descuento },
          importes_por_detalle: importes_detalle, detalles_omitidos_ids: omitidos,
          contexto: costo ? { tercero: factura.cliente, entidad: factura.cliente, detalles: detalles } :
            { tercero: factura.cliente, entidad: factura.cliente, detalles: detalles, pagos: factura.metodos_de_pago.order(:id).to_a }
        )
        unless propuesta[:idempotency_key] == evento.idempotency_key && propuesta[:fingerprint] == evento.fingerprint
          raise Error, 'El origen o la configuración cambió desde el intento original; requiere revisión contable.'
        end
        resultado = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reproceso autorizado #{evento.evento_key} factura ##{factura.id}")
        IntentoReprocesoContable.create!(contabilizacion_automatica: evento, usuario: actor,
          cabeza_asiento_contable: resultado, resultado: 'procesado')
        resultado
      end
      asiento
    rescue ActiveRecord::RecordNotFound, PeriodoFiscal::PeriodoCerradoError,
      AsientosAutomaticos::ReglaIncompletaError, AsientosAutomaticos::CuentaNoResueltaError,
      AsientosAutomaticos::ErrorPersistencia, AsientosAutomaticos::ConflictoIdempotenciaError,
      Inventario::SalidaValorizada::Error => error
      registrar_fallo!(id, actor, error.message)
      raise Error, error.message
    rescue Error => error
      registrar_fallo!(id, actor, error.message)
      raise
    end

    private

    def fuente_valida?(factura, evento)
      factura && factura.estado? && factura.tipo.to_s.casecmp('venta').zero? && !factura.is_nota? &&
        !factura.is_adelantada? && factura.pre_factura.blank? && factura.divisa&.is_principal &&
        !factura.is_external && factura.serie != SerieFactura.electronica &&
        factura.fecha_equivalente&.to_date == evento.fecha.to_date
    end

    def registrar_fallo!(id, actor, mensaje)
      return unless actor&.persisted? && ContabilizacionAutomatica.exists?(id)

      IntentoReprocesoContable.create!(contabilizacion_automatica_id: id, usuario: actor,
        resultado: 'fallido', detalle: mensaje.to_s[0, 4000])
    end
  end
end
