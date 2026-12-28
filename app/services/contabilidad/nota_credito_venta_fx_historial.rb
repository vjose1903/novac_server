module Contabilidad
  # Reconstruye el saldo sin modificar partidas. Las reversas deben compensar
  # el último movimiento activo y conservar su asiento histórico.
  class NotaCreditoVentaFxHistorial
    Error = NotaCreditoVentaFx::Error

    def cargar!(factura, fecha)
      partidas = PartidaCuentaCobrarDivisa.where(cabecera_factura_id: factura.id).order(:id).lock.to_a
      inicial = partidas.first
      unless inicial&.evento == 'factura' && inicial.origen_inicial_coincide? &&
          partidas.all? { |p| p.cliente_id == factura.cliente_id && p.divisa_id == factura.divisa_id &&
            p.divisa_codigo_snapshot == inicial.divisa_codigo_snapshot &&
            p.fecha_operacion <= fecha } && partidas.map(&:fecha_operacion) == partidas.map(&:fecha_operacion).sort
        raise Error, 'La factura no tiene una historia FX verificable para esa fecha o tiene movimientos posteriores.'
      end

      activos = []
      partidas.drop(1).each do |partida|
        case partida.evento
        when 'nota_credito'
          if block_given?
            yield(partida, inicial)
          else
            validar_nota!(partida, inicial)
          end
          activos << partida
        when 'nota_debito'
          validar_debito!(partida, inicial)
          activos << partida
        when 'cobro'
          validar_cobro!(partida, inicial)
          activos << partida
        when 'reversa'
          original = activos.last
          validar_reversa!(partida, original) if original
          raise Error, 'La reversa FX no tiene un movimiento activo de origen.' unless original
          activos.pop
        else
          raise Error, 'El ajuste FX no admite revaluaciones u otros movimientos sin una política explícita.'
        end
      end

      notas = activos.select { |p| %w[nota_credito nota_debito].include?(p.evento) }
      cobros = activos.select { |p| p.evento == 'cobro' }
      unless cobros.all? { |p| p.origen&.estado? && p.origen.reversion_contable.nil? } &&
          notas.all? { |p| p.origen&.estado? }
        raise Error, 'Un movimiento activo del auxiliar FX no coincide con el estado de su documento.'
      end
      nominal = inicial.importe_divisa + activos.sum { |p| p.lado == 'debito' ? p.importe_divisa : -p.importe_divisa }
      funcional = inicial.importe_funcional + activos.sum { |p| p.lado == 'debito' ? p.importe_funcional : -p.importe_funcional }
      raise Error, 'El auxiliar FX tiene un saldo inconsistente.' if nominal.negative? || funcional.negative? || nominal.zero? != funcional.zero?
      { inicial: inicial, activas: notas, cobros: cobros, saldo_divisa: nominal, saldo_funcional: funcional,
        ultimo: activos.last }
    end

    private

    def validar_debito!(partida, inicial)
      nota, detalle, gl = partida.origen, partida.origen_detalle, partida.detalle_asiento_contable
      posting = gl && ContabilizacionAutomatica.find_by(cabeza_asiento_contable_id: gl.cabeza_asiento_contable_id,
        evento_key: 'nota_debito_venta', origen_type: 'Nota', origen_id: partida.origen_id, estado: 'procesada')
      valido = nota.is_a?(Nota) && detalle.is_a?(DetalleFacturaNota) &&
        detalle.factura_aplicada&.cabecera_factura_id == inicial.cabecera_factura_id &&
        detalle.cantidad_en_unidades.to_d.zero? && partida.partida_origen_id == inicial.id &&
        partida.lado == 'debito' && partida.fuente_tasa == 'valor_en_libros' &&
        partida.fecha_tasa == inicial.fecha_tasa && partida.importe_divisa == detalle.total.to_d.abs &&
        posting&.procesada_historicamente? && posting.cabeza_asiento_contable&.estado? &&
        posting.cabeza_asiento_contable.is_validated? && gl.rol_contable == 'cuenta_por_cobrar' &&
        gl.origen_type == 'Nota' && gl.origen_id == nota.id && gl.tercero_type == 'Cliente' &&
        gl.tercero_id == inicial.cliente_id && gl.cuenta_contable_auxiliar_id == inicial.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
        gl.cuenta_contable_control_id == inicial.detalle_asiento_contable&.cuenta_contable_control_id &&
        gl.valor_credito.to_d.zero? && gl.valor_debito.to_d == partida.importe_funcional
      raise Error, 'Un débito previo no conserva su aplicación contable FX verificable.' unless valido
    end

    def validar_nota!(partida, inicial)
      nota = partida.origen
      detalle = partida.origen_detalle
      gl = partida.detalle_asiento_contable
      posting = gl && ContabilizacionAutomatica.find_by(cabeza_asiento_contable_id: gl.cabeza_asiento_contable_id,
        evento_key: 'nota_credito_venta', origen_type: 'Nota', origen_id: partida.origen_id, estado: 'procesada')
      valido = nota.is_a?(Nota) && detalle.is_a?(DetalleFacturaNota) &&
        detalle.factura_aplicada&.cabecera_factura_id == inicial.cabecera_factura_id &&
        detalle.cantidad_en_unidades.present? && detalle.cantidad_en_unidades.to_d >= 0 &&
        partida.partida_origen_id == inicial.id && partida.lado == 'credito' && partida.fuente_tasa == 'valor_en_libros' &&
        partida.configuracion_moneda_extranjera_id == inicial.configuracion_moneda_extranjera_id &&
        partida.configuracion_moneda_extranjera_version == inicial.configuracion_moneda_extranjera_version &&
        partida.fecha_tasa == inicial.fecha_tasa && partida.importe_divisa == detalle.total.to_d.abs &&
        posting&.procesada_historicamente? && posting.cabeza_asiento_contable&.estado? &&
        posting.cabeza_asiento_contable.is_validated? && gl.rol_contable == 'cuenta_por_cobrar' &&
        gl.origen_type == 'Nota' && gl.origen_id == nota.id && gl.origen_detalle_type == 'DetalleFacturaNota' &&
        gl.origen_detalle_id == detalle.id && gl.tercero_type == 'Cliente' && gl.tercero_id == inicial.cliente_id &&
        gl.cuenta_contable_auxiliar_id == inicial.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
        gl.cuenta_contable_control_id == inicial.detalle_asiento_contable&.cuenta_contable_control_id &&
        gl.valor_debito.to_d.zero? && gl.valor_credito.to_d == partida.importe_funcional
      raise Error, 'Una nota previa no conserva su aplicación contable FX verificable.' unless valido
    end

    def validar_cobro!(partida, inicial)
      recibo = partida.origen
      detalle = partida.origen_detalle
      aplicacion = AplicacionReciboDivisa.find_by(partida_cuenta_cobrar_divisa_id: partida.id)
      gl = partida.detalle_asiento_contable
      posting = gl && ContabilizacionAutomatica.find_by(cabeza_asiento_contable_id: gl.cabeza_asiento_contable_id,
        evento_key: 'recibo_ingreso', origen_type: 'RecibosIngreso', origen_id: partida.origen_id, estado: 'procesada')
      valido = recibo.is_a?(RecibosIngreso) && detalle.is_a?(DetalleRecibo) && aplicacion &&
        aplicacion.recibos_ingreso_id == recibo.id && aplicacion.detalle_recibo_id == detalle.id &&
        aplicacion.cabecera_factura_id == inicial.cabecera_factura_id && aplicacion.cliente_id == inicial.cliente_id &&
        aplicacion.divisa_id == inicial.divisa_id && aplicacion.importe_aplicado_divisa == partida.importe_divisa &&
        aplicacion.importe_funcional_liberado == partida.importe_funcional &&
        aplicacion.tasa_carrying_aplicada == partida.tasa_aplicada &&
        partida.lado == 'credito' && partida.fuente_tasa == 'valor_en_libros' &&
        gl&.rol_contable == 'cuenta_por_cobrar' && gl.origen_type == 'RecibosIngreso' && gl.origen_id == recibo.id &&
        gl.origen_detalle_type == 'DetalleRecibo' && gl.origen_detalle_id == detalle.id &&
        gl.tercero_type == 'Cliente' && gl.tercero_id == inicial.cliente_id &&
        gl.cuenta_contable_auxiliar_id == inicial.detalle_asiento_contable&.cuenta_contable_auxiliar_id &&
        gl.cuenta_contable_control_id == inicial.detalle_asiento_contable&.cuenta_contable_control_id &&
        gl.valor_debito.to_d.zero? && gl.valor_credito.to_d == partida.importe_funcional &&
        posting&.procesada_historicamente? && posting.cabeza_asiento_contable&.estado? && posting.cabeza_asiento_contable.is_validated?
      raise Error, 'Un cobro previo no conserva aplicación y asiento históricos verificables.' unless valido
    end

    def validar_reversa!(partida, original)
      gl = partida.detalle_asiento_contable
      gl_original = original.detalle_asiento_contable
      identidad = partida.partida_origen_id == original.id && partida.lado == (original.evento == 'nota_debito' ? 'credito' : 'debito') && partida.fuente_tasa == 'reversa' &&
        partida.configuracion_moneda_extranjera_id == original.configuracion_moneda_extranjera_id &&
        partida.configuracion_moneda_extranjera_version == original.configuracion_moneda_extranjera_version &&
        partida.tasa_cambio_id == original.tasa_cambio_id && partida.fecha_operacion >= original.fecha_operacion &&
        partida.importe_divisa == original.importe_divisa && partida.importe_funcional == original.importe_funcional &&
        partida.tasa_aplicada == original.tasa_aplicada && partida.fecha_tasa == original.fecha_tasa &&
        partida.origen_detalle_type == original.origen_detalle_type && partida.origen_detalle_id == original.origen_detalle_id &&
        gl && gl_original && gl.rol_contable == 'cuenta_por_cobrar' &&
        gl.cuenta_contable_auxiliar_id == gl_original.cuenta_contable_auxiliar_id &&
        gl.cuenta_contable_control_id == gl_original.cuenta_contable_control_id &&
        (original.evento == 'nota_debito' ? gl.valor_credito.to_d == original.importe_funcional && gl.valor_debito.to_d.zero? :
          gl.valor_debito.to_d == original.importe_funcional && gl.valor_credito.to_d.zero?) &&
        gl.cabeza_asiento_contable&.estado? && gl.cabeza_asiento_contable.is_validated?
      origen = partida.origen
      origen_valido = if %w[nota_credito nota_debito].include?(original.evento)
        partida.origen_type == 'Nota' && partida.origen_id == original.origen_id && gl&.origen_type == 'Nota' && gl.origen_id == original.origen_id &&
          ContabilizacionAutomatica.exists?(evento_key: original.evento == 'nota_debito' ? 'nota_debito_venta_reversion' : 'nota_credito_venta_reversion', origen_type: 'Nota',
            origen_id: original.origen_id, cabeza_asiento_contable_id: gl&.cabeza_asiento_contable_id, estado: 'procesada')
      else
        origen.is_a?(ReversionReciboIngreso) && origen.recibos_ingreso_id == original.origen_id &&
          origen.cabeza_asiento_original_id == gl_original&.cabeza_asiento_contable_id &&
          origen.cabeza_asiento_reverso_id == gl&.cabeza_asiento_contable_id && origen.fecha_efectiva.to_date == partida.fecha_operacion &&
          gl&.origen_type == 'ReversionReciboIngreso' && gl.origen_id == origen.id
      end
      raise Error, 'La reversa FX no compensa la última partida activa y su cuenta histórica.' unless identidad && origen_valido
    end
  end
end
