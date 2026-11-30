require 'bigdecimal'

module Inventario
  class SalidaValorizada
    class Error < StandardError; end
    CAPTURA_FALTANTES_CERO_HABILITADA = false

    def self.registrar!(factura:, detalle:, movimiento_fisico:, actor:)
      validar_factura_normal!(factura)
      raise Error, 'El detalle de venta no pertenece a la factura.' unless detalle.is_a?(DetalleFactura) && detalle.persisted? && detalle.cabecera_factura_id == factura.id
      raise Error, 'El usuario autenticado no está disponible para valorizar la venta.' unless actor&.persisted?
      raise Error, 'No se encontró la salida física registrada para la línea de venta.' unless movimiento_fisico
      validar_identidad!(factura, detalle, movimiento_fisico, actor)
      return unless MovimientoFisico.inventariable?(detalle.articulo)

      cantidad_fisica = BigDecimal(movimiento_fisico.cantidad_en_unidades.to_s)
      cantidad_solicitada = BigDecimal(detalle.cantidad_en_unidades.to_s)
      if cantidad_fisica > cantidad_solicitada
        raise Error, 'La salida física excede la cantidad de la línea de venta.'
      end
      faltante_existente = nil
      if cantidad_fisica < cantidad_solicitada
        unless captura_faltante_permitida?(factura)
          raise Error, 'La salida física no cubre toda la cantidad de la línea. La venta se bloquea hasta habilitar una política segura de inventario negativo.'
        end
        faltante_existente = FaltanteInventarioValorizado.find_by(
          tipo: 'faltante', movimiento_fisico_id: movimiento_fisico.id
        )
        return validar_faltante_existente!(faltante_existente, factura: factura, detalle: detalle,
          movimiento_fisico: movimiento_fisico) if faltante_existente
      end
      cobertura_wac = cantidad_fisica < cantidad_solicitada ?
        validar_captura_faltante!(factura: factura, detalle: detalle, movimiento_fisico: movimiento_fisico) : cantidad_fisica

      existentes = MovimientoInventarioValorizado.where(
        articulo_id: detalle.articulo_id,
        origen_type: 'CabeceraFactura', origen_id: factura.id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
        tipo: 'venta', direccion: 'salida'
      ).order(:id).to_a
      if existentes.length > 1
        raise Error, 'La línea de venta tiene más de un movimiento valorizado; se requiere revisión antes de continuar.'
      end
      if existentes.one?
        movimiento = existentes.first
        unless movimiento.cantidad_base.to_d == cobertura_wac && movimiento.fecha_efectiva == movimiento_fisico.fecha_efectiva.to_date
          raise Error, 'El movimiento valorizado existente no coincide con la salida física de la línea de venta.'
        end
        registrar_faltante!(factura: factura, detalle: detalle, movimiento_fisico: movimiento_fisico,
          movimiento_wac: movimiento, cobertura_wac: cobertura_wac) if cantidad_fisica < cantidad_solicitada
        return movimiento
      end

      key_digest = Inventario::Ledger.fingerprint({
        factura_id: factura.id,
        detalle_id: detalle.id,
        movimiento_fisico_id: movimiento_fisico.id
      })
      movimiento_wac = if cobertura_wac.positive?
        LedgerValorizado.registrar!(
          articulo: detalle.articulo,
          origen: factura,
          origen_detalle: detalle,
          direccion: 'salida',
          tipo: 'venta',
          fecha_efectiva: factura.fecha_equivalente,
          cantidad_base: cobertura_wac,
          actor: actor,
          request_key: "venta-valor:#{factura.id}:#{detalle.id}:#{key_digest}"
        ).movimiento
      end
      registrar_faltante!(factura: factura, detalle: detalle, movimiento_fisico: movimiento_fisico,
        movimiento_wac: movimiento_wac, cobertura_wac: cobertura_wac) if cantidad_fisica < cantidad_solicitada
      movimiento_wac
    rescue LedgerValorizado::Error => error
      raise Error, error.message
    end

    def self.importes_por_detalle!(factura:)
      validar_factura_normal!(factura)
      detalles = factura.detalle_facturas.includes(:articulo).order(:id).to_a
      importes = {}

      detalles.each do |detalle|
        articulo = detalle.articulo
        raise Error, "La línea #{detalle.id} no tiene un artículo válido." unless articulo
        unless MovimientoFisico.inventariable?(articulo)
          importes[detalle.id.to_s] = { valor_funcional: BigDecimal('0') }
          next
        end

        asignaciones = detalle.asignaciones_despachos_independientes.includes(:detalle_conduce).order(:id).to_a
        if asignaciones.any?
          cantidad_asignada = asignaciones.sum { |asignacion| BigDecimal(asignacion.cantidad_base.to_s) }
          unless cantidad_asignada == BigDecimal(detalle.cantidad_en_unidades.to_s)
            raise Error, "Las asignaciones de la línea #{detalle.id} no cubren exactamente la cantidad facturada."
          end
          salida_directa = MovimientosInventario.where(
            origen_type: 'CabeceraFactura', origen_id: factura.id,
            origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
            articulo_id: articulo.id, evento: 'factura_salida', reversa_de_id: nil
          ).exists?
          wac_directo = MovimientoInventarioValorizado.where(
            origen_type: 'CabeceraFactura', origen_id: factura.id,
            origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
            articulo_id: articulo.id, tipo: 'venta', direccion: 'salida'
          ).exists?
          raise Error, "La línea #{detalle.id} tiene una salida duplicada además de sus despachos asignados." if salida_directa || wac_directo

          asignaciones.each do |asignacion|
            dispatch = asignacion.detalle_conduce
            raise Error, "El despacho asignado ##{dispatch&.id} no conserva una política COGS independiente verificable." unless
              %w[al_conducir al_facturar].include?(dispatch&.cogs_conduce_independiente_snapshot)
            raise Error, "El despacho asignado ##{dispatch.id} no conserva fuentes físicas/WAC exactas." unless
              ConducesIndependientesDisponibles.identidad_coincide?(detalle_factura: detalle, detalle_conduce: dispatch)
            raise Error, "La factura no puede ser anterior al despacho ##{dispatch.id}." unless
              factura.fecha_equivalente&.to_date && dispatch.cabecera_conduce.fecha_equivalente&.to_date &&
              factura.fecha_equivalente.to_date >= dispatch.cabecera_conduce.fecha_equivalente.to_date
            raise Error, "El despacho asignado ##{dispatch.id} no conserva snapshot contable verificable." if
              dispatch.contabilidad_habilitada_snapshot.nil?

            case dispatch.cogs_conduce_independiente_snapshot
            when 'al_conducir'
              if dispatch.contabilidad_habilitada_snapshot == true
                raise Error, "El despacho ##{dispatch.id} no conserva asignación al_conducir con COGS histórico." unless asignacion.modo_cogs == 'al_conducir'
                AsignacionConduceFactura.validar_cogs_historico!(dispatch)
              elsif dispatch.contabilidad_habilitada_snapshot == false && system_has_contabilidad == false
                raise Error, "El despacho ##{dispatch.id} sin contabilidad debe conservar asignación sin_contabilidad." unless asignacion.modo_cogs == 'sin_contabilidad'
              else
                raise Error, "El despacho ##{dispatch.id} no puede asignarse porque contabilidad está activa o sin determinar y no tiene COGS histórico."
              end
            when 'al_facturar'
              if dispatch.contabilidad_habilitada_snapshot == true
                unless system_has_contabilidad == true && asignacion.modo_cogs == 'al_facturar_diferido'
                  raise Error, "El despacho ##{dispatch.id} conserva costo transitorio; requiere contabilidad activa y snapshot diferido al facturar."
                end
              elsif system_has_contabilidad == true
                raise Error, "El despacho ##{dispatch.id} requiere snapshot directo al facturar cuando la contabilidad está activa." unless asignacion.modo_cogs == 'al_facturar_directo'
              elsif system_has_contabilidad == false
                raise Error, "El despacho ##{dispatch.id} sin contabilidad debe conservar asignación sin_contabilidad." unless asignacion.modo_cogs == 'sin_contabilidad'
              else
                raise Error, "No se puede determinar el modo contable para el despacho ##{dispatch.id}."
              end
            end
          end
          # El despacho ya hizo la salida física/WAC. La factura no debe
          # repetir la salida ni generar COGS de línea; al_facturar se liquida
          # después mediante el servicio que usa el snapshot M:N histórico.
          importes[detalle.id.to_s] = { valor_funcional: BigDecimal('0') }
          next
        end

        fisicos = MovimientosInventario.where(
          origen_type: 'CabeceraFactura', origen_id: factura.id,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
          articulo_id: articulo.id, evento: 'factura_salida', reversa_de_id: nil
        ).order(:id).to_a
        raise Error, "La línea inventariable #{detalle.id} no tiene exactamente una salida física verificable." unless fisicos.length == 1
        fisico = fisicos.first
        raise Error, "La fecha de salida física de la línea #{detalle.id} no coincide con la factura." unless fisico.fecha_efectiva&.to_date == factura.fecha_equivalente&.to_date

        faltantes = FaltanteInventarioValorizado.where(
          origen_type: 'CabeceraFactura', origen_id: factura.id,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id
        ).order(:id).to_a
        if faltantes.any?
          raise Error, "La línea #{detalle.id} tiene asignaciones de faltante no verificables." unless
            faltantes.length == 1 && faltantes.first.tipo == 'faltante' && CAPTURA_FALTANTES_CERO_HABILITADA
          faltante = faltantes.first
          cantidad = faltante.cantidad_wac_cubierta_base
          raise Error, "El faltante de la línea #{detalle.id} no conserva un snapshot WAC verificable." if cantidad.nil?
          raise Error, "La línea #{detalle.id} no conserva una salida física/WAC conciliada." unless
            faltante.movimiento_fisico_id == fisico.id && faltante.cantidad_solicitada_base.to_d == detalle.cantidad_en_unidades.to_d &&
            faltante.cantidad_cubierta_fisica_base.to_d == fisico.cantidad_en_unidades.to_d &&
            faltante.cantidad_cubierta_fisica_base.to_d == cantidad.to_d &&
            faltante.cantidad_faltante_base.to_d == detalle.cantidad_en_unidades.to_d - cantidad.to_d &&
            faltante.politica_snapshot == 'permitir_costo_provisional_cero' &&
            faltante.orden_regularizacion_snapshot.present? && faltante.tratamiento_cierre_snapshot.present? &&
            faltante.fecha_efectiva == factura.fecha_equivalente.to_date
        else
          cantidad = fisico.cantidad_en_unidades.to_d
          unless cantidad == detalle.cantidad_en_unidades.to_d
            raise Error, "La salida física de la línea #{detalle.id} no cubre toda la cantidad facturada."
          end
        end
        if cantidad.zero?
          raise Error, "El faltante de la línea #{detalle.id} referencia un movimiento WAC pese a tener cobertura cero." if
            faltantes.any? && faltantes.first.movimiento_wac_id.present?
          if MovimientoInventarioValorizado.where(
            origen_type: 'CabeceraFactura', origen_id: factura.id,
            origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
            articulo_id: articulo.id, tipo: 'venta', direccion: 'salida'
          ).exists?
            raise Error, "La línea #{detalle.id} tiene una salida valorizada aunque su movimiento físico sea cero."
          end
          importes[detalle.id.to_s] = { valor_funcional: BigDecimal('0') }
          next
        end

        valorizados = MovimientoInventarioValorizado.where(
          origen_type: 'CabeceraFactura', origen_id: factura.id,
          origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
          articulo_id: articulo.id, tipo: 'venta', direccion: 'salida'
        ).order(:id).to_a
        raise Error, "La línea inventariable #{detalle.id} no tiene exactamente una salida valorizada verificable." unless valorizados.length == 1
        valorizado = valorizados.first
        expected_wac = faltantes.first&.movimiento_wac
        if faltantes.any? && expected_wac&.id != valorizado.id
          raise Error, "La salida WAC de la línea #{detalle.id} no coincide con la referencia persistida del faltante."
        end
        unless valorizado.cantidad_base.to_d == cantidad.to_d && valorizado.fecha_efectiva == fisico.fecha_efectiva.to_date
          raise Error, "La salida valorizada de la línea #{detalle.id} no coincide con su cobertura física/WAC."
        end

        importes[detalle.id.to_s] = { valor_funcional: valorizado.valor_funcional }
      end

      importes
    end

    def self.validar_factura_normal!(factura)
      adelantada_valida = factura&.is_adelantada? && Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(factura)
      elegible = factura.is_a?(CabeceraFactura) && factura.persisted? && factura.estado &&
        factura.tipo.to_s.downcase == 'venta' && !factura.is_nota? && factura.pre_factura.blank? &&
        (!factura.is_adelantada? || adelantada_valida)
      raise Error, 'Solo se puede contabilizar el costo de una venta normal o una factura adelantada con salida al facturar.' unless elegible
    end

    def self.validar_identidad!(factura, detalle, movimiento_fisico, actor)
      validar_factura_normal!(factura)
      raise Error, 'El detalle de venta no pertenece a la factura.' unless detalle.is_a?(DetalleFactura) && detalle.persisted? && detalle.cabecera_factura_id == factura.id
      raise Error, 'El movimiento físico de salida no se encuentra registrado.' unless movimiento_fisico.is_a?(MovimientosInventario) && movimiento_fisico.persisted?
      consistente = movimiento_fisico.origen_type == 'CabeceraFactura' && movimiento_fisico.origen_id == factura.id &&
        movimiento_fisico.origen_detalle_type == 'DetalleFactura' && movimiento_fisico.origen_detalle_id == detalle.id &&
        movimiento_fisico.articulo_id == detalle.articulo_id && movimiento_fisico.evento == 'factura_salida' &&
        OperadoresMovimiento.return_operador(movimiento_fisico.accion) == '-'
      raise Error, 'El movimiento físico no coincide con la salida de la línea de venta.' unless consistente
      raise Error, 'El usuario autenticado no está disponible para valorizar la venta.' unless actor&.persisted?
    end

    def self.captura_faltante_permitida?(factura)
      CAPTURA_FALTANTES_CERO_HABILITADA &&
        ConfiguracionInventarioCosteo.find_by(singleton_key: 'principal')&.inventario_negativo == 'permitir_costo_provisional_cero' &&
        factura.is_a?(CabeceraFactura) && !factura.is_adelantada? && !factura.is_nota? && factura.pre_factura.blank? &&
        factura.is_external != true && factura.serie != SerieFactura.electronica &&
        factura.tipo_factura&.serie != SerieFactura.electronica && factura.condicion.to_s.casecmp('Crédito').zero? &&
        factura.metodos_de_pago.empty? && factura.detalle_recibos.empty? && factura.pago_factura_detalles.empty?
    end

    def self.validar_captura_faltante!(factura:, detalle:, movimiento_fisico:)
      raise Error, 'El registro durable de faltantes sigue deshabilitado; la venta se bloqueó sin cambios.' unless
        captura_faltante_permitida?(factura)
      raise Error, 'La cantidad física/WAC no puede conciliarse con el detalle y la fecha de venta.' unless
        movimiento_fisico.origen_detalle_id == detalle.id && movimiento_fisico.origen_id == factura.id &&
        movimiento_fisico.fecha_efectiva&.to_date == factura.fecha_equivalente&.to_date

      Inventario::Ledger.lock!
      articulo = Articulo.lock.find_by(id: detalle.articulo_id)
      saldo_wac = SaldoInventarioValorizado.lock.find_by(articulo_id: detalle.articulo_id)
      raise Error, 'No se puede conciliar la existencia física y WAC antes de capturar un faltante.' unless articulo && saldo_wac

      cantidad_solicitada = detalle.cantidad_en_unidades.to_d
      cantidad_fisica = movimiento_fisico.cantidad_en_unidades.to_d
      cantidad_fisica_anterior = articulo.existencia.to_d + cantidad_fisica
      cobertura_wac = [cantidad_solicitada, saldo_wac.cantidad_base.to_d].min
      unless cantidad_fisica_anterior == saldo_wac.cantidad_base.to_d && cantidad_fisica == cobertura_wac
        raise Error, 'Los saldos físicos y WAC no están conciliados con la salida; la venta se revirtió y no se registró un faltante.'
      end
      PeriodoFiscal.with_open_period_for!(factura.fecha_equivalente.to_date)
      cobertura_wac
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    def self.registrar_faltante!(factura:, detalle:, movimiento_fisico:, movimiento_wac:, cobertura_wac:)
      config = ConfiguracionInventarioCosteo.find_by(singleton_key: 'principal')
      raise Error, 'No se pueden capturar faltantes sin snapshots completos de política y regularización.' unless
        config&.orden_regularizacion_faltantes.present? && config&.tratamiento_faltantes_cierre.present?
      solicitada = detalle.cantidad_en_unidades.to_d
      fisica = movimiento_fisico.cantidad_en_unidades.to_d
      raise Error, 'La línea no tiene una cantidad faltante positiva.' unless solicitada > cobertura_wac && fisica == cobertura_wac

      fingerprint_data = {
        factura_id: factura.id, detalle_id: detalle.id, movimiento_fisico_id: movimiento_fisico.id,
        movimiento_wac_id: movimiento_wac&.id, solicitada: solicitada.to_s('F'), cobertura_wac: cobertura_wac.to_s('F')
      }
      fingerprint = Inventario::Ledger.fingerprint(fingerprint_data)
      request_key = "faltante-venta:#{factura.id}:#{detalle.id}:#{movimiento_fisico.id}"
      existing = FaltanteInventarioValorizado.find_by(request_key: request_key)
      if existing
        Inventario::Idempotency.resolve!(existing, fingerprint)
        return existing
      end

      snapshot_cuenta_cogs = SnapshotCuentaCostoVentasFaltante.resolver!(
        fecha_efectiva: factura.fecha_equivalente,
        articulo: detalle.articulo
      )

      FaltanteInventarioValorizado.create!(
        articulo: detalle.articulo,
        movimiento_fisico: movimiento_fisico,
        movimiento_wac: movimiento_wac,
        user: factura.user,
        origen: factura,
        origen_detalle: detalle,
        fecha_efectiva: factura.fecha_equivalente.to_date,
        cantidad_solicitada_base: solicitada,
        cantidad_cubierta_fisica_base: fisica,
        cantidad_wac_cubierta_base: cobertura_wac,
        cantidad_faltante_base: solicitada - cobertura_wac,
        politica_snapshot: 'permitir_costo_provisional_cero',
        orden_regularizacion_snapshot: config.orden_regularizacion_faltantes,
        tratamiento_cierre_snapshot: config.tratamiento_faltantes_cierre,
        **snapshot_cuenta_cogs,
        tipo: 'faltante',
        request_key: request_key,
        request_fingerprint: fingerprint
      )
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    rescue Inventario::Idempotency::Conflict => error
      raise Error, error.message
    rescue SnapshotCuentaCostoVentasFaltante::Error => error
      raise Error, error.message
    end

    def self.validar_faltante_existente!(faltante, factura:, detalle:, movimiento_fisico:)
      raise Error, 'Existe un faltante sin vínculo WAC verificable; requiere revisión manual.' unless
        faltante&.cantidad_wac_cubierta_base.present?
      movimiento_wac = faltante.movimiento_wac
      cobertura_wac = faltante.cantidad_wac_cubierta_base.to_d
      consistente = faltante.origen == factura && faltante.origen_detalle == detalle &&
        faltante.movimiento_fisico_id == movimiento_fisico.id &&
        faltante.tipo == 'faltante' && faltante.politica_snapshot == 'permitir_costo_provisional_cero' &&
        faltante.orden_regularizacion_snapshot.present? && faltante.tratamiento_cierre_snapshot.present? &&
        faltante.cantidad_solicitada_base.to_d == detalle.cantidad_en_unidades.to_d &&
        faltante.cantidad_cubierta_fisica_base.to_d == movimiento_fisico.cantidad_en_unidades.to_d &&
        faltante.cantidad_cubierta_fisica_base.to_d == cobertura_wac &&
        faltante.cantidad_faltante_base.to_d == detalle.cantidad_en_unidades.to_d - cobertura_wac &&
        faltante.fecha_efectiva == factura.fecha_equivalente.to_date
      if cobertura_wac.zero?
        consistente &&= movimiento_wac.nil?
      else
        consistente &&= movimiento_wac&.persisted? && movimiento_wac.cantidad_base.to_d == cobertura_wac &&
          movimiento_wac.tipo == 'venta' && movimiento_wac.direccion == 'salida' &&
          movimiento_wac.articulo_id == detalle.articulo_id && movimiento_wac.origen == factura &&
          movimiento_wac.origen_detalle == detalle && movimiento_wac.fecha_efectiva == faltante.fecha_efectiva
      end
      raise Error, 'El faltante persistido no coincide con las fuentes física/WAC exactas.' unless consistente

      movimiento_wac
    end
    private_class_method :validar_identidad!, :captura_faltante_permitida?, :validar_captura_faltante!,
      :registrar_faltante!, :validar_faltante_existente!
  end
end
