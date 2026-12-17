module Inventario
  # Compensates the original purchase posting and payable without changing history.
  class ReversorCompraConFaltantes
    class Error < StandardError; end

    def revertir!(factura:, fecha:, actor:, request_key:)
      raise Error, 'Se requiere una transacción de compra autorizada con contabilidad activa.' unless PoliticaFaltantes::HABILITADA &&
        system_has_contabilidad == true &&
        ActiveRecord::Base.connection.transaction_open? && actor&.persisted?
      unless factura.condicion.to_s.casecmp('Crédito').zero? && factura.balance.to_d == factura.total_factura.to_d &&
          !factura.pagada? && !factura.metodos_de_pago.exists? && !factura.detalle_recibos.exists? &&
          !factura.pago_factura_detalles.exists? && !factura.facturas_aplicadas.exists?
        raise Error, 'Solo se puede revertir una compra a crédito sin pagos ni notas y con saldo íntegro.'
      end
      eventos = ContabilizacionAutomatica.lock.where(origen_type: 'CabeceraFactura', origen_id: factura.id,
        revision: 1, estado: 'procesada').where(evento_key: %w[ factura_compra factura_compra_credito_extranjera ]).to_a
      original = eventos.one? ? eventos.first : nil
      asiento = original&.cabeza_asiento_contable
      unless original&.procesada_historicamente? && asiento&.estado && asiento.is_validated
        raise Error, 'La compra requiere un asiento original único, activo y validado.'
      end
      raise Error, 'La compra ya tiene una reversa contable.' if ContabilizacionAutomatica.exists?(
        evento_key: 'factura_compra_reversa', origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1)
      PeriodoFiscal.with_open_period_for!(fecha)
      lineas = asiento.detalles_asientos_contables.order(:id).map.with_index do |linea, index|
        cuenta = CuentaContable.find_by(id: linea.cuenta_contable_auxiliar_id, estado: true, is_control: false)
        control = CuentaContable.find_by(id: linea.cuenta_contable_control_id, estado: true, is_control: true)
        raise Error, 'Una cuenta histórica de la compra ya no está activa o cambió de control.' unless
          cuenta && control && cuenta.cuenta_control_id == control.id
        { orden: index + 1, concepto: "Reversa #{linea.rol_contable}",
          cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: control.id,
          valor_debito: linea.valor_credito, valor_credito: linea.valor_debito, cuenta_comun: linea.cuenta_comun,
          rol_contable: linea.rol_contable, tercero_type: linea.tercero_type, tercero_id: linea.tercero_id,
          entidad_type: linea.entidad_type, entidad_id: linea.entidad_id, origen_type: linea.origen_type,
          origen_id: linea.origen_id, origen_detalle_type: linea.origen_detalle_type, origen_detalle_id: linea.origen_detalle_id }
      end
      raise Error, 'El asiento original de compra no tiene líneas.' if lineas.empty?
      identidad = { evento_key: 'factura_compra_reversa', origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1 }
      propuesta = identidad.merge(plantilla_key: original.plantilla_key, plantilla_version: original.plantilla_version,
        fecha: fecha, lineas: lineas, total_debito: lineas.sum { |l| l[:valor_debito].to_d },
        total_credito: lineas.sum { |l| l[:valor_credito].to_d })
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      asiento_reverso = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta,
        usuario_creador_id: actor.id, comentario: "Reversa de compra ##{factura.id}")

      partidas = PartidaCuentaPagarDivisa.where(cabecera_factura_id: factura.id).order(:id).lock.to_a
      if partidas.any?
        inicial = partidas.one? ? partidas.first : nil
        raise Error, 'La compra FX debe conservar únicamente su partida inicial.' unless inicial&.evento == 'factura'
        detalles = asiento_reverso.detalles_asientos_contables.where(rol_contable: 'cuenta_por_pagar').to_a
        raise Error, 'La reversa FX requiere una línea CxP exacta.' unless detalles.one?
        PartidaCuentaPagarDivisa.create!(cabecera_factura: factura, suplidor_id: inicial.suplidor_id,
          divisa_id: inicial.divisa_id, tasa_cambio_id: inicial.tasa_cambio_id, partida_origen: inicial,
          detalle_asiento_contable: detalles.first, evento: 'reversa_factura', lado: 'debito', fuente_tasa: 'reversa',
          divisa_codigo_snapshot: inicial.divisa_codigo_snapshot, fecha_operacion: fecha, fecha_tasa: inicial.fecha_tasa,
          importe_divisa: inicial.importe_divisa, tasa_aplicada: inicial.tasa_aplicada,
          importe_funcional: inicial.importe_funcional, revision: 1, idempotency_key: "factura_cxp_fx:#{factura.id}:reversa:1")
        factura.actualizar_balance_desde_subledger_cxp_fx!(balance: 0, pagada: true, fecha_completada: fecha)
      elsif factura.divisa&.is_principal == false
        raise Error, 'La compra extranjera no conserva su partida CxP inicial.'
      end
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end
  end
end
