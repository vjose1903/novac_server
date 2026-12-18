require 'bigdecimal'

module Contabilidad
  class NotaCreditoVentaFx
    class Error < StandardError; end

    def self.aplica?(nota)
      nota.facturas_aplicadas.includes(:cabecera_factura).any? do |a|
        f = a.cabecera_factura
        f && (f.divisa&.is_principal == false || PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: f.id))
      end
    end

    # Solo ajustes monetarios de una factura sin movimientos posteriores. El
    # valor se libera del asiento original; no se usa la tasa del día de la nota.
    def preparar!(nota)
      aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, detalles_facturas_notas: :detalle_factura).to_a
      raise Error, 'La nota FX requiere una sola factura y una sola línea de ajuste monetario.' unless
        aplicaciones.one? && aplicaciones.first.detalles_facturas_notas.size == 1
      aplicacion = aplicaciones.first
      f = aplicacion.cabecera_factura
      d = aplicacion.detalles_facturas_notas.first
      origen = d.detalle_factura
      partes = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: f.id).order(:id).lock.to_a
      inicial = partes.first
      unless f.tipo.to_s.casecmp('venta').zero? && f.condicion.to_s.casecmp('crédito').zero? &&
          !f.is_adelantada? && !f.is_external? && f.cliente_id == nota.cliente_id &&
          f.divisa&.is_principal == false && f.divisa_funcional_id.present? && f.tasa_aplicada.to_d.positive? && f.fecha_equivalente.present? &&
          f.total_divisa_decimal.present? && f.total_funcional_decimal.present? && f.fecha_equivalente.to_date <= nota.fecha_equivalente.to_date &&
          partes.one? && inicial&.evento == 'factura' && inicial.origen_inicial_coincide? &&
          origen&.cabecera_factura_id == f.id && d.cantidad_en_unidades.to_d.zero?
        raise Error, 'El ajuste FX requiere una venta a crédito con saldo histórico íntegro, sin cobros, revaluaciones ni notas; no admite devolución física.'
      end
      raise Error, 'La factura tiene otra nota activa.' if FacturaAplicada.joins(:nota)
        .where(cabecera_factura_id: f.id, notas: { estado: true })
        .where.not(notas: { id: nota.id }).exists?
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: f.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      raise Error, 'La venta no conserva su asiento histórico validado.' unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      total = d.total.to_d
      itbis = (d.itbis_real || d.itbis || 0).to_d
      descuento = (d.descuento_real || d.descuento || 0).to_d
      tasa = f.tasa_aplicada.to_d
      saldo = f.balance.to_d.round(6)
      saldo_original = inicial.importe_divisa.to_d
      raise Error, 'El saldo operativo no coincide con la factura FX original o la nota actual.' unless
        saldo == saldo_original || saldo == (saldo_original - total).round(6)
      unless total.positive? && itbis >= 0 && descuento >= 0 && total >= itbis &&
          total <= origen.total_divisa_decimal.to_d && itbis <= origen.itbis_divisa_decimal.to_d &&
          descuento <= origen.descuento_divisa_decimal.to_d && nota.total.to_d.abs == total && aplicacion.total.to_d.abs == total
        raise Error, 'El ajuste no coincide con los importes históricos de la línea.'
      end
      politica = AsientosAutomaticos::NotaCreditoVenta.new
      raise Error, 'El plazo fiscal no permite acreditar ese ITBIS.' if itbis.positive? && !politica.send(:puede_acreditar_itbis?, nota, f)
      ingreso = politica.send(:importe_ingreso_ajuste!, asiento, total, itbis, descuento)
      importes = { 'ingreso_ventas' => ingreso, 'descuento_ventas' => descuento, 'itbis_ventas' => itbis, 'cuenta_por_cobrar' => total }
      raise Error, 'El ajuste no contiene importes contables positivos.' unless ingreso.positive?
      { factura: f, detalle: d, asiento: asiento, inicial: inicial, importes: importes, tasa: tasa, total: total }
    end

    def propuesta!(nota, plantilla)
      plan = preparar!(nota)
      f, d, asiento, tasa = plan.values_at(:factura, :detalle, :asiento, :tasa)
      configuradas = plantilla.lineas_plantillas_asientos_automaticos.to_a.sort_by(&:orden)
      roles = configuradas.map(&:selector_key)
      lados = AsientosAutomaticos::NotaCreditoVenta::LADOS_NOTA
      unless roles.uniq == roles && plan[:importes].all? { |rol, monto| monto.zero? || roles.include?(rol) } &&
          configuradas.all? { |l| l.ambito == 'detalle' && l.selector_tipo == 'cuenta_origen' &&
            l.importe_key == 'valor_funcional' && lados[l.selector_key] == l.lado }
        raise Error, 'La plantilla no cubre todos los roles históricos del ajuste FX.'
      end
      lineas = configuradas.filter_map do |l|
        rol = l.selector_key
        importe = plan[:importes][rol]
        next if importe.nil? || importe.zero?
        consulta = asiento.detalles_asientos_contables.where(rol_contable: rol)
        consulta = consulta.where(origen_detalle_type: 'DetalleFactura', origen_detalle_id: d.detalle_factura_id) if %w[ingreso_ventas descuento_ventas].include?(rol)
        historicas = consulta.to_a
        raise Error, "No existe una cuenta histórica única para #{rol}." unless historicas.one?
        h = historicas.first
        cuenta = CuentaContable.find_by(id: h.cuenta_contable_auxiliar_id, estado: true, is_control: false)
        control = cuenta && CuentaContable.find_by(id: h.cuenta_contable_control_id, estado: true, is_control: true)
        monto = (importe * tasa).round(6, BigDecimal::ROUND_HALF_UP)
        original = %w[ingreso_ventas itbis_ventas cuenta_por_cobrar].include?(rol) ? h.valor_credito.to_d : h.valor_debito.to_d
        original = h.valor_debito.to_d if rol == 'cuenta_por_cobrar'
        raise Error, "El importe supera el saldo histórico de #{rol}." unless cuenta && control && monto.positive? && monto <= original
        { orden: l.orden, concepto: "Nota crédito FX #{rol}", cuenta_contable_auxiliar_id: cuenta.id,
          cuenta_contable_control_id: control.id, valor_debito: l.lado == 'debito' ? monto : nil,
          valor_credito: l.lado == 'credito' ? monto : nil, cuenta_comun: h.cuenta_comun, rol_contable: rol,
          tercero_type: 'Cliente', tercero_id: f.cliente_id, entidad_type: h.entidad_type, entidad_id: h.entidad_id,
          origen_type: 'Nota', origen_id: nota.id, origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: d.id,
          plantilla_linea_id: l.id, evidencia_moneda: {
            fuente_tasa: 'valor_en_libros', divisa_id: f.divisa_id, es_moneda_funcional_snapshot: false,
            tasa_cambio_id: f.tasa_cambio_id, divisa_codigo_snapshot: f.divisa_codigo_snapshot,
            importe_divisa: importe, tasa_aplicada: tasa, fecha_tasa: plan[:inicial].fecha_tasa,
            ajuste_redondeo_funcional: 0
          } }
      end
      debitos = lineas.sum { |l| l[:valor_debito].to_d }
      creditos = lineas.sum { |l| l[:valor_credito].to_d }
      raise Error, 'El ajuste FX no balancea con los valores históricos.' unless debitos == creditos && debitos.positive?
      identidad = { evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: nota.id, revision: 1 }
      identidad.merge(plantilla_key: plantilla.key, plantilla_version: plantilla.version, fecha: nota.fecha_equivalente.to_date,
        lineas: lineas, total_debito: debitos, total_credito: creditos,
        idempotency_key: AsientosAutomaticos::IdentidadEvento.clave(**identidad)).tap do |p|
        p[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(p)
      end
    end

    def registrar_partida!(nota, asiento)
      f, d = nota.facturas_aplicadas.first.cabecera_factura, nota.facturas_aplicadas.first.detalles_facturas_notas.first
      inicial = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: f.id, evento: 'factura')
      detalle = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
      monto = d.total.to_d.abs
      funcional = detalle.valor_credito.to_d
      PartidaCuentaCobrarDivisa.create!(cabecera_factura: f, cliente_id: f.cliente_id, divisa_id: f.divisa_id,
        tasa_cambio_id: f.tasa_cambio_id, configuracion_moneda_extranjera_id: f.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: f.configuracion_moneda_extranjera_version,
        detalle_asiento_contable: detalle, evento: 'nota_credito', lado: 'credito', fuente_tasa: 'valor_en_libros',
        divisa_codigo_snapshot: f.divisa_codigo_snapshot, idempotency_key: "nota_credito_fx:#{nota.id}:#{f.id}",
        origen: nota, origen_detalle: d, partida_origen: inicial, revision: 1,
        fecha_operacion: nota.fecha_equivalente.to_date, fecha_tasa: inicial.fecha_tasa,
        importe_divisa: monto, tasa_aplicada: (funcional / monto).round(10), importe_funcional: funcional)
      resultado = Cliente.calculate_balance_cliente(f.cliente_id, nota.total.to_d.abs - funcional, '+')
      raise Error, resultado.get_msgs.join(' ') unless resultado.status_valid
    end

    def revertir_partida!(nota, asiento, fecha)
      original = PartidaCuentaCobrarDivisa.find_by!(origen_type: 'Nota', origen_id: nota.id, evento: 'nota_credito')
      movimientos = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: original.cabecera_factura_id).order(:id).lock.to_a
      unless movimientos.length == 2 && movimientos.last.id == original.id && fecha.to_date >= original.fecha_operacion
        raise Error, 'La factura tiene movimientos posteriores o la fecha de reversa es anterior a la nota.'
      end
      detalle = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
      PartidaCuentaCobrarDivisa.create!(cabecera_factura_id: original.cabecera_factura_id, cliente_id: original.cliente_id,
        divisa_id: original.divisa_id, tasa_cambio_id: original.tasa_cambio_id,
        configuracion_moneda_extranjera_id: original.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: original.configuracion_moneda_extranjera_version,
        detalle_asiento_contable: detalle, evento: 'reversa', lado: 'debito', fuente_tasa: 'reversa',
        divisa_codigo_snapshot: original.divisa_codigo_snapshot, idempotency_key: "nota_credito_fx_reversa:#{nota.id}",
        origen: nota, origen_detalle_type: original.origen_detalle_type, origen_detalle_id: original.origen_detalle_id,
        partida_origen: original, revision: 1, fecha_operacion: fecha.to_date, fecha_tasa: original.fecha_tasa,
        importe_divisa: original.importe_divisa, tasa_aplicada: original.tasa_aplicada, importe_funcional: original.importe_funcional)
      resultado = Cliente.calculate_balance_cliente(original.cliente_id, original.importe_funcional - original.importe_divisa, '+')
      raise Error, resultado.get_msgs.join(' ') unless resultado.status_valid
    end
  end
end
