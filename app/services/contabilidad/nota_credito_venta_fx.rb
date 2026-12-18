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

    # Ajustes monetarios sin cobros ni revaluaciones. La liberación se calcula
    # sobre los valores históricos acumulados, incluido el último residual.
    def preparar!(nota)
      aplicaciones = nota.facturas_aplicadas.includes(:cabecera_factura, detalles_facturas_notas: :detalle_factura).to_a
      raise Error, 'La nota FX requiere una sola factura y una sola línea de ajuste monetario.' unless
        aplicaciones.one? && aplicaciones.first.detalles_facturas_notas.size == 1
      aplicacion = aplicaciones.first
      f = aplicacion.cabecera_factura
      d = aplicacion.detalles_facturas_notas.first
      origen = d.detalle_factura
      raise Error, 'No se encontró la factura origen del ajuste FX.' unless f
      historial = historial!(f, nota.fecha_equivalente.to_date)
      inicial = historial[:inicial]
      unless f.tipo.to_s.casecmp('venta').zero? && f.condicion.to_s.casecmp('crédito').zero? &&
          !f.is_adelantada? && !f.is_external? && f.cliente_id == nota.cliente_id &&
          f.divisa&.is_principal == false && f.divisa_funcional_id.present? && f.tasa_aplicada.to_d.positive? && f.fecha_equivalente.present? &&
          f.total_divisa_decimal.present? && f.total_funcional_decimal.present? && f.fecha_equivalente.to_date <= nota.fecha_equivalente.to_date &&
          inicial&.evento == 'factura' && inicial.origen_inicial_coincide? &&
          origen&.cabecera_factura_id == f.id && d.cantidad_en_unidades.to_d.zero?
        raise Error, 'El ajuste FX requiere una venta a crédito con historial verificable y sin devolución física.'
      end
      activas = historial[:activas]
      ids_notas = FacturaAplicada.joins(:nota).where(cabecera_factura_id: f.id, notas: { estado: true })
        .where.not(notas: { id: nota.id }).pluck(:nota_id).uniq.sort
      raise Error, 'Las notas activas no coinciden con las partidas históricas de la factura.' unless
        ids_notas == activas.map(&:origen_id).sort
      posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
        origen_id: f.id, revision: 1, estado: 'procesada')
      asiento = posting&.cabeza_asiento_contable
      raise Error, 'La venta no conserva su asiento histórico validado.' unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated?
      total = d.total.to_d
      itbis = (d.itbis_real || d.itbis || 0).to_d
      descuento = (d.descuento_real || d.descuento || 0).to_d
      tasa = f.tasa_aplicada.to_d
      saldo = f.balance.to_d.round(6)
      saldo_disponible = inicial.importe_divisa.to_d - activas.sum(&:importe_divisa).to_d
      raise Error, 'El saldo operativo no coincide con las partidas FX y la nota actual.' unless
        saldo == saldo_disponible || saldo == (saldo_disponible - total).round(6)
      unless total.positive? && itbis >= 0 && descuento >= 0 && total >= itbis &&
          [total, itbis, descuento].all? { |v| v == v.round(2) } && total <= saldo_disponible &&
          nota.total.to_d.abs == total && aplicacion.total.to_d.abs == total
        raise Error, 'El ajuste no coincide con los importes históricos de la línea.'
      end
      politica = AsientosAutomaticos::NotaCreditoVenta.new
      raise Error, 'El plazo fiscal no permite acreditar ese ITBIS.' if itbis.positive? && !politica.send(:puede_acreditar_itbis?, nota, f)
      ingreso = politica.send(:importe_ingreso_ajuste!, asiento, total, itbis, descuento)
      raise Error, 'La plantilla histórica de venta no permite un ajuste nominal balanceado.' unless
        ingreso + itbis - descuento == total
      importes = { 'ingreso_ventas' => ingreso, 'descuento_ventas' => descuento, 'itbis_ventas' => itbis, 'cuenta_por_cobrar' => total }
      raise Error, 'El ajuste no contiene importes contables positivos.' unless ingreso.positive?
      validar_limites_linea!(origen, activas, total, itbis, descuento)
      montos = montos_historicos!(asiento, d, activas, importes)
      { factura: f, detalle: d, asiento: asiento, inicial: inicial, importes: importes,
        montos_funcionales: montos, tasa: tasa, total: total }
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
        monto = plan[:montos_funcionales].fetch(rol)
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
      revision = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: f.id, evento: 'nota_credito').maximum(:revision).to_i + 1
      PartidaCuentaCobrarDivisa.create!(cabecera_factura: f, cliente_id: f.cliente_id, divisa_id: f.divisa_id,
        tasa_cambio_id: f.tasa_cambio_id, configuracion_moneda_extranjera_id: f.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: f.configuracion_moneda_extranjera_version,
        detalle_asiento_contable: detalle, evento: 'nota_credito', lado: 'credito', fuente_tasa: 'valor_en_libros',
        divisa_codigo_snapshot: f.divisa_codigo_snapshot, idempotency_key: "nota_credito_fx:#{nota.id}:#{f.id}",
        origen: nota, origen_detalle: d, partida_origen: inicial, revision: revision,
        fecha_operacion: nota.fecha_equivalente.to_date, fecha_tasa: inicial.fecha_tasa,
        importe_divisa: monto, tasa_aplicada: (funcional / monto).round(10), importe_funcional: funcional)
      resultado = Cliente.calculate_balance_cliente(f.cliente_id, nota.total.to_d.abs - funcional, '+')
      raise Error, resultado.get_msgs.join(' ') unless resultado.status_valid
    end

    def revertir_partida!(nota, asiento, fecha)
      original = PartidaCuentaCobrarDivisa.find_by!(origen_type: 'Nota', origen_id: nota.id, evento: 'nota_credito')
      historial = historial!(original.cabecera_factura, fecha.to_date)
      unless historial[:activas].last&.id == original.id
        raise Error, 'Solo se puede revertir la última nota activa y después de sus movimientos compensados.'
      end
      revision = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: original.cabecera_factura_id, evento: 'reversa').maximum(:revision).to_i + 1
      detalle = asiento.detalles_asientos_contables.find_by!(rol_contable: 'cuenta_por_cobrar')
      PartidaCuentaCobrarDivisa.create!(cabecera_factura_id: original.cabecera_factura_id, cliente_id: original.cliente_id,
        divisa_id: original.divisa_id, tasa_cambio_id: original.tasa_cambio_id,
        configuracion_moneda_extranjera_id: original.configuracion_moneda_extranjera_id,
        configuracion_moneda_extranjera_version: original.configuracion_moneda_extranjera_version,
        detalle_asiento_contable: detalle, evento: 'reversa', lado: 'debito', fuente_tasa: 'reversa',
        divisa_codigo_snapshot: original.divisa_codigo_snapshot, idempotency_key: "nota_credito_fx_reversa:#{nota.id}",
        origen: nota, origen_detalle_type: original.origen_detalle_type, origen_detalle_id: original.origen_detalle_id,
        partida_origen: original, revision: revision, fecha_operacion: fecha.to_date, fecha_tasa: original.fecha_tasa,
        importe_divisa: original.importe_divisa, tasa_aplicada: original.tasa_aplicada, importe_funcional: original.importe_funcional)
      resultado = Cliente.calculate_balance_cliente(original.cliente_id, original.importe_funcional - original.importe_divisa, '+')
      raise Error, resultado.get_msgs.join(' ') unless resultado.status_valid
    end

    private

    def historial!(factura, fecha)
      partes = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id).order(:id).lock.to_a
      inicial = partes.first
      unless inicial&.evento == 'factura' && inicial.origen_inicial_coincide? &&
          partes.all? { |p| p.cliente_id == factura.cliente_id && p.divisa_id == factura.divisa_id &&
            p.configuracion_moneda_extranjera_id == factura.configuracion_moneda_extranjera_id &&
            p.configuracion_moneda_extranjera_version == factura.configuracion_moneda_extranjera_version &&
            p.fecha_operacion <= fecha } && partes.map(&:fecha_operacion) == partes.map(&:fecha_operacion).sort
        raise Error, 'La factura no tiene una historia FX verificable para esa fecha o tiene movimientos posteriores.'
      end
      activas = []
      partes.drop(1).each do |p|
        if p.evento == 'nota_credito'
          validar_nota_historica!(p, inicial)
          activas << p
        elsif p.evento == 'reversa'
          original = activas.last
          gl = p.detalle_asiento_contable
          gl_original = original&.detalle_asiento_contable
          unless original && p.partida_origen_id == original.id && p.origen_type == 'Nota' &&
              p.origen_id == original.origen_id && p.lado == 'debito' && p.fuente_tasa == 'reversa' &&
              p.importe_divisa == original.importe_divisa && p.importe_funcional == original.importe_funcional &&
              p.tasa_aplicada == original.tasa_aplicada && p.fecha_tasa == original.fecha_tasa &&
              gl && gl_original && gl.rol_contable == 'cuenta_por_cobrar' && gl.origen_type == 'Nota' &&
              gl.origen_id == original.origen_id && gl.cuenta_contable_auxiliar_id == gl_original.cuenta_contable_auxiliar_id &&
              gl.cuenta_contable_control_id == gl_original.cuenta_contable_control_id &&
              gl.valor_debito.to_d == original.importe_funcional && gl.valor_credito.to_d.zero?
            raise Error, 'La reversa FX no compensa la última nota activa con su cuenta histórica.'
          end
          activas.pop
        else
          raise Error, 'El ajuste FX no admite cobros, revaluaciones u otros movimientos del auxiliar.'
        end
      end
      { inicial: inicial, activas: activas }
    end

    def validar_nota_historica!(partida, inicial)
      nota = partida.origen
      detalle = partida.origen_detalle
      gl = partida.detalle_asiento_contable
      posting = gl && ContabilizacionAutomatica.find_by(cabeza_asiento_contable_id: gl.cabeza_asiento_contable_id,
        evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: partida.origen_id, estado: 'procesada')
      unless nota.is_a?(Nota) && detalle.is_a?(DetalleFacturaNota) &&
          detalle.factura_aplicada&.cabecera_factura_id == inicial.cabecera_factura_id &&
          detalle.cantidad_en_unidades.to_d.zero? && partida.partida_origen_id == inicial.id &&
          partida.lado == 'credito' && partida.fuente_tasa == 'valor_en_libros' &&
          partida.fecha_tasa == inicial.fecha_tasa && partida.importe_divisa == detalle.total.to_d.abs &&
          posting&.procesada_historicamente? && posting.cabeza_asiento_contable&.estado? &&
          posting.cabeza_asiento_contable.is_validated? && gl.rol_contable == 'cuenta_por_cobrar' &&
          gl.origen_type == 'Nota' && gl.origen_id == nota.id && gl.tercero_type == 'Cliente' &&
          gl.tercero_id == inicial.cliente_id && gl.cuenta_contable_auxiliar_id == inicial.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
          gl.cuenta_contable_control_id == inicial.detalle_asiento_contable&.cuenta_contable_control_id &&
          gl.valor_debito.to_d.zero? && gl.valor_credito.to_d == partida.importe_funcional
        raise Error, 'Una nota previa no conserva su aplicación contable FX verificable.'
      end
    end

    def linea_historica!(asiento, rol, detalle_id)
      consulta = asiento.detalles_asientos_contables.where(rol_contable: rol)
      consulta = consulta.where(origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_id) if
        %w[ingreso_ventas descuento_ventas].include?(rol)
      lineas = consulta.to_a
      raise Error, "No existe una línea histórica única para #{rol}." unless lineas.one?
      lineas.first
    end

    def validar_limites_linea!(origen, activas, total, itbis, descuento)
      previas = activas.map(&:origen_detalle).select { |d| d.detalle_factura_id == origen.id }
      consumido = {
        total: previas.sum { |d| d.total.to_d.abs },
        itbis: previas.sum { |d| (d.itbis_real || d.itbis || 0).to_d },
        descuento: previas.sum { |d| (d.descuento_real || d.descuento || 0).to_d }
      }
      limites = { total: origen.total_divisa_decimal, itbis: origen.itbis_divisa_decimal,
        descuento: origen.descuento_divisa_decimal }
      actual = { total: total, itbis: itbis, descuento: descuento }
      unless limites.values.all?(&:present?) && actual.all? { |k, v| consumido.fetch(k) + v <= limites.fetch(k).to_d }
        raise Error, 'El ajuste acumulado supera los importes históricos de la línea de factura.'
      end
      if total - itbis + descuento > limites[:total].to_d - limites[:itbis].to_d + limites[:descuento].to_d -
          (consumido[:total] - consumido[:itbis] + consumido[:descuento])
        raise Error, 'El ajuste acumulado supera la base histórica de ingreso de la línea.'
      end
    end

    def montos_historicos!(asiento, detalle, activas, importes)
      montos = {}
      importes.each do |rol, importe|
        next if importe.zero?

        original = linea_historica!(asiento, rol, detalle.detalle_factura_id)
        lado_original = %w[ingreso_ventas itbis_ventas].include?(rol) ? :valor_credito : :valor_debito
        evidencia = original.evidencia_moneda_detalle_asiento
        nominal_original = evidencia&.importe_divisa.to_d
        funcional_original = original.public_send(lado_original).to_d
        unless evidencia && evidencia.fuente_tasa == 'tasa_documento' && nominal_original.positive? && funcional_original.positive?
          raise Error, "El rol #{rol} no conserva su valor original en moneda y moneda funcional."
        end

        nominal_previo = BigDecimal('0')
        funcional_previo = BigDecimal('0')
        activas.each do |p|
          d = p.origen_detalle
          next if %w[ingreso_ventas descuento_ventas].include?(rol) && d.detalle_factura_id != detalle.detalle_factura_id
          gl = p.detalle_asiento_contable.cabeza_asiento_contable.detalles_asientos_contables.where(rol_contable: rol).to_a
          next if gl.empty?
          raise Error, "Una nota previa tiene líneas ambiguas para #{rol}." unless gl.one?
          linea = gl.first
          ev = linea.evidencia_moneda_detalle_asiento
          lado_nota = lado_original == :valor_credito ? :valor_debito : :valor_credito
          unless linea.cuenta_contable_auxiliar_id == original.cuenta_contable_auxiliar_id &&
              linea.cuenta_contable_control_id == original.cuenta_contable_control_id &&
              linea.origen_type == 'Nota' && linea.origen_id == p.origen_id &&
              linea.origen_detalle_type == 'DetalleFacturaNota' && linea.origen_detalle_id == d.id &&
              ev&.fuente_tasa == 'valor_en_libros' && ev.divisa_id == evidencia.divisa_id &&
              ev.tasa_aplicada == evidencia.tasa_aplicada && ev.fecha_tasa == evidencia.fecha_tasa &&
              linea.public_send(lado_nota).to_d.positive?
            raise Error, "Una nota previa no conserva la cuenta o moneda histórica de #{rol}."
          end
          nominal_previo += ev.importe_divisa.to_d
          funcional_previo += linea.public_send(lado_nota).to_d
        end
        if nominal_previo + importe > nominal_original || funcional_previo >= funcional_original
          raise Error, "El ajuste supera el saldo histórico del rol #{rol}."
        end
        acumulado = (funcional_original * (nominal_previo + importe) / nominal_original).round(6, BigDecimal::ROUND_HALF_UP)
        montos[rol] = acumulado - funcional_previo
        raise Error, "La porción histórica de #{rol} no es representable." unless montos[rol].positive?
      end
      # CxC absorbe únicamente la diferencia de redondeo demostrable entre los
      # componentes; el último ajuste debe agotar exactamente el saldo histórico.
      cxc = montos.fetch('ingreso_ventas') + montos.fetch('itbis_ventas', 0) - montos.fetch('descuento_ventas', 0)
      calculado = montos.fetch('cuenta_por_cobrar')
      raise Error, 'Los componentes del ajuste no concilian con la CxC histórica.' unless
        (cxc - calculado).abs <= BigDecimal('0.000003')
      original_cxc = linea_historica!(asiento, 'cuenta_por_cobrar', detalle.detalle_factura_id)
      usado_cxc = activas.sum(&:importe_funcional).to_d
      nominal_usado = activas.sum(&:importe_divisa).to_d
      total_original = original_cxc.valor_debito.to_d
      nominal_cxc = original_cxc.evidencia_moneda_detalle_asiento.importe_divisa.to_d
      restante = total_original - usado_cxc
      unless cxc.positive? && cxc <= restante && (nominal_usado + importes.fetch('cuenta_por_cobrar') != nominal_cxc || cxc == restante)
        raise Error, 'Los componentes no concilian con la CxC histórica restante.'
      end
      montos['cuenta_por_cobrar'] = cxc
      montos
    end
  end
end
