require 'bigdecimal'

module Contabilidad
  module AsientosAutomaticos
    class NotaDebitoVenta
      EVENTO = 'nota_debito_venta'.freeze
      LADOS = { 'ingreso_ventas' => 'credito', 'descuento_ventas' => 'debito',
        'itbis_ventas' => 'credito', 'cuenta_por_cobrar' => 'debito' }.freeze

      def validar!(nota:)
        return false unless debito?(nota)
        return false unless system_has_contabilidad == true

        if NotaCreditoVentaFx.aplica?(nota)
          NotaDebitoVentaFx.new.propuesta!(nota, PlantillaAsientoAutomatico.vigente(EVENTO, nota.fecha_equivalente.to_date).sole)
        else
          propuesta!(nota)
        end
        true
      end

      def procesar!(nota:, usuario_creador_id:)
        return unless debito?(nota) && system_has_contabilidad == true

        if NotaCreditoVentaFx.aplica?(nota)
          plantilla = PlantillaAsientoAutomatico.vigente(EVENTO, nota.fecha_equivalente.to_date).sole
          fx = NotaDebitoVentaFx.new
          asiento = Persistidor.new.procesar(propuesta: fx.propuesta!(nota, plantilla), usuario_creador_id: usuario_creador_id,
            comentario: "Nota de débito FX ##{nota.id}")
          fx.registrar_partida!(nota, asiento)
          return asiento
        end
        Persistidor.new.procesar(propuesta: propuesta!(nota), usuario_creador_id: usuario_creador_id,
          comentario: "Nota de débito de venta ##{nota.id}")
      end

      def revertir!(nota:, fecha_efectiva:, motivo:, actor:)
        return unless debito?(nota)

        evento = ContabilizacionAutomatica.lock.find_by(evento_key: EVENTO, origen_type: 'Nota',
          origen_id: nota.id, revision: 1, estado: 'procesada')
        return unless evento
        raise ReglaIncompletaError, ['La nota ya fue revertida.'] if ContabilizacionAutomatica.exists?(
          evento_key: "#{EVENTO}_reversion", origen_type: 'Nota', origen_id: nota.id, revision: 1)
        asiento = evento.cabeza_asiento_contable
        raise ReglaIncompletaError, ['El asiento original no está validado.'] unless evento.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        PeriodoFiscal.with_open_period_for!(fecha_efectiva.to_date)
        lineas = asiento.detalles_asientos_contables.order(:id).map.with_index do |d, i|
          cuenta, control = d.cuenta_contable_auxiliar, d.cuenta_contable_control
          unless cuenta&.estado? && !cuenta.is_control && control&.estado? && control.is_control &&
              cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta_id == control.grupo_cuenta_id &&
              cuenta.tipo == control.tipo && cuenta.origen == control.origen
            raise ReglaIncompletaError, ['Una cuenta histórica está inactiva o cambió de estructura.']
          end
          { orden: i + 1, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
            valor_debito: d.valor_credito, valor_credito: d.valor_debito, cuenta_comun: d.cuenta_comun,
            rol_contable: d.rol_contable, tercero_type: d.tercero_type, tercero_id: d.tercero_id,
            entidad_type: d.entidad_type, entidad_id: d.entidad_id, forma_pago: d.forma_pago,
            origen_type: 'Nota', origen_id: nota.id, origen_detalle_type: d.origen_detalle_type, origen_detalle_id: d.origen_detalle_id }
        end
        raise ReglaIncompletaError, ['El asiento histórico está vacío.'] if lineas.empty?
        identidad = { evento_key: "#{EVENTO}_reversion", origen_type: 'Nota', origen_id: nota.id, revision: 1 }
        propuesta = identidad.merge(plantilla_key: evento.plantilla_key, plantilla_version: evento.plantilla_version,
          fecha: fecha_efectiva.to_date, lineas: lineas, total_debito: lineas.sum(0.to_d) { |l| l[:valor_debito].to_d },
          total_credito: lineas.sum(0.to_d) { |l| l[:valor_credito].to_d })
        propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        if NotaCreditoVentaFx.aplica?(nota)
          propuesta[:lineas].zip(asiento.detalles_asientos_contables.order(:id)).each do |linea, original|
            next unless (ev = original.evidencia_moneda_detalle_asiento)
            linea[:plantilla_linea_id] = ev.linea_plantilla_asiento_automatico_id
            linea[:evidencia_moneda] = { fuente_tasa: 'reversa', divisa_id: ev.divisa_id,
              es_moneda_funcional_snapshot: ev.es_moneda_funcional_snapshot, tasa_cambio_id: ev.tasa_cambio_id,
              divisa_codigo_snapshot: ev.divisa_codigo_snapshot, importe_divisa: ev.importe_divisa,
              tasa_aplicada: ev.tasa_aplicada, fecha_tasa: ev.fecha_tasa,
              ajuste_redondeo_funcional: ev.ajuste_redondeo_funcional }
          end
          propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        end
        reverso = Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id, comentario: "Reversa nota débito: #{motivo}"[0, 255])
        NotaDebitoVentaFx.new.revertir_partida!(nota, reverso, fecha_efectiva) if NotaCreditoVentaFx.aplica?(nota)
        reverso
      end

      def debito?(nota)
        [TiposNotasId.debito, TiposNotasId.debito_electronica].compact.map(&:to_i).include?(nota.tipo_factura_id.to_i)
      end

      private

      def propuesta!(nota)
        electronica_autorizada = nota.tipo_factura_id.to_i == TiposNotasId.debito_electronica.to_i &&
          nota.serie == SerieFactura.electronica && (Thread.current[:novac_aplicando_nota_electronica_local] == nota.id ||
            (!nota.estado? && Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.debito_habilitado?))
        raise ReglaIncompletaError, ['La nota de débito electrónica requiere un flujo fiscal aceptado.'] unless
          (nota.tipo_factura_id.to_i == TiposNotasId.debito.to_i && nota.serie != SerieFactura.electronica) || electronica_autorizada
        fecha = nota.fecha_equivalente&.to_date
        raise ReglaIncompletaError, ['La nota requiere fecha efectiva.'] unless fecha
        PeriodoFiscal.with_open_period_for!(fecha)
        plantillas = PlantillaAsientoAutomatico.vigente(EVENTO, fecha).to_a
        raise ReglaIncompletaError, ['Configure una única plantilla vigente para la nota de débito.'] unless plantillas.one?
        plantilla = plantillas.first
        plantilla.validar_completa!
        reglas = plantilla.lineas_plantillas_asientos_automaticos.to_a
        unless reglas.all? { |l| l.ambito == 'detalle' && l.selector_tipo == 'cuenta_origen' &&
            LADOS[l.selector_key] == l.lado && l.importe_key == 'valor_funcional' } &&
            reglas.map(&:selector_key).uniq.size == reglas.size && %w[ingreso_ventas cuenta_por_cobrar].all? { |r| reglas.any? { |l| l.selector_key == r } }
          raise ReglaIncompletaError, ['La plantilla debe usar roles históricos y los lados de la nota de débito.']
        end
        aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, detalles_facturas_notas: :detalle_factura).to_a
        raise ReglaIncompletaError, ['La nota requiere una sola factura aplicada.'] unless aplicaciones.one?
        aplicacion = aplicaciones.first
        factura = aplicacion.cabecera_factura
        principal = Divisa.where(estado: true, is_principal: true).to_a
        unless factura&.estado? && factura.tipo.to_s.casecmp('venta').zero? && factura.condicion.to_s.casecmp('Crédito').zero? &&
            !factura.is_external? && !factura.is_nota? && !factura.es_apertura_auxiliar? && !factura.is_adelantada? &&
            principal.one? && principal.first.code.to_s.upcase == 'DOP' && factura.divisa_id == principal.first.id &&
            factura.cliente_id == nota.cliente_id && factura.fecha_equivalente.to_date <= fecha
          raise ReglaIncompletaError, ['Solo se admite una venta local a crédito en moneda funcional del mismo cliente.']
        end
        if factura.detalle_recibos.exists? || RetencionAplicadaContable.activas.exists?(cabecera_factura_id: factura.id) ||
            AplicacionAnticipoContable.where(cabecera_factura_id: factura.id)
              .where.not(id: ReversionAnticipoContable.where.not(aplicacion_anticipo_contable_id: nil).select(:aplicacion_anticipo_contable_id)).exists?
          raise ReglaIncompletaError, ['La factura tiene cobros, anticipos o retenciones aplicados; revise sus movimientos antes de emitir la nota.']
        end
        posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
          origen_id: factura.id, revision: 1, estado: 'procesada')
        asiento = posting&.cabeza_asiento_contable
        raise ReglaIncompletaError, ['La factura no conserva un asiento histórico válido.'] unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        ingreso_key = clave_ingreso!(posting)
        detalles = aplicacion.detalles_facturas_notas
        raise ReglaIncompletaError, ['La nota no tiene detalles monetarios únicos.'] if detalles.empty? || detalles.map(&:detalle_factura_id).uniq.size != detalles.size
        lineas = []
        total = 0.to_d
        detalles.each do |detalle|
          fuente = detalle.detalle_factura
          unless fuente&.cabecera_factura_id == factura.id && fuente.articulo_id == detalle.articulo_id &&
              decimal!(detalle.cantidad_en_unidades || 0).zero?
            raise ReglaIncompletaError, ['La nota de débito solo admite ajustes monetarios sin movimiento físico.']
          end
          importe = decimal!(detalle.total)
          itbis = decimal!(detalle.itbis_real.nil? ? (detalle.itbis || 0) : detalle.itbis_real)
          descuento = decimal!(detalle.descuento_real.nil? ? (detalle.descuento || 0) : detalle.descuento_real)
          unless importe.positive? && itbis >= 0 && itbis <= importe && descuento >= 0
            raise ReglaIncompletaError, ['Los importes del ajuste no son válidos.']
          end
          if descuento.positive? && (ingreso_key != 'base_bruta' || reglas.none? { |l| l.selector_key == 'descuento_ventas' })
            raise ReglaIncompletaError, ['El descuento requiere ingreso bruto y cuenta histórica de descuento.']
          end
          base = importe - itbis
          base_original = decimal!(fuente.total) - decimal!(fuente.itbis || 0)
          impuesto_original = decimal!(fuente.itbis || 0)
          esperado = base_original.zero? ? 0.to_d : (base * impuesto_original / base_original).round(2, BigDecimal::ROUND_HALF_UP)
          raise ReglaIncompletaError, ['El ITBIS del ajuste no coincide con la proporción histórica de la línea.'] unless itbis == esperado
          montos = { 'ingreso_ventas' => base + (ingreso_key == 'base_bruta' ? descuento : 0),
            'descuento_ventas' => descuento, 'itbis_ventas' => itbis, 'cuenta_por_cobrar' => importe }
          reglas.each do |regla|
            rol, monto = regla.selector_key, montos.fetch(regla.selector_key)
            next if monto.zero?
            scope = asiento.detalles_asientos_contables.where(rol_contable: rol)
            scope = scope.where(origen_detalle_type: 'DetalleFactura', origen_detalle_id: fuente.id) if %w[ingreso_ventas descuento_ventas].include?(rol)
            historicas = scope.to_a
            raise ReglaIncompletaError, ["Falta una cuenta histórica única de #{rol}."] unless historicas.one?
            historica = historicas.first
            lado_original = %w[descuento_ventas].include?(rol) ? historica.valor_debito : historica.valor_credito
            lado_original = historica.valor_debito if rol == 'cuenta_por_cobrar'
            cuenta = historica.cuenta_contable_auxiliar
            control = cuenta&.cuenta_control
            unless lado_original.to_d.positive? && cuenta&.estado? && !cuenta.is_control && control&.estado? && control.is_control &&
                cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta_id == control.grupo_cuenta_id &&
                (rol != 'cuenta_por_cobrar' || (historica.tercero_type == 'Cliente' && historica.tercero_id == nota.cliente_id))
              raise ReglaIncompletaError, ["La cuenta histórica de #{rol} no es válida."]
            end
            lineas << { orden: lineas.size + 1, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
              valor_debito: regla.lado == 'debito' ? monto : nil, valor_credito: regla.lado == 'credito' ? monto : nil,
              cuenta_comun: historica.cuenta_comun == true, rol_contable: rol, tercero_type: 'Cliente', tercero_id: nota.cliente_id,
              origen_type: 'Nota', origen_id: nota.id, origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: detalle.id,
              entidad_type: historica.entidad_type, entidad_id: historica.entidad_id }
          end
          total += importe
        end
        raise ReglaIncompletaError, ['El total de la nota no coincide con sus detalles.'] unless total == decimal!(nota.total).abs && total == decimal!(aplicacion.total).abs
        debitos = lineas.sum(0.to_d) { |l| l[:valor_debito].to_d }
        creditos = lineas.sum(0.to_d) { |l| l[:valor_credito].to_d }
        raise AsientoDesbalanceadoError, 'La nota de débito no cuadra.' unless debitos == creditos
        identidad = { evento_key: EVENTO, origen_type: 'Nota', origen_id: nota.id, revision: 1 }
        propuesta = identidad.merge(plantilla_key: plantilla.key, plantilla_version: plantilla.version, fecha: fecha,
          lineas: lineas, total_debito: debitos, total_credito: creditos)
        propuesta[:idempotency_key] = IdentidadEvento.clave(**identidad)
        propuesta[:fingerprint] = IdentidadEvento.fingerprint(propuesta)
        propuesta
      rescue PeriodoFiscal::PeriodoCerradoError => e
        raise ReglaIncompletaError, [e.message]
      end

      def clave_ingreso!(posting)
        plantilla = PlantillaAsientoAutomatico.find_by(key: posting.plantilla_key, version: posting.plantilla_version)
        lineas = plantilla&.lineas_plantillas_asientos_automaticos&.to_a&.select { |l| l.rol_contable_semantico(posting.evento_key) == 'ingreso_ventas' } || []
        clave = lineas.one? && lineas.first.importe_key
        raise ReglaIncompletaError, ['La fuente histórica de ingresos no es compatible.'] unless %w[base_bruta base_neta total].include?(clave)
        clave
      end

      def decimal!(v)
        n = BigDecimal(v.to_s)
        raise ReglaIncompletaError, ['Importe inválido en la nota.'] unless n.finite? && n == n.round(2)
        n
      rescue ArgumentError, TypeError
        raise ReglaIncompletaError, ['Importe inválido en la nota.']
      end
    end
  end
end
