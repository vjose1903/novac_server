require 'bigdecimal'

module Contabilidad
  class NotaDebitoVentaFx
    Error = NotaCreditoVentaFx::Error
    LADOS = AsientosAutomaticos::NotaDebitoVenta::LADOS

    def preparar!(nota)
      aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, detalles_facturas_notas: :detalle_factura).to_a
      raise Error, 'El débito FX requiere una factura y una línea monetaria.' unless
        aplicaciones.one? && aplicaciones.first.detalles_facturas_notas.one?
      a = aplicaciones.first
      f, d = a.cabecera_factura, a.detalles_facturas_notas.first
      origen = d.detalle_factura
      reserva = ReservaNotaCreditoElectronicaLocal.find_by(nota_id: nota.id)
      config = reserva&.configuracion_reconocimiento_nota_credito ||
        ConfiguracionReconocimientoNotaCredito.vigente(nota.fecha_equivalente.to_date, alcance: 'debito_fx')
      unless nota.tipo_factura_id.to_i == TiposNotasId.debito_electronica.to_i && config&.alcance == 'debito_fx' &&
          config.tasa == 'historica_factura' && config.representacion_fiscal == 'una_unidad_ajuste' &&
          config.evidencia_autorizacion_fiscal.present? && f && origen&.cabecera_factura_id == f.id &&
          origen.articulo_id == d.articulo_id && d.cantidad_en_unidades.present? && d.cantidad_en_unidades.to_d.zero? &&
          f.cliente_id == nota.cliente_id && f.divisa&.is_principal == false && f.tasa_aplicada.to_d.positive?
        raise Error, 'El débito FX requiere política autorizada y ajuste monetario sin movimiento físico.'
      end
      historial = NotaCreditoVentaFxHistorial.new.cargar!(f, nota.fecha_equivalente.to_date)
      raise Error, 'El débito FX no admite cobros activos ni movimientos posteriores.' if historial[:cobros].any?
      unless f.balance.to_d.round(6) == historial[:saldo_divisa] ||
          f.balance.to_d.round(6) == (historial[:saldo_divisa] + d.total.to_d).round(6)
        raise Error, 'El saldo operativo no concilia con el auxiliar FX.'
      end
      PeriodoFiscal.with_open_period_for!(nota.fecha_equivalente.to_date)
      inicial = historial[:inicial]
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: f.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
        raise Error, 'La factura FX requiere un asiento histórico validado.'
      end
      total = decimal!(d.total)
      itbis = decimal!(d.itbis_real || d.itbis || 0)
      descuento = decimal!(d.descuento_real || d.descuento || 0)
      unless total.positive? && itbis >= 0 && itbis <= total && descuento >= 0 &&
          nota.total.to_d.abs == total && a.total.to_d.abs == total
        raise Error, 'Los importes del débito FX no concilian.'
      end
      base_original = origen.total.to_d - origen.itbis.to_d
      esperado = base_original.zero? ? 0.to_d : ((total - itbis) * origen.itbis.to_d / base_original).round(2, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El ITBIS no coincide con la proporción histórica.' unless itbis == esperado
      ingreso_key = AsientosAutomaticos::NotaDebitoVenta.new.send(:clave_ingreso!, posting)
      ingreso = total - itbis + (ingreso_key == 'base_bruta' ? descuento : 0)
      raise Error, 'El descuento requiere ingreso bruto histórico.' if descuento.positive? && ingreso_key != 'base_bruta'
      importes = { 'ingreso_ventas' => ingreso, 'descuento_ventas' => descuento, 'itbis_ventas' => itbis, 'cuenta_por_cobrar' => total }
      tasa = f.tasa_aplicada.to_d
      montos = importes.transform_values { |v| (v * tasa).round(6, BigDecimal::ROUND_HALF_UP) }
      raise Error, 'La conversión del débito FX no balancea.' unless
        montos['ingreso_ventas'] + montos['itbis_ventas'] - montos['descuento_ventas'] == montos['cuenta_por_cobrar']
      { factura: f, detalle: d, asiento: asiento, inicial: inicial, importes: importes, montos_funcionales: montos, tasa: tasa }
    end

    def propuesta!(nota, plantilla)
      plan = preparar!(nota)
      f, d, asiento, tasa = plan.values_at(:factura, :detalle, :asiento, :tasa)
      reglas = plantilla.lineas_plantillas_asientos_automaticos.to_a.sort_by(&:orden)
      roles = reglas.map(&:selector_key)
      unless roles.uniq == roles && plan[:importes].all? { |rol, v| v.zero? || roles.include?(rol) } &&
          reglas.all? { |l| l.ambito == 'detalle' && l.selector_tipo == 'cuenta_origen' &&
            l.importe_key == 'valor_funcional' && LADOS[l.selector_key] == l.lado }
        raise Error, 'La plantilla de débito FX no cubre los roles históricos.'
      end
      lineas = reglas.filter_map do |l|
        rol = l.selector_key
        importe = plan[:importes][rol]
        next if importe.nil? || importe.zero?
        scope = asiento.detalles_asientos_contables.where(rol_contable: rol)
        scope = scope.where(origen_detalle_type: 'DetalleFactura', origen_detalle_id: d.detalle_factura_id) if %w[ingreso_ventas descuento_ventas].include?(rol)
        originales = scope.to_a
        raise Error, "Falta la cuenta histórica única de #{rol}." unless originales.one?
        h = originales.first
        cuenta, control = h.cuenta_contable_auxiliar, h.cuenta_contable_control
        lado = rol == 'descuento_ventas' || rol == 'cuenta_por_cobrar' ? h.valor_debito : h.valor_credito
        unless lado.to_d.positive? && cuenta&.estado? && !cuenta.is_control && control&.estado? && control.is_control &&
            cuenta.cuenta_control_id == control.id && (rol != 'cuenta_por_cobrar' || (h.tercero_type == 'Cliente' && h.tercero_id == f.cliente_id))
          raise Error, "La cuenta histórica de #{rol} no es válida."
        end
        monto = plan[:montos_funcionales].fetch(rol)
        { orden: l.orden, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
          valor_debito: l.lado == 'debito' ? monto : nil, valor_credito: l.lado == 'credito' ? monto : nil,
          cuenta_comun: h.cuenta_comun, rol_contable: rol, tercero_type: 'Cliente', tercero_id: f.cliente_id,
          entidad_type: h.entidad_type, entidad_id: h.entidad_id, origen_type: 'Nota', origen_id: nota.id,
          origen_detalle_type: 'DetalleFacturaNota', origen_detalle_id: d.id, plantilla_linea_id: l.id,
          evidencia_moneda: { fuente_tasa: 'valor_en_libros', divisa_id: f.divisa_id,
            es_moneda_funcional_snapshot: false, tasa_cambio_id: f.tasa_cambio_id,
            divisa_codigo_snapshot: f.divisa_codigo_snapshot, importe_divisa: importe, tasa_aplicada: tasa,
            fecha_tasa: plan[:inicial].fecha_tasa, ajuste_redondeo_funcional: 0 } }
      end
      debitos = lineas.sum { |l| l[:valor_debito].to_d }
      creditos = lineas.sum { |l| l[:valor_credito].to_d }
      raise Error, 'El asiento de débito FX no balancea.' unless debitos == creditos && debitos.positive?
      identidad = { evento_key: 'nota_debito_venta', origen_type: 'Nota', origen_id: nota.id, revision: 1 }
      identidad.merge(plantilla_key: plantilla.key, plantilla_version: plantilla.version, fecha: nota.fecha_equivalente.to_date,
        lineas: lineas, total_debito: debitos, total_credito: creditos,
        idempotency_key: AsientosAutomaticos::IdentidadEvento.clave(**identidad)).tap do |p|
        p[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(p)
      end
    end

    def registrar_partida!(nota, asiento)
      a = nota.facturas_aplicadas.sole
      f, d = a.cabecera_factura, a.detalles_facturas_notas.sole
      inicial = PartidaCuentaCobrarDivisa.find_by!(cabecera_factura_id: f.id, evento: 'factura')
      gl = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
      monto, funcional = d.total.to_d, gl.valor_debito.to_d
      revision = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: f.id, evento: 'nota_debito').maximum(:revision).to_i + 1
      PartidaCuentaCobrarDivisa.create!(cabecera_factura: f, cliente_id: f.cliente_id, divisa_id: f.divisa_id,
        tasa_cambio_id: f.tasa_cambio_id, configuracion_moneda_extranjera_id: f.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: f.configuracion_moneda_extranjera_version,
        detalle_asiento_contable: gl, evento: 'nota_debito', lado: 'debito', fuente_tasa: 'valor_en_libros',
        divisa_codigo_snapshot: f.divisa_codigo_snapshot, idempotency_key: "nota_debito_fx:#{nota.id}:#{f.id}",
        origen: nota, origen_detalle: d, partida_origen: inicial, revision: revision,
        fecha_operacion: nota.fecha_equivalente.to_date, fecha_tasa: inicial.fecha_tasa,
        importe_divisa: monto, tasa_aplicada: (funcional / monto).round(10), importe_funcional: funcional)
      resultado = Cliente.calculate_balance_cliente(f.cliente_id, funcional - monto, '+')
      raise Error, resultado.get_msgs.join(' ') unless resultado.status_valid
    end

    def revertir_partida!(nota, asiento, fecha)
      original = PartidaCuentaCobrarDivisa.find_by!(origen_type: 'Nota', origen_id: nota.id, evento: 'nota_debito')
      historial = NotaCreditoVentaFxHistorial.new.cargar!(original.cabecera_factura, fecha.to_date)
      raise Error, 'Solo se puede revertir el último movimiento activo.' unless historial[:ultimo]&.id == original.id
      revision = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: original.cabecera_factura_id, evento: 'reversa').maximum(:revision).to_i + 1
      gl = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
      PartidaCuentaCobrarDivisa.create!(cabecera_factura_id: original.cabecera_factura_id, cliente_id: original.cliente_id,
        divisa_id: original.divisa_id, tasa_cambio_id: original.tasa_cambio_id,
        configuracion_moneda_extranjera_id: original.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: original.configuracion_moneda_extranjera_version,
        detalle_asiento_contable: gl, evento: 'reversa', lado: 'credito', fuente_tasa: 'reversa',
        divisa_codigo_snapshot: original.divisa_codigo_snapshot, idempotency_key: "nota_debito_fx_reversa:#{nota.id}",
        origen: nota, origen_detalle_type: original.origen_detalle_type, origen_detalle_id: original.origen_detalle_id,
        partida_origen: original, revision: revision, fecha_operacion: fecha.to_date, fecha_tasa: original.fecha_tasa,
        importe_divisa: original.importe_divisa, tasa_aplicada: original.tasa_aplicada, importe_funcional: original.importe_funcional)
      resultado = Cliente.calculate_balance_cliente(original.cliente_id, original.importe_divisa - original.importe_funcional, '+')
      raise Error, resultado.get_msgs.join(' ') unless resultado.status_valid
    end

    private

    def decimal!(valor)
      n = BigDecimal(valor.to_s)
      raise Error, 'Importe inválido.' unless n.finite? && n == n.round(2)
      n
    rescue ArgumentError, TypeError
      raise Error, 'Importe inválido.'
    end
  end
end
