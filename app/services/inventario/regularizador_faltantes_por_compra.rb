require 'bigdecimal'
require 'digest'

module Inventario
  class RegularizadorFaltantesPorCompra
    class Error < StandardError; end

    EVENTO_KEY = AsignacionRegularizacionFaltante::EVENTO_KEY
    EVENTO_FISICO = 'regularizacion_faltante'.freeze
    TIPO_WAC = 'regularizacion_faltante'.freeze

    # Requiere el bloqueo del ledger y del artículo antes de consultar.
    def exigir_sin_faltantes_pendientes!(articulo)
      return if faltantes_pendientes!(articulo).empty?

      raise Error, 'El artículo tiene faltantes pendientes; la recepción previa a factura no puede regularizarlos.'
    end

    def procesar_compra!(factura:, actor:)
      return [] unless factura.tipo.to_s.casecmp('compra').zero?

      detalles = factura.detalle_facturas.includes(:articulo).select { |d| d.articulo && MovimientoFisico.inventariable?(d.articulo) }
      detalles.flat_map do |detalle|
        next [] unless FaltanteInventarioValorizado.exists?(articulo_id: detalle.articulo_id, tipo: 'faltante')
        next [] if faltantes_pendientes!(detalle.articulo).empty?
        raise Error, 'Existen faltantes pendientes y su regularización está deshabilitada.' unless
          PoliticaFaltantes::HABILITADA && system_has_contabilidad == true

        fuentes = ::FuenteAsientoInventarioCompra.where(cabecera_factura_id: factura.id, detalle_factura_id: detalle.id).to_a
        raise Error, 'La compra con faltantes requiere una fuente contable de inventario única y conciliada.' unless fuentes.one?
        procesar!(fuente: fuentes.first, actor: actor)
      end
    end

    def procesar!(fuente:, actor:)
      unless AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA
        raise Error, 'La regularización de faltantes por compras permanece cerrada hasta completar NC y reversas.'
      end

      ejecutar_con_contexto(actor) do
        ActiveRecord::Base.transaction do
          Inventario::Ledger.lock!
          raise Error, 'La regularización requiere contabilidad activa.' unless system_has_contabilidad == true
          raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?

          fuente = ::FuenteAsientoInventarioCompra.lock.includes(
            :movimiento_inventario_valorizado, :cabecera_factura, :detalle_factura,
            :cuenta_contable_auxiliar, :cuenta_contable_control, :detalle_asiento_contable
          ).find_by(id: fuente&.id)
          validar_fuente!(fuente)
          factura = CabeceraFactura.lock.find(fuente.cabecera_factura_id)
          detalle = DetalleFactura.lock.includes(:articulo).find(fuente.detalle_factura_id)
          articulo = Articulo.lock.find(detalle.articulo_id)
          movimiento_compra = MovimientoInventarioValorizado.lock.find(fuente.movimiento_inventario_valorizado_id)
          fecha = fuente.fecha_efectiva.to_date
          PeriodoFiscal.with_open_period_for!(fecha)

          validar_recepcion_fisica!(fuente, factura, detalle, articulo, movimiento_compra)
          validar_saldos_conciliados!(articulo)

          existentes = AsignacionRegularizacionFaltante.where(
            fuente_asiento_inventario_compra_id: fuente.id, tipo: 'regularizacion'
          ).includes(:movimiento_fisico, :movimiento_wac).order(:id).lock.to_a
          next existentes if existentes.any?

          pendientes = faltantes_pendientes!(articulo)
          next [] if pendientes.empty?
          validar_orden_consistente!(pendientes)

          cantidad_ya_consumida = asignaciones_netas_de_compra!(movimiento_compra)
          cantidad_disponible = movimiento_compra.cantidad_base.to_d - cantidad_ya_consumida
          raise Error, 'La recepción ya fue consumida por otras regularizaciones.' if cantidad_disponible.negative?
          next [] unless cantidad_disponible.positive?

          plantilla = plantilla_vigente!(fecha)
          asignaciones = []
          pendientes = ordenar_faltantes(pendientes)

          pendientes.each do |faltante|
            break unless cantidad_disponible.positive?
            validar_snapshot_faltante!(faltante, fecha)
            cantidad_pendiente = cantidad_pendiente_faltante!(faltante)
            next unless cantidad_pendiente.positive?

            cantidad = [cantidad_pendiente, cantidad_disponible].min
            unless cantidad <= (articulo.existencia || 0).to_d && cantidad <= SaldoInventarioValorizado.lock.find_by!(articulo_id: articulo.id).cantidad_base.to_d
              raise Error, 'La cantidad disponible no está respaldada simultáneamente por saldo físico y WAC.'
            end
            asignaciones << procesar_tramo!(
              fuente: fuente, factura: factura, detalle: detalle, articulo: articulo,
              movimiento_compra: movimiento_compra, faltante: faltante, plantilla: plantilla,
              cantidad: cantidad, fecha: fecha, actor: actor
            )
            cantidad_disponible -= cantidad
          end

          asignaciones
        end
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, UltimoCosto::Error,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia,
      ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
      raise Error, error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def validar_fuente!(fuente)
      raise Error, 'La fuente de compra no está persistida.' unless fuente&.persisted?
      raise Error, 'La fuente de compra no conserva un posting de inventario válido.' unless fuente.valid?
      raise Error, 'La compra fuente ya fue anulada o no está activa.' unless fuente.cabecera_factura&.estado == true
      raise Error, 'La compra tiene notas aplicadas; el flujo de regularización y reversa de notas todavía no está disponible.' if
        fuente.cabecera_factura.facturas_aplicadas.exists?
      raise Error, 'La entrada WAC fuente ya fue revertida.' unless fuente.movimiento_inventario_valorizado&.reverso.blank?
      validar_par_cuenta!(fuente.cuenta_contable_auxiliar, fuente.cuenta_contable_control, grupo: 1, nombre: 'inventario')
    end

    def validar_recepcion_fisica!(fuente, factura, detalle, articulo, compra_wac)
      unless factura.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase && detalle.cabecera_factura_id == factura.id &&
          detalle.articulo_id == articulo.id && MovimientoFisico.inventariable?(articulo) && compra_wac.tipo == 'compra' &&
          compra_wac.direccion == 'entrada' && compra_wac.articulo_id == articulo.id && compra_wac.origen_id == factura.id &&
          compra_wac.origen_detalle_id == detalle.id && compra_wac.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d &&
          compra_wac.id == fuente.movimiento_inventario_valorizado_id && compra_wac.valor_funcional.to_d == fuente.valor_wac_snapshot.to_d &&
          compra_wac.fecha_efectiva.to_date == fuente.fecha_efectiva.to_date
        raise Error, 'La entrada WAC no corresponde exactamente a la línea inventariable de la compra fuente.'
      end

      fisicos = MovimientosInventario.where(
        origen_type: 'CabeceraFactura', origen_id: factura.id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
        articulo_id: articulo.id, evento: 'factura_entrada', reversa_de_id: nil
      ).order(:id).lock.to_a
      unless fisicos.one? && OperadoresMovimiento.return_operador(fisicos.first.accion) == '+' &&
          fisicos.first.cantidad_en_unidades.to_d == compra_wac.cantidad_base.to_d &&
          fisicos.first.fecha_efectiva.to_date == compra_wac.fecha_efectiva.to_date && fisicos.first.reversa.blank?
        raise Error, 'La recepción debe conservar una única entrada física exacta y activa para la línea de compra.'
      end
      movimientos_wac = MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraFactura', origen_id: factura.id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.id,
        articulo_id: articulo.id, tipo: 'compra', direccion: 'entrada', reversa_de_id: nil
      ).order(:id).lock.to_a
      unless movimientos_wac.one? && movimientos_wac.first.id == compra_wac.id
        raise Error, 'La línea de compra tiene más de una entrada WAC o la fuente no es única.'
      end
    end

    def validar_saldos_conciliados!(articulo)
      cantidad_fisica = (articulo.existencia || 0).to_d
      saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: articulo.id)
      raise Error, 'No existe un saldo WAC para el artículo recibido.' unless saldo
      cantidad_wac = saldo.cantidad_base.to_d
      valor_wac = saldo.valor_funcional.to_d
      promedio = saldo.costo_promedio_funcional.to_d
      unless cantidad_fisica == cantidad_wac &&
          ((cantidad_wac.zero? && valor_wac.zero? && promedio.zero?) ||
           (cantidad_wac.positive? && valor_wac.positive? && promedio.positive?))
        raise Error, 'Los saldos físico y WAC del artículo no están conciliados; la regularización se bloqueó.'
      end
    end

    def faltantes_pendientes!(articulo)
      faltantes = FaltanteInventarioValorizado.where(articulo_id: articulo.id, tipo: 'faltante')
        .order(:fecha_efectiva, :id).lock.to_a
      faltantes.select do |faltante|
        cantidad_pendiente_faltante!(faltante).positive?
      end
    end

    def cantidad_pendiente_faltante!(faltante)
      raise Error, 'La reversa directa del faltante requiere revisión antes de regularizar la compra.' if faltante.reversas.exists?

      asignaciones = faltante.asignaciones_regularizacion.includes(:reversa).lock.to_a
      cantidad_asignada = asignaciones.sum do |fila|
        raise Error, 'La regularización histórica no es verificable.' unless fila.send(:reversa_completa_verificada?) ||
          (fila.tipo == 'regularizacion' && fila.send(:posting_contable_propio_verificado?))
        fila.tipo == 'reversa' ? -fila.cantidad_base.to_d : fila.cantidad_base.to_d
      end
      nc_rows = faltante.asignaciones_nota_credito.where(tipo: 'asignacion', segmento: 'pendiente_no_entregado').order(:id).lock.to_a
      cantidad_nc_acreditada = nc_rows.sum do |fila|
        raise Error, 'Una asignación NC pendiente de entrega no está sellada o no conserva su identidad exacta.' unless
          fila.estado == 'sellada' && fila.valid?
        neta = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
        raise Error, 'Una asignación de NC al faltante está pendiente o es inconsistente; no se puede regularizar la compra.' if neta.nil?

        neta
      end
      pendiente = faltante.cantidad_faltante_base.to_d - cantidad_asignada - cantidad_nc_acreditada
      raise Error, 'El faltante presenta cantidades históricas incompatibles.' if pendiente.negative?
      pendiente
    end

    def validar_orden_consistente!(pendientes)
      ordenes = pendientes.map(&:orden_regularizacion_snapshot).uniq
      unless ordenes.one? && ConfiguracionInventarioCosteo::ORDEN_REGULARIZACION_FALTANTES.include?(ordenes.first)
        raise Error, 'Los faltantes pendientes tienen órdenes FIFO/LIFO distintas o inválidas; no se puede asignar una compra con una prioridad ambigua.'
      end
    end

    def ordenar_faltantes(pendientes)
      return pendientes.sort_by { |faltante| [faltante.fecha_efectiva, faltante.id] } if pendientes.first.orden_regularizacion_snapshot == 'mas_antiguo_primero'

      pendientes.sort_by { |faltante| [faltante.fecha_efectiva, faltante.id] }.reverse
    end

    def asignaciones_netas_de_compra!(movimiento_compra)
      filas = AsignacionRegularizacionFaltante.where(movimiento_compra_valorizado_id: movimiento_compra.id).lock.to_a
      raise Error, 'La recepción tiene asignaciones reversadas y no puede reutilizarse.' if filas.any? { |fila| fila.tipo == 'reversa' }

      filas.sum { |fila| fila.tipo == 'regularizacion' ? fila.cantidad_base.to_d : 0.to_d }
    end

    def validar_snapshot_faltante!(faltante, fecha_compra)
      raise Error, "El faltante ##{faltante.id} no tiene un snapshot de COGS utilizable; no se puede usar una cuenta vigente distinta." unless
        faltante.contabilidad_habilitada_snapshot == true && faltante.cuenta_contable_costo_ventas_id.present? &&
        faltante.cuenta_contable_costo_ventas_control_id.present? && faltante.configuracion_entidad_cuenta_key_snapshot == 'costo_ventas'

      raise Error, "La compra no puede regularizar el faltante ##{faltante.id} con fecha anterior a la venta." if
        fecha_compra < faltante.fecha_efectiva.to_date
      unless faltante.valid?
        raise Error, "El faltante ##{faltante.id} no conserva una identidad o snapshot verificable: #{faltante.errors.full_messages.to_sentence}"
      end
      factura_venta = CabeceraFactura.find_by(id: faltante.origen_id) if faltante.origen_type == 'CabeceraFactura'
      detalle_venta = DetalleFactura.find_by(id: faltante.origen_detalle_id) if faltante.origen_detalle_type == 'DetalleFactura'
      unless factura_venta&.estado == true && factura_venta.tipo.to_s.downcase == 'venta' && !factura_venta.is_nota? &&
          factura_venta.pre_factura.blank? && detalle_venta&.cabecera_factura_id == factura_venta.id &&
          detalle_venta.articulo_id == faltante.articulo_id
        raise Error, "El faltante ##{faltante.id} no conserva una venta y línea de origen verificables."
      end
      validar_notas_venta!(factura_venta, detalle_venta, faltante)

      validar_par_cuenta!(faltante.cuenta_contable_costo_ventas, faltante.cuenta_contable_costo_ventas_control,
        grupo: 5, nombre: 'COGS histórico')
    end

    def validar_notas_venta!(factura, detalle, faltante)
      factura.facturas_aplicadas.includes(:nota, :detalles_facturas_notas).each do |aplicacion|
        nota = aplicacion.nota
        aplicacion.detalles_facturas_notas.select { |d| d.detalle_factura_id == detalle.id }.each do |linea|
          filas = faltante.asignaciones_nota_credito.where(nota_id: nota.id, detalle_factura_nota_id: linea.id, tipo: 'asignacion').lock.to_a
          cantidades = filas.map { |fila| ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila) }
          esperado = nota.estado? ? linea.cantidad_en_unidades.to_d : 0.to_d
          unless [TiposNotasId.credito].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i) &&
              cantidades.none?(&:nil?) && cantidades.sum == esperado
            raise Error, 'La venta tiene notas sin asignaciones de faltantes conciliadas.'
          end
        end
      end
    end

    def plantilla_vigente!(fecha)
      plantillas = PlantillaAsientoAutomatico.vigente(EVENTO_KEY, fecha).limit(2).lock.to_a
      raise Error, 'Debe existir exactamente una plantilla regularizacion_faltante_compra publicada y vigente.' unless plantillas.one?

      plantillas.first.validar_completa!
      plantillas.first
    end

    def procesar_tramo!(fuente:, factura:, detalle:, articulo:, movimiento_compra:, faltante:, plantilla:, cantidad:, fecha:, actor:)
      cantidad = BigDecimal(cantidad.to_s).round(12, BigDecimal::ROUND_HALF_UP)
      raise Error, 'La cantidad del tramo de regularización debe ser positiva.' unless cantidad.positive?
      base_key = "regularizacion-faltante-compra:#{fuente.id}:#{faltante.id}"
      fingerprint = Digest::SHA256.hexdigest([
        fuente.id, faltante.id, movimiento_compra.id, cantidad.to_s('F'), fecha.iso8601,
        plantilla.id, plantilla.version, faltante.cuenta_contable_costo_ventas_id,
        fuente.cuenta_contable_auxiliar_id, fuente.configuracion_costeo_revision_snapshot
      ].join(':'))
      if (existente = AsignacionRegularizacionFaltante.lock.find_by(request_key: base_key))
        Inventario::Idempotency.resolve!(existente, fingerprint)
        return existente
      end

      respuesta_fisica = MovimientoFisico.aplicar(
        movimiento: {
          'articulo_id' => articulo.id, 'cantidad' => cantidad, 'cantidad_en_unidades' => cantidad,
          'medida' => articulo.medida || 'Unidad',
          'motivo' => "Regularización de faltante de inventario desde compra ##{factura.id}, línea ##{detalle.id}"
        },
        operador: '-', fecha_movimiento: fecha, accion: 'movimiento', padre: nil,
        origen: factura, detalle_origen: detalle, evento: EVENTO_FISICO,
        request_key: "#{base_key}:fisico", request_fingerprint: Digest::SHA256.hexdigest("#{fingerprint}:fisico")
      )
      raise Error, respuesta_fisica.get_msgs.to_a.join(' ').presence || 'No se pudo registrar la salida física del tramo.' unless respuesta_fisica.status_valid
      movimiento_fisico = respuesta_fisica.get_data

      movimiento_wac = LedgerValorizado.registrar!(
        articulo: articulo, origen: factura, origen_detalle: detalle, direccion: 'salida',
        tipo: TIPO_WAC, fecha_efectiva: fecha, cantidad_base: cantidad, actor: actor,
        request_key: "#{base_key}:wac"
      ).movimiento
      valor_gl = movimiento_wac.valor_funcional.to_d.round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El valor WAC del tramo redondea a cero a seis decimales.' unless valor_gl.positive?

      contexto = {
        faltante_inventario_valorizado: faltante,
        fuente_asiento_inventario_compra: fuente
      }
      propuesta = Contabilidad::AsientosAutomaticos::Generador.new.proponer(
        plantilla: plantilla, fecha: fecha, evento_key: EVENTO_KEY,
        origen_type: 'MovimientoInventarioValorizado', origen_id: movimiento_wac.id,
        revision: 1, importes: { valor_funcional: valor_gl }, contexto: contexto,
        conversion_factor: BigDecimal('1')
      )
      asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(
        propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Regularización de faltante ##{faltante.id} desde compra ##{factura.id}, línea ##{detalle.id}"
      )
      posting = ContabilizacionAutomatica.find_by!(
        evento_key: EVENTO_KEY, origen_type: 'MovimientoInventarioValorizado', origen_id: movimiento_wac.id,
        revision: 1, estado: 'procesada'
      )

      asignacion = AsignacionRegularizacionFaltante.create!(
        faltante_inventario_valorizado: faltante,
        movimiento_compra_valorizado: movimiento_compra,
        fuente_asiento_inventario_compra: fuente,
        movimiento_fisico: movimiento_fisico,
        movimiento_wac: movimiento_wac,
        user: actor,
        cuenta_contable_inventario: fuente.cuenta_contable_auxiliar,
        cuenta_contable_costo_ventas: faltante.cuenta_contable_costo_ventas,
        contabilizacion_automatica: posting,
        cabeza_asiento_contable: asiento,
        fecha_efectiva: fecha,
        tipo: 'regularizacion',
        cantidad_base: cantidad,
        costo_unitario_funcional_snapshot: movimiento_wac.costo_unitario_funcional,
        valor_wac_snapshot: movimiento_wac.valor_funcional,
        valor_funcional_contable_snapshot: valor_gl,
        contabilidad_habilitada_snapshot: true,
        request_key: base_key,
        request_fingerprint: fingerprint
      )
      UltimoCosto.regularizar!(asignacion: asignacion, actor: actor) if
        faltante.politica_snapshot == 'permitir_con_ultimo_costo'
      asignacion
    end

    def validar_par_cuenta!(cuenta, control, grupo:, nombre:)
      unless cuenta&.estado && cuenta.is_control == false && control&.estado && control.is_control == true &&
          cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta_id == control.grupo_cuenta_id &&
          cuenta.grupo_cuenta&.grupo.to_i == grupo && control.grupo_cuenta&.grupo.to_i == grupo
        raise Error, "La cuenta histórica de #{nombre} o su control ya no está activa o no pertenece al grupo #{grupo}."
      end
    end

    def ejecutar_con_contexto(actor)
      usuario_previo = Thread.current[:current_user]
      token_previo = Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY]
      if usuario_previo.present? && usuario_previo['id'].to_s != actor&.id.to_s
        raise Error, 'El usuario del contexto actual no coincide con el actor de la regularización.'
      end
      Thread.current[:current_user] = actor.attributes if usuario_previo.blank? && actor&.persisted?
      Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] = true
      yield
    ensure
      Thread.current[:current_user] = usuario_previo
      Thread.current[AsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] = token_previo
    end
  end
end
