require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    # Invoice M:N postings are wired here. New al_facturar dispatches remain
    # unreachable while the global creation/configuration gate is closed; NC
    # and their reversals remain a separate, required phase before that gate opens.
    class ReclasificacionConduceFacturado
      EVENTO_KEY = 'factura_venta_costo_conduce_independiente'.freeze
      EVENTO_DIRECTO_KEY = 'factura_venta_costo_conduce_independiente_directo'.freeze
      EVENTO_DESPACHO_KEY = 'conduce_independiente_costo_diferido'.freeze
      ESCALA = 6

      def self.snapshot_para!(detalle_conduce:, cantidad_base:, fecha_factura:)
        new.snapshot_para!(detalle_conduce: detalle_conduce, cantidad_base: cantidad_base, fecha_factura: fecha_factura)
      end

      def snapshot_para!(detalle_conduce:, cantidad_base:, fecha_factura:)
        raise ReglaIncompletaError, ['La preparación del snapshot requiere una transacción abierta.'] unless ActiveRecord::Base.connection.transaction_open?
        Inventario::Ledger.lock!
        detalle = DetalleConduce.lock.find_by(id: detalle_conduce&.id)
        cantidad = decimal!(cantidad_base, 'cantidad asignada')
        fecha = fecha_factura&.to_date
        self.class.validar_gate_al_facturar!(detalle)
        unless detalle&.persisted? && detalle.detalle_factura_id.nil? && detalle.cogs_conduce_independiente_snapshot == 'al_facturar' && cantidad.positive? && fecha
          raise ReglaIncompletaError, ['Solo se pueden preparar snapshots para un despacho independiente al_facturar con cantidad y fecha válidas.']
        end
        raise ReglaIncompletaError, ['La factura no puede ser anterior al despacho.'] if fecha < detalle.cabecera_conduce.fecha_equivalente.to_date
        PeriodoFiscal.with_open_period_for!(fecha)
        wac = wac_historico!(detalle)
        return snapshot_sin_contabilidad!(detalle, cantidad, wac) if detalle.contabilidad_habilitada_snapshot == false && system_has_contabilidad == false
        return snapshot_directo!(detalle, cantidad, fecha, wac) if detalle.contabilidad_habilitada_snapshot == false && system_has_contabilidad == true
        unless detalle.contabilidad_habilitada_snapshot == true
          raise ReglaIncompletaError, ['El snapshot contable del despacho o la configuración actual no permiten determinar el tratamiento directo/diferido.']
        end
        valor_diferido = valor_diferido_historico!(detalle, wac)
        cantidad_previa, importe_previo, wac_previo = AsignacionConduceFactura.joins(detalle_factura: :cabecera_factura)
          .where(detalle_conduce_id: detalle.id)
          .where("cabecera_facturas.estado = TRUE OR cabecera_facturas.id IN (SELECT cabecera_factura_id FROM reconocimientos_ventas_electronicas WHERE estado = 'pendiente')")
          .order('asignaciones_conduces_facturas.id').lock('FOR UPDATE OF asignaciones_conduces_facturas')
          .pluck(:modo_cogs, :cantidad_base, :valor_funcional_reclasificacion, :valor_wac_asignado, :cuenta_contable_transitoria_id,
            :cuenta_contable_contrapartida_id, :cuenta_contable_costo_ventas_id, :cuenta_contable_inventario_id)
          .each_with_object([BigDecimal('0'), BigDecimal('0'), BigDecimal('0')]) do |(mode, q, value, wac_value, transitoria_id, contra_id, costo_id, inventory_id), totals|
            unless mode == 'al_facturar_diferido' && !value.nil? && !wac_value.nil? && !transitoria_id.nil? &&
                contra_id.to_s == transitoria_id.to_s && !costo_id.nil? && inventory_id.present? && inventory_id.to_s != transitoria_id.to_s
              raise ReglaIncompletaError, ['El despacho contiene una asignación previa sin snapshot diferido completo o con otro modo.']
            end
            totals[0] += decimal!(q, 'cantidad asignada previa')
            totals[1] += decimal!(value, 'valor asignado previo')
            totals[2] += decimal!(wac_value, 'WAC asignado previo')
          end
        cantidad_total = decimal!(detalle.cantidad_en_unidades, 'cantidad del despacho')
        raise ReglaIncompletaError, ['La cantidad total asignada excedería el despacho.'] if cantidad_previa + cantidad > cantidad_total

        transit = cuenta_transitoria_historica!(detalle)
        costo = cuenta_costo_configurada!(detalle.articulo, fecha)
        objetivo_acumulado = if cantidad_previa + cantidad == cantidad_total
          valor_diferido
        else
          (valor_diferido * (cantidad_previa + cantidad) / cantidad_total).round(ESCALA, BigDecimal::ROUND_HALF_UP)
        end
        importe = objetivo_acumulado - importe_previo
        raise ReglaIncompletaError, ['El tramo de reclasificación redondea a cero o excede el débito diferido histórico.'] unless
          importe == importe.round(ESCALA, BigDecimal::ROUND_HALF_UP) && importe.positive? && importe <= valor_diferido
        valor_wac = decimal!(wac.valor_funcional, 'valor WAC')
        objetivo_wac = cantidad_previa + cantidad == cantidad_total ? valor_wac :
          (valor_wac * (cantidad_previa + cantidad) / cantidad_total).round(8, BigDecimal::ROUND_HALF_UP)
        wac_asignado = objetivo_wac - wac_previo
        raise ReglaIncompletaError, ['El tramo WAC debe conservar un importe positivo de hasta ocho decimales.'] unless
          wac_asignado.positive? && wac_asignado == wac_asignado.round(8, BigDecimal::ROUND_HALF_UP)

        {
          modo_cogs: 'al_facturar_diferido',
          valor_wac_asignado: wac_asignado,
          valor_funcional_reclasificacion: importe,
          cuenta_contable_contrapartida_id: transit.id,
          cuenta_contable_transitoria_id: transit.id,
          cuenta_contable_inventario_id: cuenta_inventario_historica!(detalle).id,
          cuenta_contable_costo_ventas_id: costo.id
        }
      end

      def self.procesar_asignaciones_factura!(factura:, actor:)
        raise ReglaIncompletaError, ['La factura y el usuario deben estar guardados.'] unless factura&.persisted? && actor&.persisted?
        rows = AsignacionConduceFactura.joins(:detalle_factura)
          .where(detalle_facturas: { cabecera_factura_id: factura.id }).order(:id).lock.to_a
        rows.each { |row| validar_gate_al_facturar!(row.detalle_conduce, modo_cogs: row.modo_cogs) }
        rows.group_by(&:detalle_factura_id).each do |detalle_id, asignaciones|
          detalle = asignaciones.first.detalle_factura
          cantidad_asignada = asignaciones.sum { |row| AsignacionConduceFactura.decimal!(row.cantidad_base, 'cantidad asignada') }
          unless cantidad_asignada == AsignacionConduceFactura.decimal!(detalle.cantidad_en_unidades, 'cantidad facturada')
            raise ReglaIncompletaError, ["Las asignaciones del detalle de factura ##{detalle_id} deben cubrir exactamente su cantidad base."]
          end
        end
        messages = []
        rows.each do |row|
          case row.modo_cogs
          when 'al_facturar_diferido'
            asiento = new.procesar!(asignacion: row, actor: actor)
            messages << "Asiento automático ##{asiento.id} creado para reclasificar el despacho ##{row.detalle_conduce_id}."
          when 'al_facturar_directo'
            asiento = new.procesar_directo!(asignacion: row, actor: actor)
            messages << "Asiento automático ##{asiento.id} creado para reconocer el costo del despacho ##{row.detalle_conduce_id}."
          when 'sin_contabilidad', 'al_conducir'
            next
          else
            raise ReglaIncompletaError, ['La asignación conserva un modo contable desconocido o legacy.']
          end
        end
        messages
      end

      def procesar_directo!(asignacion:, actor:)
        raise ReglaIncompletaError, ['La contabilización directa requiere una transacción abierta.'] unless ActiveRecord::Base.connection.transaction_open?
        Inventario::Ledger.lock!
        asignacion = AsignacionConduceFactura.includes(detalle_factura: [:articulo, :cabecera_factura], detalle_conduce: :cabecera_conduce).lock.find_by(id: asignacion&.id)
        self.class.validar_gate_al_facturar!(asignacion&.detalle_conduce, modo_cogs: asignacion&.modo_cogs)
        validar_asignacion_directa!(asignacion, actor)
        factura = asignacion.detalle_factura.cabecera_factura
        fecha = factura.fecha_equivalente.to_date
        PeriodoFiscal.with_open_period_for!(fecha)
        raise ReglaIncompletaError, ['La asignación ya tiene COGS directo registrado.'] if ContabilizacionAutomatica.exists?(
          evento_key: EVENTO_DIRECTO_KEY, origen_type: 'AsignacionConduceFactura', origen_id: asignacion.id, revision: 1
        )

        plantilla = plantilla_vigente!(EVENTO_DIRECTO_KEY, fecha)
        propuesta = Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: EVENTO_DIRECTO_KEY,
          origen_type: 'AsignacionConduceFactura', origen_id: asignacion.id, revision: 1,
          importes: { valor_funcional: asignacion.valor_funcional_reclasificacion },
          contexto: { entidad: asignacion.detalle_factura.articulo, tercero: factura.cliente, asignacion_conduce_factura: asignacion },
          conversion_factor: BigDecimal('1')
        )
        validar_cuentas_directas_propuesta!(propuesta, asignacion)
        Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reconocimiento directo del costo del despacho ##{asignacion.detalle_conduce_id} en factura ##{factura.id}"
        )
      rescue PeriodoFiscal::PeriodoCerradoError, Inventario::Ledger::Error, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end

      def procesar!(asignacion:, actor:)
        raise ReglaIncompletaError, ['La reclasificación requiere una transacción abierta con lock del ledger.'] unless ActiveRecord::Base.connection.transaction_open?
        Inventario::Ledger.lock!
        asignacion = AsignacionConduceFactura.includes(detalle_factura: [:articulo, :cabecera_factura], detalle_conduce: :cabecera_conduce).lock.find_by(id: asignacion&.id)
        self.class.validar_gate_al_facturar!(asignacion&.detalle_conduce, modo_cogs: asignacion&.modo_cogs)
        if asignacion&.detalle_conduce&.cogs_conduce_independiente_snapshot == 'al_facturar' &&
            asignacion.detalle_conduce.contabilidad_habilitada_snapshot == false
          return nil
        end
        validar_asignacion!(asignacion, actor)
        factura = asignacion.detalle_factura.cabecera_factura
        fecha = factura.fecha_equivalente.to_date
        PeriodoFiscal.with_open_period_for!(fecha)
        raise ReglaIncompletaError, ['La asignación ya tiene una reclasificación registrada.'] if ContabilizacionAutomatica.exists?(
          evento_key: EVENTO_KEY, origen_type: 'AsignacionConduceFactura', origen_id: asignacion.id, revision: 1
        )

        plantilla = plantilla_vigente!(EVENTO_KEY, fecha)
        propuesta = Generador.new.proponer(
          plantilla: plantilla, fecha: fecha, evento_key: EVENTO_KEY,
          origen_type: 'AsignacionConduceFactura', origen_id: asignacion.id, revision: 1,
          importes: { valor_funcional: asignacion.valor_funcional_reclasificacion },
          contexto: { entidad: asignacion.detalle_factura.articulo, tercero: factura.cliente, asignacion_conduce_factura: asignacion },
          conversion_factor: BigDecimal('1')
        )
        validar_cuentas_propuesta!(propuesta, asignacion)
        Persistidor.new.procesar(
          propuesta: propuesta, usuario_creador_id: actor.id,
          comentario: "Reclasificación del despacho ##{asignacion.detalle_conduce_id} a factura ##{factura.id}"
        )
      rescue PeriodoFiscal::PeriodoCerradoError, Inventario::Ledger::Error, ErrorPersistencia, ActiveRecord::RecordInvalid => error
        raise ReglaIncompletaError, [error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message]
      end

      private

      def self.validar_gate_al_facturar!(detalle, modo_cogs: nil)
        policy = detalle&.cogs_conduce_independiente_snapshot
        unless Inventario::ConducesIndependientesDisponibles.politica_cogs_habilitada?(detalle)
          raise ReglaIncompletaError, ['La asignación no conserva una política y snapshot de despacho verificables.']
        end
        usa_al_facturar = policy == 'al_facturar' || modo_cogs.to_s.start_with?('al_facturar')
        if modo_cogs.to_s.start_with?('al_facturar') && policy != 'al_facturar'
          raise ReglaIncompletaError, ['El modo de asignación al_facturar no coincide con el snapshot del despacho.']
        end
        return true unless usa_al_facturar
        return true if ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?

        raise ReglaIncompletaError, ['El posting al_facturar permanece bloqueado hasta completar y habilitar el ciclo de factura, nota de crédito y reversas.']
      end

      def snapshot_sin_contabilidad!(detalle, cantidad, wac)
        cantidad_total = decimal!(detalle.cantidad_en_unidades, 'cantidad del despacho')
        previos = AsignacionConduceFactura.where(detalle_conduce_id: detalle.id).order(:id).lock.to_a
        unless previos.all? { |row| %w[sin_contabilidad al_facturar_directo].include?(row.modo_cogs) && row.valor_wac_asignado.present? }
          raise ReglaIncompletaError, ['El despacho contiene una asignación previa sin snapshot compatible con el modo sin_contabilidad.'] if previos.any?
        end
        cantidad_previa = previos.sum { |row| row.cantidad_base.to_d }
        raise ReglaIncompletaError, ['La cantidad asignada excedería el despacho.'] if cantidad_previa + cantidad > cantidad_total
        wac_previo = previos.sum { |row| row.valor_wac_asignado.to_d }
        objetivo_wac = cantidad_previa + cantidad == cantidad_total ? wac.valor_funcional.to_d :
          (wac.valor_funcional.to_d * (cantidad_previa + cantidad) / cantidad_total).round(8, BigDecimal::ROUND_HALF_UP)
        wac_asignado = objetivo_wac - wac_previo
        raise ReglaIncompletaError, ['El tramo WAC debe ser positivo y conservar ocho decimales.'] unless
          wac_asignado.positive? && wac_asignado == wac_asignado.round(8, BigDecimal::ROUND_HALF_UP)

        {
          modo_cogs: 'sin_contabilidad', valor_wac_asignado: wac_asignado,
          valor_funcional_reclasificacion: BigDecimal('0'), cuenta_contable_contrapartida_id: nil,
          cuenta_contable_inventario_id: nil, cuenta_contable_transitoria_id: nil,
          cuenta_contable_costo_ventas_id: nil
        }
      end

      def snapshot_directo!(detalle, cantidad, fecha, wac)
        cantidad_total = decimal!(detalle.cantidad_en_unidades, 'cantidad del despacho')
        previos = AsignacionConduceFactura.where(detalle_conduce_id: detalle.id).order(:id).lock.to_a
        previos_validos = previos.all? do |row|
          %w[sin_contabilidad al_facturar_directo].include?(row.modo_cogs) && row.valor_wac_asignado.present? &&
            (row.modo_cogs == 'sin_contabilidad' ? row.valor_funcional_reclasificacion.to_d.zero? :
              row.valor_funcional_reclasificacion&.positive? && row.cuenta_contable_inventario_id.present? &&
                row.cuenta_contable_inventario_id == row.cuenta_contable_contrapartida_id && row.cuenta_contable_costo_ventas_id.present?)
        end
        unless previos_validos
          raise ReglaIncompletaError, ['El despacho contiene una asignación previa sin snapshot compatible con el modo directo.'] if previos.any?
        end
        cantidad_previa = previos.sum { |row| row.cantidad_base.to_d }
        raise ReglaIncompletaError, ['La cantidad asignada excedería el despacho.'] if cantidad_previa + cantidad > cantidad_total
        wac_previo = previos.sum { |row| row.valor_wac_asignado.to_d }
        objetivo_wac = cantidad_previa + cantidad == cantidad_total ? wac.valor_funcional.to_d :
          (wac.valor_funcional.to_d * (cantidad_previa + cantidad) / cantidad_total).round(8, BigDecimal::ROUND_HALF_UP)
        wac_asignado = objetivo_wac - wac_previo
        directos_previos = previos.select { |row| row.modo_cogs == 'al_facturar_directo' }
        cantidad_directa_previa = directos_previos.sum { |row| row.cantidad_base.to_d }
        importe_previo = directos_previos.sum { |row| row.valor_funcional_reclasificacion.to_d }
        cantidad_directa_objetivo = cantidad_directa_previa + cantidad
        importe_total = wac.valor_funcional.to_d.round(ESCALA, BigDecimal::ROUND_HALF_UP)
        objetivo_gl = cantidad_directa_objetivo == cantidad_total ? importe_total :
          (importe_total * cantidad_directa_objetivo / cantidad_total).round(ESCALA, BigDecimal::ROUND_HALF_UP)
        importe_gl = objetivo_gl - importe_previo
        unless wac_asignado.positive? && wac_asignado == wac_asignado.round(8, BigDecimal::ROUND_HALF_UP) &&
            importe_gl.positive? && importe_gl == importe_gl.round(ESCALA, BigDecimal::ROUND_HALF_UP)
          raise ReglaIncompletaError, ['El tramo directo debe tener WAC positivo a ocho decimales e importe GL positivo a seis decimales.']
        end
        inventory, cogs = cuentas_directas_configuradas!(detalle.articulo, fecha)
        {
          modo_cogs: 'al_facturar_directo', valor_wac_asignado: wac_asignado,
          valor_funcional_reclasificacion: importe_gl,
          cuenta_contable_contrapartida_id: inventory.id,
          cuenta_contable_inventario_id: inventory.id,
          cuenta_contable_transitoria_id: nil,
          cuenta_contable_costo_ventas_id: cogs.id
        }
      end

      def cuentas_directas_configuradas!(articulo, fecha)
        plantilla = plantilla_vigente!(EVENTO_DIRECTO_KEY, fecha)
        linea_inventario = plantilla.lineas_plantillas_asientos_automaticos.find do |linea|
          linea.rol_contable_semantico(EVENTO_DIRECTO_KEY) == 'inventario'
        end
        linea_cogs = plantilla.lineas_plantillas_asientos_automaticos.find do |linea|
          linea.rol_contable_semantico(EVENTO_DIRECTO_KEY) == 'costo_ventas'
        end
        raise ReglaIncompletaError, ['La plantilla de reconocimiento directo debe tener roles de inventario y costo de ventas.'] unless linea_inventario && linea_cogs
        resolver = CuentaResolver.new
        inventory = resolver.resolver(linea_inventario, { entidad: articulo })[:cuenta]
        cogs = resolver.resolver(linea_cogs, { entidad: articulo })[:cuenta]
        unless inventory.estado? && inventory.is_control == false && inventory.grupo_cuenta&.grupo.to_s == '1' &&
            cogs.estado? && cogs.is_control == false && cogs.grupo_cuenta&.grupo.to_s == '5'
          raise ReglaIncompletaError, ['La plantilla directa debe resolver inventario auxiliar activo de grupo 1 y COGS auxiliar activo de grupo 5.']
        end
        [inventory, cogs]
      end

      def validar_asignacion_directa!(asignacion, actor)
        invoice = asignacion&.detalle_factura&.cabecera_factura
        dispatch = asignacion&.detalle_conduce
        raise ReglaIncompletaError, ['Se requiere usuario y asignación persistidos.'] unless actor&.persisted? && asignacion&.persisted?
        unless dispatch&.cogs_conduce_independiente_snapshot == 'al_facturar' && dispatch.contabilidad_habilitada_snapshot == false &&
            asignacion.modo_cogs == 'al_facturar_directo'
          raise ReglaIncompletaError, ['El COGS directo requiere una asignación al_facturar con snapshot contable false.']
        end
        validar_factura_normal_credito!(invoice)
        raise ReglaIncompletaError, ['El despacho y la línea facturada no coinciden en cliente, artículo, unidad y fuente.'] unless
          Inventario::ConducesIndependientesDisponibles.identidad_coincide?(detalle_factura: asignacion.detalle_factura, detalle_conduce: dispatch)
        raise ReglaIncompletaError, ['La factura no puede tener fecha anterior al despacho.'] if invoice.fecha_equivalente.to_date < dispatch.cabecera_conduce.fecha_equivalente.to_date
        unless asignacion.valor_funcional_reclasificacion&.positive? && asignacion.cuenta_contable_inventario_id.present? &&
            asignacion.cuenta_contable_inventario_id == asignacion.cuenta_contable_contrapartida_id && asignacion.cuenta_contable_costo_ventas_id.present? &&
            asignacion.cuenta_contable_transitoria_id.nil?
          raise ReglaIncompletaError, ['La asignación no conserva snapshot histórico completo de importes y cuentas para COGS directo.']
        end
        wac_historico!(dispatch)
        unless cuentas_directas_configuradas!(dispatch.articulo, invoice.fecha_equivalente.to_date).last.id.to_s == asignacion.cuenta_contable_costo_ventas_id.to_s
          raise ReglaIncompletaError, ['El asiento directo requiere la misma cuenta COGS de la plantilla histórica del snapshot.']
        end
        inventario = CuentaContable.find_by(id: asignacion.cuenta_contable_inventario_id)
        unless inventario&.estado? && inventario.is_control == false && inventario.grupo_cuenta&.grupo.to_s == '1'
          raise ReglaIncompletaError, ['La cuenta histórica de inventario directa debe ser una auxiliar activa del grupo 1.']
        end
      end

      def validar_factura_normal_credito!(invoice)
        unless invoice&.persisted? && invoice.estado? && invoice.tipo.to_s.downcase == 'venta' && invoice.condicion.to_s.casecmp('Crédito').zero? &&
            invoice.is_external != true && !invoice.is_adelantada? && !invoice.is_nota? && invoice.pre_factura.blank? &&
            invoice.serie.to_s != SerieFactura.electronica.to_s && invoice.pagada != true && invoice.detalle_recibos.none?
          raise ReglaIncompletaError, ['Solo se procesan facturas normales nuevas a crédito, sin eCF, externas, pagos ni recibos.']
        end
      end

      def validar_cuentas_directas_propuesta!(propuesta, asignacion)
        debito = propuesta[:lineas].select { |linea| linea[:rol_contable] == 'costo_ventas' }
        credito = propuesta[:lineas].select { |linea| linea[:rol_contable] == 'inventario' }
        unless debito.one? && credito.one? && debito.first[:cuenta_contable_auxiliar_id].to_s == asignacion.cuenta_contable_costo_ventas_id.to_s &&
            credito.first[:cuenta_contable_auxiliar_id].to_s == asignacion.cuenta_contable_inventario_id.to_s &&
            debito.first[:valor_debito].to_d == asignacion.valor_funcional_reclasificacion.to_d &&
            credito.first[:valor_credito].to_d == asignacion.valor_funcional_reclasificacion.to_d
          raise ReglaIncompletaError, ['Las cuentas resueltas por la plantilla directa no coinciden con las cuentas/importe históricos de la asignación.']
        end
      end

      def validar_asignacion!(asignacion, actor)
        invoice = asignacion&.detalle_factura&.cabecera_factura
        dispatch = asignacion&.detalle_conduce
        raise ReglaIncompletaError, ['Se requiere usuario y asignación persistidos.'] unless actor&.persisted? && asignacion&.persisted?
        raise ReglaIncompletaError, ['La asignación no conserva una política al_facturar con contabilidad habilitada.'] unless
          dispatch&.cogs_conduce_independiente_snapshot == 'al_facturar' && dispatch.contabilidad_habilitada_snapshot == true &&
          asignacion.modo_cogs == 'al_facturar_diferido'
        raise ReglaIncompletaError, ['Solo se reclasifican facturas normales a crédito, no eCF, externas, pagadas ni con recibos.'] unless
          invoice&.persisted? && invoice.estado? && invoice.tipo.to_s.downcase == 'venta' && invoice.condicion.to_s.casecmp('Crédito').zero? &&
          invoice.is_external != true && !invoice.is_adelantada? && !invoice.is_nota? && invoice.pre_factura.blank? &&
          (invoice.serie.to_s != SerieFactura.electronica.to_s ||
            Contabilidad::ReconocimientoVentaElectronica.conduces_electronicos_autorizados?(factura_id: invoice.id, politica: 'al_facturar')) &&
          invoice.pagada != true && invoice.detalle_recibos.none?
        raise ReglaIncompletaError, ['El despacho y la línea facturada no coinciden en cliente, artículo, unidad y fuente.'] unless
          Inventario::ConducesIndependientesDisponibles.identidad_coincide?(detalle_factura: asignacion.detalle_factura, detalle_conduce: dispatch)
        raise ReglaIncompletaError, ['La factura no puede tener fecha anterior al despacho.'] if invoice.fecha_equivalente.to_date < dispatch.cabecera_conduce.fecha_equivalente.to_date
        unless asignacion.valor_funcional_reclasificacion&.positive? && asignacion.cuenta_contable_transitoria_id.present? && asignacion.cuenta_contable_costo_ventas_id.present?
          raise ReglaIncompletaError, ['La asignación no conserva su snapshot histórico completo de importe y cuentas.']
        end
        wac = wac_historico!(dispatch)
        valor_diferido_historico!(dispatch, wac)
        validar_evento_despacho!(dispatch, asignacion.cuenta_contable_transitoria_id, asignacion.cuenta_contable_inventario_id)
      end

      def validar_evento_despacho!(detalle, cuenta_transitoria_id, cuenta_inventario_id)
        evento = ContabilizacionAutomatica.find_by(
          evento_key: EVENTO_DESPACHO_KEY, origen_type: 'DetalleConduce', origen_id: detalle.id,
          revision: 1, estado: 'procesada'
        )
        asiento = evento&.cabeza_asiento_contable
        lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'mercancia_entregada_no_facturada')&.to_a || []
        inventario = asiento&.detalles_asientos_contables&.where(rol_contable: 'inventario')&.to_a || []
        unless evento&.procesada_historicamente? && asiento&.persisted? && asiento.estado && asiento.is_validated &&
            lineas.one? && lineas.first.valor_debito.present? && lineas.first.cuenta_contable_auxiliar_id.to_s == cuenta_transitoria_id.to_s &&
            inventario.one? && inventario.first.valor_credito.present? && inventario.first.cuenta_contable_auxiliar_id.to_s == cuenta_inventario_id.to_s
          raise ReglaIncompletaError, ['No existe un asiento diferido histórico activo con la cuenta transitoria snapshot del despacho.']
        end
      end

      def valor_diferido_historico!(detalle, wac)
        evento = ContabilizacionAutomatica.find_by(
          evento_key: EVENTO_DESPACHO_KEY, origen_type: 'DetalleConduce', origen_id: detalle.id,
          revision: 1, estado: 'procesada'
        )
        asiento = evento&.cabeza_asiento_contable
        unless evento&.procesada_historicamente? && asiento&.persisted? && asiento.estado && asiento.is_validated
          raise ReglaIncompletaError, ['El despacho no conserva un asiento diferido histórico, activo y validado.']
        end
        debit = asiento.detalles_asientos_contables.where(rol_contable: 'mercancia_entregada_no_facturada').to_a
        credit = asiento.detalles_asientos_contables.where(rol_contable: 'inventario').to_a
        unless debit.one? && credit.one? && debit.first.valor_debito.present? && debit.first.valor_credito.blank? &&
            credit.first.valor_credito.present? && credit.first.valor_debito.blank? &&
            debit.first.valor_debito.to_d == credit.first.valor_credito.to_d &&
            debit.first.valor_debito.to_d == wac.valor_funcional.to_d.round(ESCALA, BigDecimal::ROUND_HALF_UP)
          raise ReglaIncompletaError, ['El asiento diferido tiene importes ausentes, ambiguos o distintos del WAC redondeado.']
        end
        amount = decimal!(debit.first.valor_debito, 'débito transitorio histórico').round(ESCALA, BigDecimal::ROUND_HALF_UP)
        raise ReglaIncompletaError, ['El débito transitorio histórico redondea a cero.'] unless amount.positive?
        amount
      end

      def validar_cuentas_propuesta!(propuesta, asignacion)
        debito = propuesta[:lineas].select { |linea| linea[:rol_contable] == 'costo_ventas' }
        credito = propuesta[:lineas].select { |linea| linea[:rol_contable] == 'mercancia_entregada_no_facturada' }
        unless debito.one? && credito.one? && debito.first[:cuenta_contable_auxiliar_id].to_s == asignacion.cuenta_contable_costo_ventas_id.to_s &&
            credito.first[:cuenta_contable_auxiliar_id].to_s == asignacion.cuenta_contable_transitoria_id.to_s &&
            debito.first[:valor_debito].to_d == asignacion.valor_funcional_reclasificacion.to_d &&
            credito.first[:valor_credito].to_d == asignacion.valor_funcional_reclasificacion.to_d
          raise ReglaIncompletaError, ['Las cuentas resueltas por la plantilla no coinciden con las cuentas/importe congelados en la asignación.']
        end
      end

      def cuenta_transitoria_historica!(detalle)
        evento = ContabilizacionAutomatica.find_by(
          evento_key: EVENTO_DESPACHO_KEY, origen_type: 'DetalleConduce', origen_id: detalle.id,
          revision: 1, estado: 'procesada'
        )
        asiento = evento&.cabeza_asiento_contable
        lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'mercancia_entregada_no_facturada')&.to_a || []
        raise ReglaIncompletaError, ['No existe cuenta transitoria histórica para el despacho.'] unless lineas.one? && lineas.first.valor_debito.present?
        CuentaContable.find(lineas.first.cuenta_contable_auxiliar_id)
      end

      def cuenta_inventario_historica!(detalle)
        evento = ContabilizacionAutomatica.find_by(
          evento_key: EVENTO_DESPACHO_KEY, origen_type: 'DetalleConduce', origen_id: detalle.id,
          revision: 1, estado: 'procesada'
        )
        asiento = evento&.cabeza_asiento_contable
        lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'inventario')&.to_a || []
        raise ReglaIncompletaError, ['No existe cuenta de inventario histórica para el despacho.'] unless lineas.one? && lineas.first.valor_credito.present?
        CuentaContable.find(lineas.first.cuenta_contable_auxiliar_id)
      end

      def cuenta_costo_configurada!(articulo, fecha)
        plantilla = plantilla_vigente!(EVENTO_KEY, fecha)
        linea = plantilla.lineas_plantillas_asientos_automaticos.find { |item| item.rol_contable_semantico(EVENTO_KEY) == 'costo_ventas' }
        resolver = CuentaResolver.new.resolver(linea, { entidad: articulo })
        cuenta = resolver[:cuenta]
        unless cuenta&.estado? && cuenta.is_control == false && cuenta.grupo_cuenta&.grupo.to_s == '5'
          raise ReglaIncompletaError, ['La cuenta de COGS configurada debe ser una auxiliar activa del grupo 5.']
        end
        cuenta
      end

      def wac_historico!(detalle)
        movimientos = MovimientoInventarioValorizado.where(
          origen_type: 'CabeceraConduce', origen_id: detalle.cabecera_conduce_id,
          origen_detalle_type: 'DetalleConduce', origen_detalle_id: detalle.id,
          articulo_id: detalle.articulo_id, tipo: 'venta', direccion: 'salida',
          reversa_de_id: nil
        ).to_a
        movimientos = movimientos.reject { |movimiento| movimiento.reverso.present? }
        raise ReglaIncompletaError, ['El despacho debe conservar una única salida WAC histórica activa.'] unless
          movimientos.one? && movimientos.first.cantidad_base.to_d == detalle.cantidad_en_unidades.to_d && movimientos.first.valor_funcional.to_d.positive?
        movimientos.first
      end

      def plantilla_vigente!(key, fecha)
        plantillas = PlantillaAsientoAutomatico.vigente(key, fecha).limit(2).to_a
        raise ReglaIncompletaError, ["No existe plantilla publicada vigente para #{key}."] if plantillas.empty?
        raise ReglaIncompletaError, ["Hay más de una plantilla vigente para #{key}."] if plantillas.length > 1
        plantillas.first.validar_completa!
        plantillas.first
      end

      def decimal!(value, label)
        amount = BigDecimal(value.to_s)
        raise ReglaIncompletaError, ["#{label} debe ser finito."] unless amount.finite?
        amount
      rescue ArgumentError, TypeError, FloatDomainError
        raise ReglaIncompletaError, ["#{label} no es válido."]
      end
    end
  end
end
