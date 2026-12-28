require 'bigdecimal'

module Inventario
  class CompraValorizada
    class Error < StandardError; end

    def self.validar_configuracion!(requiere_itbis: false, configuracion: nil)
      configuracion ||= ConfiguracionInventarioCosteo.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
      unless configuracion&.configurada?
        raise Error, 'No se puede valorizar la compra: complete la configuración de costeo de inventario antes de registrar facturas de compra.'
      end
      unless configuracion.compras_retroactivas == 'bloquear_si_hay_movimientos_posteriores'
        raise Error, 'La política de compras retroactivas guardada no tiene un motor operativo habilitado. Seleccione bloquear movimientos posteriores antes de valorizar compras.'
      end

      if requiere_itbis && configuracion.itbis_recuperable.blank?
        raise Error, 'La factura contiene ITBIS en una línea inventariable. Configure si ese ITBIS se separa como crédito fiscal o se incluye en el costo.'
      end

      configuracion
    end

    def self.bloquear_configuracion_para_transaccion!
      unless ActiveRecord::Base.connection.transaction_open?
        raise Error, 'La compra debe mantener la configuración de costeo bloqueada dentro de su transacción.'
      end

      Contabilidad::AdvisoryLock.acquire!(ConfiguracionCosteo::LOCK_KEY)
      ConfiguracionInventarioCosteo.lock.find_by(singleton_key: ConfiguracionCosteo::SINGLETON_KEY)
    end

    def self.cantidad_base!(detalle, articulo: nil, cantidad_comercial: nil, unidad: nil, cantidad_en_unidades: nil)
      articulo ||= Articulo.includes(:contenido_articulos, :tipo_articulo).find_by(id: detalle&.articulo_id)
      raise Error, 'No se encontró el artículo para convertir la cantidad de compra.' unless articulo

      cantidad_comercial ||= detalle&.cantidad
      unidad ||= detalle&.unidad
      cantidad_en_unidades = detalle&.cantidad_en_unidades if cantidad_en_unidades.nil?
      raise Error, 'Debe indicar la cantidad comercial de la compra.' if cantidad_comercial.blank?
      raise Error, 'Debe indicar la unidad comercial de la compra.' if unidad.blank?

      cantidad = decimal!(cantidad_comercial, 'La cantidad comercial de compra no es válida.')
      raise Error, 'La cantidad comercial de compra debe ser mayor que cero.' unless cantidad.positive?

      contenidos = Articulo.calcularContenidos(articulo).with_indifferent_access
      unidad_key = DetalleFacturaNota.normalizar_unidad(unidad, contenidos)
      multiplicador = contenidos[unidad_key]
      raise Error, 'La unidad comercial de compra no corresponde a las medidas configuradas para el artículo.' if multiplicador.blank?

      factor = decimal!(multiplicador, 'El factor de conversión de la unidad de compra no es válido.')
      raise Error, 'El factor de conversión de la unidad de compra debe ser mayor que cero.' unless factor.positive?

      cantidad_base = (cantidad * factor).round(LedgerValorizado::DECIMALES_CANTIDAD, BigDecimal::ROUND_HALF_UP)
      raise Error, 'La cantidad comercial positiva no representa unidades base.' unless cantidad_base.positive?

      if cantidad_en_unidades.present?
        enviada = decimal!(cantidad_en_unidades, 'La cantidad base enviada no es válida.')
        unless enviada >= 0 && enviada.round(LedgerValorizado::DECIMALES_CANTIDAD, BigDecimal::ROUND_HALF_UP) == cantidad_base
          raise Error, 'La cantidad en unidad base enviada no coincide con la conversión calculada por el servidor.'
        end
      end

      cantidad_base
    rescue ArgumentError, TypeError
      raise Error, 'La cantidad o el factor de conversión de la compra no es un número decimal válido.'
    end

    def self.registrar!(factura:, detalle:, request_key:, configuracion: nil)
      return unless factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
      articulo = detalle.articulo
      return unless MovimientoFisico.inventariable?(articulo)

      cantidad_base = cantidad_base!(detalle)
      cantidad_comercial = decimal!(detalle.cantidad, 'La cantidad comercial de compra no es válida.')
      costo_comercial = decimal!(detalle.costo, 'El costo unitario de compra es obligatorio y debe ser válido.')
      raise Error, 'El costo unitario de compra debe ser mayor que cero.' unless costo_comercial.positive?

      descuento = decimal!(detalle.descuento_valor.presence || 0, 'El descuento de la línea de compra no es válido.')
      itbis = decimal!(detalle.itbis.presence || 0, 'El ITBIS de la línea de compra no es válido.')
      raise Error, 'El descuento y el ITBIS de la compra no pueden ser negativos.' if descuento.negative? || itbis.negative?

      configuracion ||= bloquear_configuracion_para_transaccion!
      configuracion = validar_configuracion!(requiere_itbis: itbis.positive?, configuracion: configuracion)
      factura.inventario_costeo_configuracion_snapshot ||= configuracion if factura.respond_to?(:inventario_costeo_configuracion_snapshot)

      importe_neto = (costo_comercial * cantidad_comercial) - descuento
      raise Error, 'El descuento de la línea de compra no puede superar su costo bruto.' unless importe_neto.positive?
      if itbis.positive?
        tratamiento = ItbisCompra.historico!(politica: factura.itbis_recuperable_compra_snapshot, detalle: detalle)
        importe_neto += itbis if tratamiento == 'incluir_en_costo'
      end
      cargo = decimal!(detalle.cargo_indirecto_asignado_divisa || 0, 'La asignación del cargo no es válida.')
      if cargo.negative? || (cargo.positive? && factura.cargos_indirectos_politica_snapshot != 'capitalizar_prorrateados')
        raise Error, 'La asignación de cargos no coincide con la política histórica de la compra.'
      end
      importe_neto += cargo

      if factura.divisa_id.blank? || factura.divisa_codigo_snapshot.blank?
        raise Error, 'La factura no conserva la divisa histórica necesaria para valorizar la compra.'
      end
      tasa = decimal!(factura.tasa_aplicada, 'La factura no conserva una tasa histórica válida para convertir su costo a moneda funcional.')
      raise Error, 'La tasa histórica de la factura debe ser mayor que cero.' unless tasa.positive?
      fecha_factura = factura.fecha_equivalente&.to_date
      raise Error, 'La factura no tiene una fecha efectiva válida para valorizar la compra.' unless fecha_factura
      if factura.tasa_fecha_aplicada != fecha_factura
        raise Error, 'La fecha de la tasa histórica de compra no coincide con la fecha de la factura.'
      end
      if factura.tasa_cambio_id.blank? && tasa != BigDecimal('1')
        raise Error, 'La tasa histórica de la moneda principal debe ser 1.'
      end
      if factura.tasa_cambio_id.present? && factura.tasa_fecha_aplicada.blank?
        raise Error, 'La factura extranjera no conserva la fecha de su tasa histórica.'
      end

      valor_funcional = importe_neto * tasa
      costo_base_funcional = (valor_funcional / cantidad_base).round(LedgerValorizado::DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
      LedgerValorizado.registrar!(
        articulo: articulo,
        origen: factura,
        origen_detalle: detalle,
        direccion: 'entrada',
        tipo: 'compra',
        fecha_efectiva: factura.fecha_equivalente,
        cantidad_base: cantidad_base,
        costo_unitario_funcional: costo_base_funcional,
        actor: factura.user,
        request_key: request_key
      )
    rescue LedgerValorizado::Error, ItbisCompra::Error => error
      raise Error, error.message
    end

    # Anula una compra valorizada sin borrar sus fuentes. Las contrapartidas
    # física y valorizada se registran con referencia a sus movimientos originales.
    def self.anular!(factura:, fecha_efectiva:, request_key:)
      raise Error, 'Solo se pueden compensar facturas de compra.' unless factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
      raise Error, 'La factura de compra ya está anulada.' unless factura.estado == true
      tiene_faltantes = AsignacionRegularizacionFaltante.activas_para_facturas?([factura.id])
      reversa_faltantes = tiene_faltantes && PoliticaFaltantes::HABILITADA
      if factura.tiene_asiento_automatico_procesado? && !reversa_faltantes
        raise Error, 'La factura tiene un asiento automático procesado; requiere una reversa contable segura.'
      end
      raise Error, 'La factura tiene conduces relacionados; anule primero los conduces antes de compensar la compra.' if factura.tiene_conduces_relacionados?
      raise Error, 'La compra tiene pagos o recibos relacionados; su reversa todavía no está disponible.' if factura.metodos_de_pago.exists? || factura.detalle_recibos.exists? || factura.pago_factura_detalles.exists?
      raise Error, 'La compra tiene aplicaciones en notas; su reversa todavía no está disponible.' if factura.facturas_aplicadas.exists?
      if tiene_faltantes && !reversa_faltantes
        raise Error, 'La compra tiene faltantes regularizados pendientes de reversa exacta; no se puede anular hasta compensar sus movimientos físicos, WAC y contables.'
      end

      fecha = Date.parse(fecha_efectiva.to_s)
      PeriodoFiscal.with_open_period_for!(fecha)
      fecha_factura = factura.fecha_equivalente&.to_date
      raise Error, 'La factura no tiene una fecha efectiva válida para compensar la compra.' unless fecha_factura
      raise Error, 'La fecha efectiva de anulación no puede ser anterior a la factura.' if fecha < fecha_factura
      actor_id = get_current_user[:id]
      actor = User.find_by(id: actor_id)
      raise Error, 'El usuario autenticado no está disponible para registrar las reversas.' unless actor

      reversiones = if reversa_faltantes
        revertidas = ReversorFaltantesCompra.new.revertir!(factura: factura, fecha: fecha, actor: actor, request_key: request_key)
        ReversorCompraConFaltantes.new.revertir!(factura: factura, fecha: fecha, actor: actor, request_key: request_key)
        revertidas
      else
        []
      end
      originales_regularizacion = reversiones.map(&:reversa_de)
      # These pairs were verified under the ledger lock by ReversorFaltantesCompra.
      pares_nc = originales_regularizacion.flat_map { |fila| fila.reversiones_parciales.to_a }
      wac_nc = pares_nc.flat_map { |r| [r.asignacion_faltante_nota_credito.movimiento_wac_id, r.movimiento_wac_id] }
      fisicos_nc = pares_nc.flat_map { |r| [r.asignacion_faltante_nota_credito.movimiento_fisico_id, r.movimiento_fisico_id] }
      wac_neutros = originales_regularizacion.map(&:movimiento_wac_id) + reversiones.map(&:movimiento_wac_id) + wac_nc
      fisicos_neutros = originales_regularizacion.map(&:movimiento_fisico_id) + reversiones.map(&:movimiento_fisico_id) + fisicos_nc

      detalles = factura.detalle_facturas.includes(:articulo).order(:id).to_a
      raise Error, 'No se puede verificar una línea de compra porque el artículo relacionado ya no existe.' if detalles.any? { |detalle| detalle.articulo.nil? }
      raise Error, 'No se puede verificar la clasificación de uno de los artículos de compra.' if detalles.any? { |detalle| detalle.articulo.tipo_articulo.nil? }
      inventariables = detalles.select { |detalle| MovimientoFisico.inventariable?(detalle.articulo) }
      raise Error, 'La factura no tiene líneas de inventario valorizables.' if inventariables.empty?
      if inventariables.group_by(&:articulo_id).any? { |_articulo_id, lineas| lineas.length > 1 }
        raise Error, 'No se puede anular la compra automáticamente: hay más de una línea del mismo artículo y el ledger no permite verificar una única entrada por artículo.'
      end

      ledger_rows = MovimientoInventarioValorizado.where(origen_type: 'CabeceraFactura', origen_id: factura.id).where.not(id: wac_neutros).order(:id).to_a
      fisicos_factura = MovimientosInventario.where(origen_type: 'CabeceraFactura', origen_id: factura.id).where.not(id: fisicos_neutros).order(:id).to_a
      originales_valorizados = {}

      inventariables.each do |detalle|
        articulo_id = detalle.articulo_id
        valorizados = ledger_rows.select do |movimiento|
          movimiento.origen_detalle_type == 'DetalleFactura' && movimiento.origen_detalle_id == detalle.id &&
            movimiento.articulo_id == articulo_id && movimiento.tipo == 'compra' && movimiento.direccion == 'entrada' && movimiento.reversa_de_id.nil?
        end
        fisicos = fisicos_factura.select do |movimiento|
          movimiento.origen_detalle_type == 'DetalleFactura' && movimiento.origen_detalle_id == detalle.id &&
            movimiento.articulo_id == articulo_id && movimiento.evento == 'factura_entrada' && movimiento.reversa_de_id.nil?
        end

        unless valorizados.length == 1 && fisicos.length == 1
          raise Error, "No se puede anular la compra: la línea #{detalle.id} no tiene exactamente un movimiento físico y uno valorizado enlazados."
        end

        valorizado = valorizados.first
        fisico = fisicos.first
        cantidad = detalle.cantidad_en_unidades.to_d
        raise Error, "No se puede verificar la fecha efectiva del movimiento físico de la línea #{detalle.id}." if fisico.fecha_efectiva.blank?
        if fecha < valorizado.fecha_efectiva || fecha < fisico.fecha_efectiva.to_date
          raise Error, "La fecha efectiva de anulación es anterior al movimiento enlazado de la línea #{detalle.id}."
        end
        unless valorizado.cantidad_base.to_d == cantidad && fisico.cantidad_en_unidades.to_d == cantidad
          raise Error, "No se puede anular la compra: la cantidad de los movimientos enlazados a la línea #{detalle.id} no coincide."
        end
        unless OperadoresMovimiento.return_operador(fisico.accion) == '+'
          raise Error, "No se puede anular la compra: el movimiento físico de la línea #{detalle.id} no tiene dirección de entrada."
        end
        raise Error, "No se puede anular la compra: el movimiento valorizado de la línea #{detalle.id} ya tiene una reversa." if valorizado.reverso.present?
        raise Error, "No se puede anular la compra: el movimiento físico de la línea #{detalle.id} ya tiene una reversa." if fisico.reversa.present?

        ultimo_valorizado = MovimientoInventarioValorizado.where(articulo_id: articulo_id).where.not(id: wac_neutros).order(fecha_efectiva: :desc, id: :desc).first
        raise Error, "No se puede anular la compra: la línea #{detalle.id} ya no es el último movimiento valorizado del artículo." unless ultimo_valorizado&.id == valorizado.id

        movimientos_articulo = MovimientosInventario.where(articulo_id: articulo_id).where.not(id: [fisico.id] + fisicos_neutros)
        if movimientos_articulo.where(fecha_efectiva: nil).exists?
          raise Error, "No se puede verificar la secuencia física del artículo de la línea #{detalle.id}; hay movimientos sin fecha efectiva."
        end
        if movimientos_articulo.where(
          'fecha_efectiva > :fecha OR (fecha_efectiva::date = :fecha_dia AND id > :id)',
          fecha: fisico.fecha_efectiva,
          fecha_dia: fisico.fecha_efectiva.to_date,
          id: fisico.id
        ).exists?
          raise Error, "No se puede anular la compra: el artículo de la línea #{detalle.id} tiene movimientos físicos posteriores sin un flujo de reproceso seguro."
        end

        originales_valorizados[detalle.id] = valorizado
      end

      # No se permite ocultar filas vinculadas a la factura que no hayan entrado
      # en la verificación exacta por detalle.
      unless ledger_rows.length == inventariables.length && fisicos_factura.length == inventariables.length
        raise Error, 'No se puede anular la compra: existen movimientos adicionales o no verificables enlazados a la factura.'
      end

      inventariables.each do |detalle|
        res_fisico = DetalleFactura.anular_detalles(
          detalle, factura, destruir: false, idempotency_key: request_key, fecha_efectiva: fecha
        )
        raise Error, res_fisico.get_msgs.to_a.join(' ').presence || 'No se pudo crear la reversa física de inventario.' unless res_fisico.status_valid

        LedgerValorizado.revertir!(
          movimiento: originales_valorizados.fetch(detalle.id),
          fecha_efectiva: fecha,
          actor: actor,
          request_key: "compra-cancel:#{factura.id}:#{detalle.id}:#{request_key}",
          sufijo_neutro_reversa_ids: reversiones.map(&:movimiento_wac_id) + pares_nc.map(&:movimiento_wac_id)
        )
      end

      if reversa_faltantes
        factura.anular_desde_reversa_compra_faltante!(fecha: fecha)
      else
        factura.estado = false
        factura.save!
      end
      factura
    rescue ArgumentError, TypeError, Date::Error
      raise Error, 'La fecha efectiva de anulación no es válida.'
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, MovimientoFisico::Error,
      ReversorFaltantesCompra::Error, ReversorCompraConFaltantes::Error,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError, Contabilidad::AsientosAutomaticos::ErrorPersistencia => error
      raise Error, error.message
    end

    def self.decimal!(value, message)
      number = BigDecimal(value.to_s)
      raise Error, message unless number.finite?

      number
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, message
    end
  end
end
