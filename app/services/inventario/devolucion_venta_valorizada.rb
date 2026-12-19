require 'bigdecimal'

module Inventario
  class DevolucionVentaValorizada
    class Error < StandardError; end
    POLITICAS = %w[revertir_costo_origen promedio_vigente].freeze

    def self.salida_wac_existente?(detalle:)
      factura_linea = detalle.detalle_factura
      return false unless factura_linea&.persisted?

      MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraFactura', origen_id: factura_linea.cabecera_factura_id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: factura_linea.id,
        tipo: 'venta', direccion: 'salida'
      ).exists?
    end

    def self.ledger_wac_existente?(articulo_id:)
      SaldoInventarioValorizado.exists?(articulo_id: articulo_id) ||
        MovimientoInventarioValorizado.exists?(articulo_id: articulo_id)
    end

    def prevalidar!(nota:, detalle:)
      return true unless detalle.cantidad_en_unidades.to_d.positive? && MovimientoFisico.inventariable?(detalle.articulo)

      origen, politica, cantidad_previa, valor_previo = contexto!(nota: nota, detalle: detalle)
      cantidad_total = cantidad_previa + decimal!(detalle.cantidad_en_unidades, 'cantidad devuelta')
      raise Error, 'La devolución valorizada acumulada supera la salida de inventario de la venta.' if cantidad_total > origen.cantidad_base.to_d

      if politica == 'revertir_costo_origen'
        raise Error, 'La salida WAC original no conserva un valor funcional positivo.' unless origen.valor_funcional.to_d.positive?
        valor_objetivo(origen, cantidad_total, valor_previo)
      else
        saldo = SaldoInventarioValorizado.find_by(articulo_id: detalle.articulo_id)
        unless saldo&.cantidad_base.to_d.positive? && saldo.valor_funcional.to_d.positive? && saldo.costo_promedio_funcional.to_d.positive?
          raise Error, 'El promedio vigente del artículo no es positivo; no se puede valorizar la devolución.'
        end
      end

      fecha = parsear_fecha(nota.fecha_equivalente)
      PeriodoFiscal.with_open_period_for!(fecha)
      ultimo = MovimientoInventarioValorizado.where(articulo_id: detalle.articulo_id).order(fecha_efectiva: :desc, id: :desc).first
      raise Error, 'La fecha de devolución es anterior al último movimiento valorizado del artículo.' if ultimo && fecha < ultimo.fecha_efectiva
      true
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    def registrar!(nota:, detalle:, actor:, request_key:)
      return nil unless detalle.cantidad_en_unidades.to_d.positive? && MovimientoFisico.inventariable?(detalle.articulo)

      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        origen, politica, cantidad_previa, valor_previo = contexto!(nota: nota, detalle: detalle)
        cantidad = decimal!(detalle.cantidad_en_unidades, 'cantidad devuelta')
        fisicos = MovimientosInventario.where(
          origen_type: 'Nota', origen_id: nota.id,
          origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle.id,
          articulo_id: detalle.articulo_id, evento: 'nota_credito_devolucion', reversa_de_id: nil
        ).order(:id).lock.to_a
        unless fisicos.one? && OperadoresMovimiento.return_operador(fisicos.first.accion) == '+' &&
               fisicos.first.cantidad_en_unidades.to_d == cantidad
          raise Error, 'La entrada física de la devolución debe estar registrada una sola vez y coincidir con la cantidad valorizada.'
        end
        cantidad_total = cantidad_previa + cantidad
        raise Error, 'La devolución valorizada acumulada supera la salida de inventario de la venta.' if cantidad_total > origen.cantidad_base.to_d

        fecha = parsear_fecha(nota.fecha_equivalente)
        PeriodoFiscal.with_open_period_for!(fecha)
        ultimo = MovimientoInventarioValorizado.where(articulo_id: detalle.articulo_id).order(fecha_efectiva: :desc, id: :desc).first
        raise Error, 'La fecha de devolución es anterior al último movimiento valorizado del artículo.' if ultimo && fecha < ultimo.fecha_efectiva

        valor = if politica == 'revertir_costo_origen'
          valor_objetivo(origen, cantidad_total, valor_previo)
        else
          saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: detalle.articulo_id)
          unless saldo&.cantidad_base.to_d.positive? && saldo.valor_funcional.to_d.positive? && saldo.costo_promedio_funcional.to_d.positive?
            raise Error, 'El promedio vigente del artículo no es positivo; no se puede valorizar la devolución.'
          end
          (cantidad * saldo.costo_promedio_funcional.to_d).round(LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        end
        raise Error, 'La devolución no produce un valor funcional positivo.' unless valor.positive?

        costo = (valor / cantidad).round(LedgerValorizado::DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
        LedgerValorizado.registrar!(
          articulo: detalle.articulo,
          origen: nota,
          origen_detalle: detalle,
          direccion: 'entrada',
          tipo: 'devolucion_venta',
          fecha_efectiva: fecha,
          cantidad_base: cantidad,
          costo_unitario_funcional: costo,
          movimiento_venta_origen: origen,
          actor: actor,
          request_key: request_key
        ).movimiento
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error => error
      raise Error, error.message
    end

    def prevalidar_asignaciones_despacho!(nota:, detalle:)
      contextos = contextos_asignaciones_despacho!(nota: nota, detalle: detalle)
      cantidad_total = contextos.sum { |contexto| contexto.fetch(:asignacion).cantidad_base.to_d }
      raise Error, 'La suma asignada a despachos no coincide con las unidades devueltas.' unless cantidad_total == decimal!(detalle.cantidad_en_unidades, 'cantidad devuelta')

      contextos.each do |contexto|
        _, politica, cantidad_previa, valor_previo = contexto.values_at(:origen, :politica, :cantidad_previa, :valor_previo)
        origen = contexto.fetch(:origen)
        cantidad = contexto.fetch(:asignacion).cantidad_base.to_d
        cantidad_acumulada = cantidad_previa + cantidad
        raise Error, 'La devolución acumulada supera las unidades del despacho seleccionado.' if cantidad_acumulada > origen.cantidad_base.to_d

        if politica == 'revertir_costo_origen'
          valor = valor_objetivo(origen, cantidad_acumulada, valor_previo)
        else
          validar_promedio_vigente!(articulo_id: origen.articulo_id)
          saldo = SaldoInventarioValorizado.find_by!(articulo_id: origen.articulo_id)
          valor = (cantidad * saldo.costo_promedio_funcional.to_d).round(LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        end
        contexto.fetch(:asignacion).validar_valor_al_facturar!(valor_wac: valor)
        validar_fecha_y_orden!(nota: nota, articulo_id: origen.articulo_id)
      end
      true
    rescue AsignacionDespachoNotaCredito::Error => error
      raise Error, error.message
    end

    def registrar_asignaciones_despacho!(nota:, detalle:, actor:)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        contextos = contextos_asignaciones_despacho!(nota: nota, detalle: detalle)
        cantidad_total = contextos.sum { |contexto| contexto.fetch(:asignacion).cantidad_base.to_d }
        raise Error, 'La suma asignada a despachos no coincide con las unidades devueltas.' unless cantidad_total == decimal!(detalle.cantidad_en_unidades, 'cantidad devuelta')

        fisicos = MovimientosInventario.where(
          origen_type: 'Nota', origen_id: nota.id,
          origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle.id,
          articulo_id: detalle.articulo_id, evento: 'nota_credito_devolucion', reversa_de_id: nil
        ).order(:id).lock.to_a
        unless fisicos.one? && OperadoresMovimiento.return_operador(fisicos.first.accion) == '+' &&
            fisicos.first.cantidad_en_unidades.to_d == cantidad_total
          raise Error, 'La entrada física de la devolución no coincide exactamente con las asignaciones WAC de los despachos.'
        end

        contextos.map do |contexto|
          asignacion = contexto.fetch(:asignacion)
          origen = contexto.fetch(:origen)
          politica = contexto.fetch(:politica)
          cantidad = asignacion.cantidad_base.to_d
          cantidad_previa = contexto.fetch(:cantidad_previa)
          valor_previo = contexto.fetch(:valor_previo)
          request_key = "nota:#{nota.id}:asignacion_despacho:#{asignacion.id}:wac"
          movimiento_existente = MovimientoInventarioValorizado.lock.find_by(request_key: request_key)
          if movimiento_existente
            unless movimiento_existente.origen_type == 'Nota' && movimiento_existente.origen_id == nota.id &&
                movimiento_existente.origen_detalle_type == 'DetalleFacturaNota' && movimiento_existente.origen_detalle_id == detalle.id &&
                movimiento_existente.movimiento_venta_origen_id == origen.id && movimiento_existente.articulo_id == detalle.articulo_id &&
                movimiento_existente.cantidad_base.to_d == cantidad && movimiento_existente.tipo == 'devolucion_venta' &&
                movimiento_existente.direccion == 'entrada' && movimiento_existente.reverso.blank?
              raise Error, 'La clave idempotente de la asignación ya existe con datos distintos; requiere revisión manual.'
            end
            sellar_snapshot_asignacion!(asignacion: asignacion, movimiento_wac: movimiento_existente)
            next movimiento_existente
          end
          cantidad_acumulada = cantidad_previa + cantidad
          raise Error, 'La devolución acumulada supera las unidades del despacho seleccionado.' if cantidad_acumulada > origen.cantidad_base.to_d

          fecha = parsear_fecha(nota.fecha_equivalente)
          validar_fecha_y_orden!(nota: nota, articulo_id: origen.articulo_id, fecha: fecha)
          valor = if politica == 'revertir_costo_origen'
            valor_objetivo(origen, cantidad_acumulada, valor_previo)
          else
            saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: origen.articulo_id)
            validar_promedio_vigente!(articulo_id: origen.articulo_id, saldo: saldo)
            (cantidad * saldo.costo_promedio_funcional.to_d).round(LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
          end
          raise Error, 'La devolución no produce un valor funcional positivo.' unless valor.positive?

          costo = (valor / cantidad).round(LedgerValorizado::DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
          movimiento = LedgerValorizado.registrar!(
            articulo: detalle.articulo,
            origen: nota,
            origen_detalle: detalle,
            direccion: 'entrada',
            tipo: 'devolucion_venta',
            fecha_efectiva: fecha,
            cantidad_base: cantidad,
            costo_unitario_funcional: costo,
            movimiento_venta_origen: origen,
            actor: actor,
            request_key: "nota:#{nota.id}:asignacion_despacho:#{asignacion.id}:wac"
          ).movimiento
          sellar_snapshot_asignacion!(asignacion: asignacion, movimiento_wac: movimiento)
          movimiento
        end
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error => error
      raise Error, error.message
    end

    private

    def contextos_asignaciones_despacho!(nota:, detalle:)
      factura_linea = detalle.detalle_factura
      factura = factura_linea&.cabecera_factura
      adelantada_al_conducir = factura&.is_adelantada? && factura.evento_salida_factura_adelantada == 'al_conducir'
      normal_con_despachos = factura.present? && !factura.is_adelantada? &&
        nota.tipo_factura_id.to_i == TiposNotasId.credito.to_i &&
        AsignacionDespachoNotaCredito.factura_normal_tiene_despachos!(factura_linea)
      unless detalle.factura_aplicada&.nota_id == nota.id && factura_linea&.persisted? &&
          factura_linea.articulo_id == detalle.articulo_id && factura_linea.cabecera_factura_id == detalle.factura_aplicada.cabecera_factura_id &&
          (adelantada_al_conducir || normal_con_despachos)
        raise Error, 'La línea de devolución no pertenece a una factura al_conducir con despachos verificables.'
      end

      asignaciones = AsignacionDespachoNotaCredito.where(detalle_factura_nota_id: detalle.id)
        .includes(:detalle_conduce).order(:detalle_conduce_id).lock.to_a
      raise Error, 'La devolución al_conducir requiere asignaciones persistidas a los despachos de origen.' if asignaciones.empty?
      asignaciones.each do |asignacion|
        usada_por_otra_linea = AsignacionDespachoNotaCredito.joins(detalle_factura_nota: { factura_aplicada: :nota })
          .where(detalle_conduce_id: asignacion.detalle_conduce_id, notas: { id: nota.id })
          .where.not(detalle_factura_nota_id: detalle.id).exists?
        raise Error, 'La misma nota no puede devolver dos veces desde el mismo despacho en líneas distintas.' if usada_por_otra_linea
      end

      configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
      politica = configuracion&.devoluciones_venta
      raise Error, 'Configure la política de devoluciones de venta antes de aceptar devoluciones de inventario.' unless POLITICAS.include?(politica)

      asignaciones.map do |asignacion|
        dispatch = asignacion.detalle_conduce
        dispatch_vinculado = dispatch&.detalle_factura_id == factura_linea.id &&
          dispatch.evento_salida_factura_adelantada == 'al_conducir'
        asignacion_factura = asignacion.asignacion_conduce_factura
        dispatch_independiente = normal_con_despachos && dispatch&.detalle_factura_id.nil? &&
          dispatch&.evento_salida_factura_adelantada.blank? &&
          asignacion_factura&.detalle_factura_id == factura_linea.id && asignacion_factura&.detalle_conduce_id == dispatch.id &&
          %w[al_conducir al_facturar_diferido al_facturar_directo sin_contabilidad].include?(asignacion_factura&.modo_cogs)
        unless dispatch&.persisted? && (dispatch_vinculado || dispatch_independiente) &&
            dispatch.articulo_id == detalle.articulo_id && dispatch.cabecera_conduce&.estado?
          raise Error, 'El despacho asignado ya no corresponde a la línea de factura activa.'
        end

        source_rows = MovimientoInventarioValorizado.where(
          origen_type: 'CabeceraConduce', origen_id: dispatch.cabecera_conduce_id,
          origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id,
          articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil
        ).order(:id).lock.to_a
        raise Error, 'El despacho seleccionado no conserva una salida WAC única.' unless source_rows.one?
        origen = source_rows.first
        unless origen.cantidad_base.to_d == dispatch.cantidad_en_unidades.to_d && origen.cantidad_base.to_d.positive? && origen.reverso.blank?
          raise Error, 'La salida WAC del despacho no coincide con sus unidades o ya fue revertida.'
        end
        validar_cogs_historico_despacho!(dispatch: dispatch, asignacion_factura: dispatch_independiente ? asignacion_factura : nil)

        prior = MovimientoInventarioValorizado.where(
          tipo: 'devolucion_venta', direccion: 'entrada', movimiento_venta_origen_id: origen.id,
          origen_type: 'Nota', reversa_de_id: nil
        ).where.not(origen_id: nota.id).order(:id).lock.to_a.select { |row| row.reverso.blank? && row.origen&.estado? }
        {
          asignacion: asignacion,
          origen: origen,
          politica: politica,
          cantidad_previa: prior.sum { |row| row.cantidad_base.to_d },
          valor_previo: prior.sum { |row| row.valor_funcional.to_d }
        }
      end
    end

    def validar_cogs_historico_despacho!(dispatch:, asignacion_factura: nil)
      if asignacion_factura
        AsignacionDespachoNotaCredito.validar_snapshot_factura!(dispatch: dispatch, asignacion_factura: asignacion_factura)
        return true
      end

      evento = ContabilizacionAutomatica.find_by(
        evento_key: 'factura_venta_costo_ventas', origen_type: 'DetalleConduce', origen_id: dispatch.id,
        revision: 1, estado: 'procesada'
      )
      asiento = evento&.cabeza_asiento_contable
      if dispatch.cogs_conduce_independiente_snapshot == 'al_conducir' &&
          dispatch.contabilidad_habilitada_snapshot == false && evento.blank?
        return true
      end
      if dispatch.cogs_conduce_independiente_snapshot == 'al_conducir' &&
          dispatch.contabilidad_habilitada_snapshot.nil? && evento.blank?
        raise Error, 'El despacho no conserva el snapshot contable necesario para determinar si tuvo asiento COGS.'
      end
      unless evento&.procesada_historicamente? && asiento&.persisted? && asiento.estado && asiento.is_validated
        raise Error, 'El despacho seleccionado no conserva un asiento COGS histórico activo y validado.'
      end

      %w[costo_ventas inventario].each do |rol|
        lines = asiento.detalles_asientos_contables.where(
          rol_contable: rol, origen_detalle_type: 'DetalleConduce', origen_detalle_id: dispatch.id
        ).to_a
        side = rol == 'costo_ventas' ? :valor_debito : :valor_credito
        unless lines.one? && lines.first.public_send(side).to_d.positive? && lines.first.cuenta_contable_auxiliar_id.present?
          raise Error, "El asiento COGS del despacho no conserva una cuenta histórica única para #{rol}."
        end
      end
    end

    def validar_promedio_vigente!(articulo_id:, saldo: nil)
      saldo ||= SaldoInventarioValorizado.lock.find_by(articulo_id: articulo_id)
      unless saldo&.cantidad_base.to_d.positive? && saldo.valor_funcional.to_d.positive? && saldo.costo_promedio_funcional.to_d.positive?
        raise Error, 'El promedio vigente del artículo no es positivo; no se puede valorizar la devolución.'
      end
      true
    end

    def validar_fecha_y_orden!(nota:, articulo_id:, fecha: nil)
      fecha ||= parsear_fecha(nota.fecha_equivalente)
      PeriodoFiscal.with_open_period_for!(fecha)
      ultimo = MovimientoInventarioValorizado.where(articulo_id: articulo_id).order(fecha_efectiva: :desc, id: :desc).first
      raise Error, 'La fecha de devolución es anterior al último movimiento valorizado del artículo.' if ultimo && fecha < ultimo.fecha_efectiva
      true
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    def contexto!(nota:, detalle:)
      raise Error, 'La línea de devolución no pertenece a una factura de venta.' unless detalle.factura_aplicada&.nota_id == nota.id
      factura_linea = detalle.detalle_factura
      unless factura_linea&.persisted? && factura_linea.articulo_id == detalle.articulo_id && factura_linea.cabecera_factura_id == detalle.factura_aplicada.cabecera_factura_id
        raise Error, 'La línea de nota no coincide con el artículo y detalle de factura de origen.'
      end
      movimientos = MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraFactura', origen_id: factura_linea.cabecera_factura_id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: factura_linea.id,
        articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida', reversa_de_id: nil
      ).order(:id).lock.to_a
      raise Error, 'La salida de venta no tiene un movimiento WAC único y verificable.' unless movimientos.one?
      origen = movimientos.first
      unless origen.cantidad_base.to_d == factura_linea.cantidad_en_unidades.to_d && origen.cantidad_base.to_d.positive?
        raise Error, 'La salida WAC original no coincide con las unidades vendidas.'
      end
      raise Error, 'La salida WAC original ya fue revertida.' if origen.reverso.present?

      configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
      politica = configuracion&.devoluciones_venta
      raise Error, 'Configure la política de devoluciones de venta antes de aceptar devoluciones de inventario.' unless POLITICAS.include?(politica)

      active_note_ids = Nota.where(estado: true, tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact)
        .select(:id)
      rows = MovimientoInventarioValorizado.where(
        tipo: 'devolucion_venta', movimiento_venta_origen_id: origen.id,
        origen_type: 'Nota', origen_id: active_note_ids
      ).where.not(origen_id: nota.id).order(:id).lock.to_a
      [origen, politica, rows.sum { |row| row.cantidad_base.to_d }, rows.sum { |row| row.valor_funcional.to_d }]
    end

    def valor_objetivo(origen, cantidad_total, valor_previo)
      monto = if cantidad_total == origen.cantidad_base.to_d
        origen.valor_funcional.to_d
      else
        (origen.valor_funcional.to_d * cantidad_total / origen.cantidad_base.to_d)
          .round(LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
      end
      valor = monto - valor_previo
      raise Error, 'El costo acumulado de devoluciones excede el valor de la salida WAC original.' if valor.negative?
      valor
    end

    def sellar_snapshot_asignacion!(asignacion:, movimiento_wac:)
      case asignacion.snapshot_contable_estado
      when 'pendiente'
        asignacion.sellar_snapshot_contable!(movimiento_wac: movimiento_wac)
      when 'capturado'
        unless asignacion.valor_wac_devuelto.to_d == movimiento_wac.valor_funcional.to_d
          raise Error, 'El snapshot capturado de la asignación no coincide con su movimiento WAC histórico.'
        end
      else
        raise Error, 'La asignación histórica no conserva un snapshot contable verificable; requiere revisión manual.'
      end
    rescue AsignacionDespachoNotaCredito::Error => error
      raise Error, error.message
    end

    def decimal!(value, label)
      result = BigDecimal(value.to_s)
      raise Error, "El #{label} no es un importe decimal positivo." unless result.finite? && result.positive?
      result
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, "El #{label} no es un importe decimal válido."
    end

    def parsear_fecha(value)
      return value.to_date if value.is_a?(Date) || value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)

      Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError, Date::Error
      raise Error, 'La fecha efectiva de la devolución no es válida.'
    end
  end
end
