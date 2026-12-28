module Contabilidad
  module AsientosAutomaticos
    class CuentaResolver
      MODELOS_POR_ENTIDAD = {
        'articulo' => 'Articulo',
        'cliente' => 'Cliente',
        'suplidor' => 'Suplidor',
        'user' => 'User',
        'cuenta_bancaria' => 'CuentaBancaria'
      }.freeze

      def resolver(linea, contexto)
        cuenta, entidad_cuenta, cuenta_comun = case linea.selector_tipo
        when 'cuenta_fija', 'cuenta_forma_pago'
          [linea.cuenta_contable, nil, false]
        when 'entidad_configurada'
          resolver_entidad(linea, contexto)
        when 'cuenta_origen'
          resolver_cuenta_origen(linea, contexto)
        when 'cuenta_bancaria'
          resolver_cuenta_bancaria(linea, contexto)
        when 'cuenta_politica_fx'
          resolver_cuenta_politica_fx(linea, contexto)
        else
          raise CuentaNoResueltaError, "Selector de cuenta desconocido: #{linea.selector_tipo}."
        end

        unless cuenta&.estado && !cuenta.is_control && cuenta.cuenta_control_id.present?
          raise CuentaNoResueltaError, "No se resolvió una cuenta auxiliar activa para la línea #{linea.orden}."
        end
        if linea.plantilla_asiento_automatico&.key == 'nota_credito_venta_contado' && linea.rol_contable_semantico == 'saldo_favor_cliente'
          control = cuenta.cuenta_control
          unless cuenta.tipo == 'R' && cuenta.origen == 'C' && cuenta.grupo_cuenta&.estado? &&
              cuenta.grupo_cuenta.grupo.to_i == 2 && control&.estado? && control.is_control &&
              control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
            raise CuentaNoResueltaError, 'El saldo a favor requiere una auxiliar de pasivo activa sin vínculo bancario.'
          end
        end
        if %w[recepcion_compra factura_compra_desde_recepcion].include?(linea.plantilla_asiento_automatico&.key)
          rol = linea.rol_contable_semantico
          grupo, origen = case rol
          when 'inventario' then [1, 'D']
          when 'mercancia_recibida_no_facturada', 'cuenta_por_pagar' then [2, 'C']
          end
          control = cuenta.cuenta_control
          unless grupo && cuenta.tipo == 'R' && cuenta.origen == origen && cuenta.grupo_cuenta&.estado? &&
              cuenta.grupo_cuenta.grupo.to_i == grupo && control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La cuenta de recepción no es una auxiliar real activa del grupo correspondiente.'
          end
        end
        if linea.plantilla_asiento_automatico&.key == 'descuento_cobro_cliente'
          ajuste = contexto[:ajuste_cobro] || contexto['ajuste_cobro']
          if linea.rol_contable_semantico == 'descuento_financiero'
            control = cuenta.cuenta_control
            unless ajuste.is_a?(::AjusteCobroContable) && ajuste.persisted? && ajuste.cuenta_contable_descuento_id == cuenta.id &&
                cuenta.tipo == 'N' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.estado? &&
                [4, 6].include?(cuenta.grupo_cuenta.grupo.to_i) && control&.estado? && control.is_control &&
                control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
              raise CuentaNoResueltaError, 'La cuenta nominal del descuento no coincide con la evidencia aprobada.'
            end
          end
        end
        if %w[anticipo_cliente anticipo_suplidor].include?(linea.plantilla_asiento_automatico&.key)
          anticipo = contexto[:anticipo] || contexto['anticipo']
          rol = linea.rol_contable_semantico
          esperado = rol.to_s.start_with?('efectivo_') ? anticipo&.cuenta_contable_efectivo_id : anticipo&.cuenta_contable_anticipo_id
          grupo = rol == 'anticipo_cliente' ? 2 : 1
          control = cuenta.cuenta_control
          unless anticipo.is_a?(::AnticipoContable) && anticipo.persisted? && cuenta.id == esperado && cuenta.tipo == 'R' &&
              cuenta.origen == (grupo == 2 ? 'C' : 'D') && cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == grupo &&
              control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
              !CuentaContable.vinculo_bancario_existente?([cuenta.id])
            raise CuentaNoResueltaError, 'La cuenta no coincide con el anticipo registrado.'
          end
        end
        if linea.rol_contable_semantico == 'cuenta_por_pagar'
          control = cuenta.cuenta_control
          unless cuenta.tipo == 'R' && cuenta.origen == 'C' && cuenta.grupo_cuenta&.grupo.to_i == 2 &&
              control&.estado? && control.is_control == true && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La cuenta por pagar del suplidor debe ser una auxiliar real de crédito del grupo 2 con cuenta control activa.'
          end
        end
        if linea.rol_contable_semantico == 'pago_mixto_efectivo'
          evidencia = contexto[:pago_local_mixto] || contexto['pago_local_mixto']
          control = cuenta.cuenta_control
          unless evidencia.is_a?(::PagoSuplidorLocalMixto) && evidencia.persisted? && evidencia.cuenta_contable_efectivo_id == cuenta.id &&
              cuenta.tipo == 'R' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? &&
              control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
            raise CuentaNoResueltaError, 'El efectivo del pago mixto no coincide con su cuenta histórica de activo.'
          end
        end
        if linea.rol_contable_semantico == 'comision_liquidacion_tarjeta'
          evidencia = contexto[:liquidacion_tarjeta] || contexto['liquidacion_tarjeta']
          control = cuenta.cuenta_control
          unless evidencia.is_a?(::LiquidacionTarjeta) && evidencia.persisted? && evidencia.cuenta_contable_comision_id == cuenta.id &&
              cuenta.tipo == 'N' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 6 && control&.estado? &&
              control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La comisión no coincide con el gasto histórico de la liquidación.'
          end
        end
        if linea.rol_contable_semantico == 'pago_suplidor_cheque' && linea.selector_tipo == 'cuenta_fija'
          control = cuenta.cuenta_control
          vinculada_a_banco = CuentaBancaria.where(cuenta_contable_id: cuenta.id)
            .or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta.id)).exists?
          unless cuenta.tipo == 'R' && cuenta.origen == 'C' && cuenta.grupo_cuenta&.grupo.to_i == 2 &&
              control&.estado? && control.is_control == true && control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !vinculada_a_banco
            raise CuentaNoResueltaError, 'La cuenta de cheques pendientes debe ser una auxiliar de pasivo activa del grupo 2 y no puede ser una cuenta bancaria.'
          end
        end

        { cuenta: cuenta, entidad_cuenta: entidad_cuenta, cuenta_comun: cuenta_comun == true || entidad_cuenta&.is_comun == true }
      end

      private

      def resolver_entidad(linea, contexto)
        entidad = contexto[:entidad] || contexto['entidad']
        nombre_modelo = MODELOS_POR_ENTIDAD[linea.selector_entidad]
        modelo_esperado = nombre_modelo.constantize if nombre_modelo
        unless entidad && modelo_esperado && entidad.is_a?(modelo_esperado)
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere una entidad #{linea.selector_entidad}."
        end

        configuracion = linea.configuracion_entidad_cuenta
        entidad_cuenta = EntidadCuentaContable.find_by(
          configuracion_entidad_cuenta_id: configuracion.id,
          origen_entidad: entidad
        )
        unless entidad_cuenta&.cuenta_contable_id.present?
          raise CuentaNoResueltaError, "No existe una cuenta configurada para #{linea.selector_entidad} (#{linea.selector_key})."
        end

        [entidad_cuenta.cuenta_contable, entidad_cuenta, entidad_cuenta.is_comun]
      end

      def resolver_cuenta_bancaria(linea, contexto)
        return resolver_cuenta_bancaria_revaluacion_fx(linea, contexto) if
          linea.plantilla_asiento_automatico&.key == 'revaluacion_bancaria_fx'
        return resolver_cuenta_bancaria_recibo_fx(linea, contexto) if
          linea.plantilla_asiento_automatico&.key == 'recibo_ingreso' && linea.selector_key == 'banco_recibo_fx'
        return resolver_cuenta_bancaria_pago_suplidor_fx(linea, contexto) if
          linea.plantilla_asiento_automatico&.key == 'pago_suplidor_fx' && linea.selector_key == 'banco_pago_suplidor_fx'
        return resolver_cuenta_bancaria_pago_mixto(linea, contexto) if
          linea.plantilla_asiento_automatico&.key == 'pago_suplidor_local_mixto' && linea.selector_key == 'banco_pago_mixto'
        return resolver_cuenta_bancaria_tarjeta(linea, contexto) if
          linea.plantilla_asiento_automatico&.key == 'liquidacion_tarjeta' && linea.selector_key == 'banco_liquidacion_tarjeta'
        return resolver_cuenta_bancaria_pago_cheque(linea, contexto) if linea.plantilla_asiento_automatico&.key == 'pago_suplidor_cheque'
        return resolver_cuenta_bancaria_liquidacion_cheque(linea, contexto) if linea.plantilla_asiento_automatico&.key == 'liquidacion_suplidor_cheque'
        if %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(linea.plantilla_asiento_automatico&.key)
          return resolver_cuenta_bancaria_deposito(linea, contexto)
        end
        transferencia = contexto[:transferencia] || contexto['transferencia']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        esperado = case linea.selector_key.to_s
        when 'banco_origen' then transferencia&.cuenta_bancaria_origen
        when 'banco_destino' then transferencia&.cuenta_bancaria_destino
        else nil
        end
        unless transferencia.is_a?(Transferencia) && transferencia.persisted? && banco.is_a?(CuentaBancaria) &&
            banco.persisted? && esperado&.id == banco.id
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere el banco #{linea.selector_key} de la transferencia persistida."
        end
        unless banco.estado? && banco.divisa_id == transferencia.divisa_id && banco.cuenta_contable_id.present?
          raise CuentaNoResueltaError, 'El banco debe estar activo, usar la misma divisa de la transferencia y tener cuenta contable propia configurada.'
        end

        cuenta = banco.cuenta_contable
        control = cuenta&.cuenta_control
        unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
            cuenta.cuenta_control_id.present? && control&.estado? && control.is_control == true &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id && cuenta.grupo_cuenta&.grupo.to_i == 1
          raise CuentaNoResueltaError, 'La cuenta contable del banco debe ser una auxiliar activa de activo del grupo 1 con cuenta control activa.'
        end
        [cuenta, nil, false]
      end

      def resolver_cuenta_bancaria_pago_cheque(linea, contexto)
        pago = contexto[:pago_factura] || contexto['pago_factura']
        cheque = contexto[:cheque] || contexto['cheque']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        unless linea.selector_key == 'banco_cheque' && pago.is_a?(PagoFactura) && pago.persisted? &&
            cheque.is_a?(Cheque) && cheque.persisted? && cheque.pago_factura_id == pago.id &&
            banco.is_a?(CuentaBancaria) && banco.persisted? && banco.id == cheque.cuenta_bancaria_id
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere el banco del cheque persistido del pago."
        end
        unless banco.estado? && banco.has_chequera? && banco.divisa&.estado? && banco.divisa.is_principal && banco.cuenta_contable_id.present?
          raise CuentaNoResueltaError, 'El cheque debe salir de una cuenta bancaria activa, con chequera y en moneda funcional.'
        end

        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, "La cuenta contable del cheque #{cheque.id}")
        [cuenta, nil, false]
      end

      def resolver_cuenta_origen(linea, contexto)
        if linea.plantilla_asiento_automatico&.key == 'factura_compra_desde_recepcion'
          asignacion = contexto[:asignacion_recepcion_compra] || contexto['asignacion_recepcion_compra']
          detalle = contexto[:origen_detalle] || contexto['origen_detalle']
          unless linea.selector_key == 'mercancia_recibida_no_facturada' && asignacion.is_a?(AsignacionRecepcionCompra) &&
              asignacion.persisted? && detalle.is_a?(DetalleFactura) && asignacion.detalle_factura_id == detalle.id
            raise CuentaNoResueltaError, 'La línea requiere la asignación persistida de la recepción a esta factura.'
          end
          origen = asignacion.detalle_asiento_recepcion
          recepcion_detalle = asignacion.recepcion_compra_detalle
          posting = ContabilizacionAutomatica.find_by(evento_key: 'recepcion_compra', origen_type: 'RecepcionCompra',
            origen_id: recepcion_detalle&.recepcion_compra_id, revision: 1, estado: 'procesada')
          cuenta = CuentaContable.find_by(id: asignacion.cuenta_contable_recepcion_id, estado: true, is_control: false)
          control = cuenta&.cuenta_control
          unless posting&.procesada_historicamente? && posting.cabeza_asiento_contable&.estado? && posting.cabeza_asiento_contable&.is_validated? &&
              origen&.cabeza_asiento_contable_id == posting.cabeza_asiento_contable_id &&
              origen.rol_contable == 'mercancia_recibida_no_facturada' && origen.origen_detalle_type == 'RecepcionCompraDetalle' &&
              origen.origen_detalle_id == recepcion_detalle.id && origen.cuenta_contable_auxiliar_id == cuenta&.id &&
              origen.valor_credito.to_d == asignacion.valor_funcional.to_d && origen.valor_debito.to_d.zero? &&
              cuenta&.tipo == 'R' && cuenta.origen == 'C' && cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 2 &&
              control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La recepción no conserva una cuenta transitoria histórica única y válida.'
          end
          return [cuenta, nil, origen.cuenta_comun == true]
        end
        if linea.plantilla_asiento_automatico&.key == 'descuento_cobro_cliente'
          ajuste = contexto[:ajuste_cobro] || contexto['ajuste_cobro']
          factura = contexto[:factura_origen] || contexto['factura_origen']
          detalle = contexto[:origen_detalle] || contexto['origen_detalle']
          tercero = contexto[:tercero] || contexto['tercero']
          unless linea.selector_key == 'cuenta_por_cobrar' && ajuste.is_a?(::AjusteCobroContable) && ajuste.persisted? &&
              factura.is_a?(CabeceraFactura) && factura.persisted? && ajuste.cabecera_factura_id == factura.id &&
              tercero.is_a?(Cliente) && ajuste.cliente_id == tercero.id && factura.cliente_id == tercero.id &&
              detalle.is_a?(DetalleAsientoContable) && detalle.persisted? && ajuste.detalle_asiento_factura_id == detalle.id &&
              ajuste.cuenta_contable_documento_id == detalle.cuenta_contable_auxiliar_id
            raise CuentaNoResueltaError, 'Falta evidencia del descuento y la CxC histórica.'
          end
          posting = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_credito', origen_type: 'CabeceraFactura',
            origen_id: factura.id, revision: 1, estado: 'procesada')
          cuenta = detalle.cuenta_contable_auxiliar
          control = cuenta&.cuenta_control
          unless posting&.procesada_historicamente? && posting.cabeza_asiento_contable_id == detalle.cabeza_asiento_contable_id &&
              detalle.rol_contable == 'cuenta_por_cobrar' && detalle.tercero_type == 'Cliente' && detalle.tercero_id == tercero.id &&
              detalle.valor_debito.to_d.positive? && detalle.valor_credito.to_d.zero? && cuenta&.estado? && !cuenta.is_control &&
              cuenta.tipo == 'R' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 &&
              control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La CxC histórica del descuento no es válida.'
          end
          return [cuenta, nil, detalle.cuenta_comun]
        end
        if LineaPlantillaAsientoAutomatico::REGLAS_RETENCION.key?(linea.plantilla_asiento_automatico&.key)
          return resolver_cuenta_retencion(linea, contexto)
        end
        if LineaPlantillaAsientoAutomatico::EVENTOS_ANTICIPO.include?(linea.plantilla_asiento_automatico&.key)
          return resolver_cuenta_anticipo(linea, contexto)
        end
        if linea.plantilla_asiento_automatico&.key == 'liquidacion_tarjeta'
          evidencia = contexto[:liquidacion_tarjeta] || contexto['liquidacion_tarjeta']
          detalle = contexto[:origen_detalle] || contexto['origen_detalle']
          cuenta = detalle.is_a?(DetalleAsientoContable) && CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
          control = cuenta&.cuenta_control if cuenta
          unless evidencia.is_a?(::LiquidacionTarjeta) && evidencia.persisted? && detalle.is_a?(DetalleAsientoContable) && detalle.persisted? &&
              evidencia.detalle_asiento_origen_id == detalle.id && evidencia.cuenta_contable_puente_id == cuenta&.id &&
              detalle.rol_contable == 'medio_pago_tarjeta' && detalle.valor_debito.to_d == evidencia.bruto && detalle.valor_credito.nil? &&
              cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.grupo.to_i == 1 &&
              control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
            raise CuentaNoResueltaError, 'La cuenta transitoria no coincide con la línea histórica de tarjeta.'
          end
          return [cuenta, nil, detalle.cuenta_comun == true]
        end
        if %w[nota_credito_compra_fx nota_credito_compra_local].include?(linea.plantilla_asiento_automatico&.key)
          return resolver_cuenta_origen_nota_compra_fx(linea, contexto)
        end
        if linea.plantilla_asiento_automatico&.key == 'liquidacion_suplidor_cheque'
          return resolver_cuenta_transitoria_cheque(linea, contexto)
        end
        if %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(linea.plantilla_asiento_automatico&.key)
          return resolver_cuenta_origen_deposito(linea, contexto)
        end
        if linea.plantilla_asiento_automatico&.key == 'nota_credito_reversion_regularizacion_faltante'
          return resolver_cuenta_snapshot_reversion_faltante(linea, contexto)
        end
        if linea.plantilla_asiento_automatico&.key == 'regularizacion_faltante_compra'
          return resolver_cuenta_origen_regularizacion(linea, contexto)
        end

        if linea.plantilla_asiento_automatico&.key == 'factura_venta_costo_conduce_independiente' &&
            linea.selector_key == 'mercancia_entregada_no_facturada'
          asignacion = contexto[:asignacion_conduce_factura] || contexto['asignacion_conduce_factura']
          unless asignacion.is_a?(AsignacionConduceFactura) && asignacion.persisted? && asignacion.cuenta_contable_transitoria_id.present?
            raise CuentaNoResueltaError, "La línea #{linea.orden} requiere una asignación persistida con cuenta transitoria histórica."
          end
          return [asignacion.cuenta_contable_transitoria, nil, false]
        end

        factura = contexto[:factura_origen] || contexto['factura_origen']
        unless factura.is_a?(CabeceraFactura) && factura.persisted?
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere una factura de origen persistida."
        end

        if factura.es_apertura_auxiliar?
          doc = AperturaAuxiliarDocumento.find_by(cabecera_factura_id: factura.id)
          esperado = case linea.selector_key.to_s
          when 'cuenta_por_cobrar', 'cuenta_por_cobrar_fx' then 'cxc'
          when 'cuenta_por_pagar', 'cuenta_por_pagar_fx' then 'cxp'
          end
          detalle = doc&.apertura_contable_linea&.detalle_asiento_contable
          unless doc&.aprobado? && doc.tipo == esperado && detalle &&
              (contexto[:tercero] || contexto['tercero'])&.id.to_s == doc.entidad_id.to_s &&
              (contexto[:tercero] || contexto['tercero'])&.class&.name == doc.entidad_type
            raise CuentaNoResueltaError, 'La apertura no conserva una cuenta histórica verificable para esta entidad.'
          end
          return [detalle.cuenta_contable_auxiliar, nil, detalle.cuenta_comun]
        end

        if linea.selector_key == 'cuenta_por_pagar' && %w[pago_suplidor_cheque pago_suplidor_local_mixto].include?(linea.plantilla_asiento_automatico&.key)
          return resolver_cuenta_por_pagar_historica(linea, contexto, factura)
        end
        if linea.selector_key == 'cuenta_por_pagar_fx' && linea.plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
          return resolver_cuenta_por_pagar_fx_historica(linea, contexto, factura)
        end
        unless %w[cuenta_por_cobrar cuenta_por_cobrar_fx].include?(linea.selector_key)
          raise CuentaNoResueltaError, "El rol de cuenta de origen #{linea.selector_key} no está permitido para este evento."
        end

        contabilizacion = ContabilizacionAutomatica.find_by(
          evento_key: 'factura_venta_credito',
          origen_type: 'CabeceraFactura',
          origen_id: factura.id,
          revision: 1,
          estado: 'procesada'
        )
        asiento = contabilizacion&.cabeza_asiento_contable
        unless asiento&.persisted?
          raise CuentaNoResueltaError, "La factura #{factura.id} no tiene una contabilización de crédito procesada; no se puede liquidar CxC automáticamente."
        end

        rol_historico = linea.selector_key == 'cuenta_por_cobrar_fx' ? 'cuenta_por_cobrar' : linea.selector_key
        detalles = asiento.detalles_asientos_contables.where(rol_contable: rol_historico).to_a
        unless detalles.one? && detalles.first.valor_debito.present? && detalles.first.valor_credito.blank?
          raise CuentaNoResueltaError, "La factura #{factura.id} no tiene una única línea histórica de CxC identificable."
        end

        detalle = detalles.first
        cuenta = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        unless cuenta
          raise CuentaNoResueltaError, "La cuenta histórica de CxC de la factura #{factura.id} no existe."
        end

        [cuenta, nil, detalle.cuenta_comun]
      end

      def resolver_cuenta_retencion(linea, contexto)
        retencion = contexto[:retencion_aplicada] || contexto['retencion_aplicada']
        detalle = contexto[:origen_detalle] || contexto['origen_detalle']
        factura = contexto[:factura_origen] || contexto['factura_origen']
        tercero = contexto[:tercero] || contexto['tercero']
        unless retencion.is_a?(::RetencionAplicadaContable) && retencion.persisted? && tercero &&
            retencion.tercero_type == tercero.class.name && retencion.tercero_id == tercero.id &&
            factura.is_a?(CabeceraFactura) && factura.persisted?
          raise CuentaNoResueltaError, 'Falta evidencia verificable de la retención y su tercero.'
        end
        rol = linea.rol_contable_semantico
        if rol == 'retencion_fiscal'
          clave = "retencion_#{retencion.tipo}_#{retencion.tipo_tercero == 'cliente' ? 'cobrar' : 'pagar'}"
          config = ConfiguracionFiscal.vigente(retencion.fecha_efectiva)
          id = config&.cuentas&.fetch(clave, nil)
          cuenta = CuentaContable.find_by(id: retencion.cuenta_contable_retencion_id, estado: true, is_control: false)
          control = cuenta&.cuenta_control
          cobrar = retencion.tipo_tercero == 'cliente'
          unless id.present? && id.to_i == cuenta&.id && cuenta.tipo == 'R' && cuenta.origen == (cobrar ? 'D' : 'C') &&
              cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == (cobrar ? 1 : 2) &&
              control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La cuenta fiscal no coincide con la configuración vigente de la retención.'
          end
          return [cuenta, nil, false]
        end
        unless detalle.is_a?(DetalleAsientoContable) && detalle.persisted? && detalle.cuenta_contable_auxiliar_id == retencion.cuenta_contable_documento_id
          raise CuentaNoResueltaError, 'La cuenta del documento no coincide con el snapshot de la retención.'
        end
        if factura.es_apertura_auxiliar?
          doc = AperturaAuxiliarDocumento.find_by(cabecera_factura_id: factura.id)
          valido = doc&.aprobado? && doc.tipo == (rol == 'cuenta_por_cobrar' ? 'cxc' : 'cxp') &&
            doc.entidad_type == tercero.class.name && doc.entidad_id == tercero.id &&
            doc.apertura_contable_linea&.detalle_asiento_contable_id == detalle.id
        else
          evento = rol == 'cuenta_por_cobrar' ? 'factura_venta_credito' : 'factura_compra'
          posting = ContabilizacionAutomatica.find_by(evento_key: evento, origen_type: 'CabeceraFactura',
            origen_id: factura.id, revision: 1, estado: 'procesada')
          valido = posting&.cabeza_asiento_contable_id == detalle.cabeza_asiento_contable_id && detalle.rol_contable == rol &&
            detalle.tercero_type == tercero.class.name && detalle.tercero_id == tercero.id
        end
        cuenta = detalle.cuenta_contable_auxiliar
        control = cuenta&.cuenta_control
        cobrar = rol == 'cuenta_por_cobrar'
        unless valido && cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == (cobrar ? 'D' : 'C') &&
            cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == (cobrar ? 1 : 2) && control&.estado? &&
            control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
          raise CuentaNoResueltaError, 'No se pudo verificar la cuenta histórica del documento.'
        end
        [cuenta, nil, detalle.cuenta_comun]
      end

      def resolver_cuenta_anticipo(linea, contexto)
        anticipo = contexto[:anticipo] || contexto['anticipo']
        tercero = contexto[:tercero] || contexto['tercero']
        factura = contexto[:factura_origen] || contexto['factura_origen']
        rol = linea.rol_contable_semantico
        detalle = if %w[cuenta_por_cobrar cuenta_por_pagar].include?(rol)
          contexto[:origen_detalle] || contexto['origen_detalle']
        elsif rol.to_s.start_with?('efectivo_anticipo_')
          contexto[:efectivo_detalle] || contexto['efectivo_detalle']
        else
          contexto[:anticipo_detalle] || contexto['anticipo_detalle']
        end
        unless anticipo.is_a?(::AnticipoContable) && anticipo.persisted? && tercero &&
            anticipo.tercero_type == tercero.class.name && anticipo.tercero_id.to_s == tercero.id.to_s &&
            detalle.is_a?(DetalleAsientoContable) && detalle.persisted?
          raise CuentaNoResueltaError, 'Falta la evidencia histórica del anticipo o tercero.'
        end
        if %w[cuenta_por_cobrar cuenta_por_pagar].include?(rol)
          if factura.is_a?(CabeceraFactura) && factura.es_apertura_auxiliar?
            doc = AperturaAuxiliarDocumento.find_by(cabecera_factura_id: factura.id)
            valido = doc&.aprobado? && doc.tipo == (rol == 'cuenta_por_cobrar' ? 'cxc' : 'cxp') &&
              doc.entidad_type == tercero.class.name && doc.entidad_id.to_s == tercero.id.to_s &&
              doc.apertura_contable_linea&.detalle_asiento_contable_id == detalle.id
          else
            evento_key = rol == 'cuenta_por_cobrar' ? 'factura_venta_credito' : 'factura_compra'
            posting = ContabilizacionAutomatica.find_by(evento_key: evento_key, origen_type: 'CabeceraFactura',
              origen_id: factura&.id, revision: 1, estado: 'procesada')
            valido = factura.is_a?(CabeceraFactura) && posting&.cabeza_asiento_contable_id == detalle.cabeza_asiento_contable_id &&
              detalle.rol_contable == rol && detalle.tercero_type == tercero.class.name && detalle.tercero_id.to_s == tercero.id.to_s
          end
        elsif anticipo.nota_credito_id && rol == 'anticipo_cliente'
          posting = ContabilizacionAutomatica.find_by(evento_key: 'nota_credito_venta_contado', origen_type: 'Nota',
            origen_id: anticipo.nota_credito_id, revision: 1, estado: 'procesada')
          valido = posting&.procesada_historicamente? && posting.cabeza_asiento_contable_id == detalle.cabeza_asiento_contable_id &&
            detalle.rol_contable == 'saldo_favor_cliente' && detalle.cuenta_contable_auxiliar_id == anticipo.cuenta_contable_anticipo_id &&
            detalle.tercero_type == tercero.class.name && detalle.tercero_id.to_s == tercero.id.to_s &&
            detalle.valor_credito.to_d == anticipo.monto.to_d && detalle.valor_debito.nil?
        else
          posting = ContabilizacionAutomatica.find_by(evento_key: "anticipo_#{anticipo.tipo}", origen_type: 'AnticipoContable',
            origen_id: anticipo.id, revision: 1, estado: 'procesada')
          esperado = rol.to_s.start_with?('efectivo_') ? anticipo.cuenta_contable_efectivo_id : anticipo.cuenta_contable_anticipo_id
          valido = posting&.cabeza_asiento_contable_id == detalle.cabeza_asiento_contable_id &&
            detalle.rol_contable == rol && detalle.cuenta_contable_auxiliar_id == esperado
        end
        cuenta = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id, estado: true, is_control: false)
        control = cuenta&.cuenta_control
        unless valido && cuenta && control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
          raise CuentaNoResueltaError, 'La cuenta histórica del anticipo o documento no coincide.'
        end
        [cuenta, nil, detalle.cuenta_comun]
      end

      def resolver_cuenta_origen_nota_compra_fx(linea, contexto)
        nota = contexto[:nota_credito_compra] || contexto['nota_credito_compra']
        factura = contexto[:factura_origen] || contexto['factura_origen']
        unless nota.is_a?(NotaCreditoCompra) && nota.persisted? && factura.is_a?(CabeceraFactura) &&
            factura.persisted? && nota.cabecera_factura_id == factura.id
          raise CuentaNoResueltaError, 'La línea requiere la nota de crédito y factura FX persistidas.'
        end

        local = linea.plantilla_asiento_automatico&.key == 'nota_credito_compra_local'
        if local && linea.selector_key == 'cuenta_por_pagar' && linea.ambito == 'documento'
          desde_recepcion = factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
          contabilizacion = ContabilizacionAutomatica.find_by(evento_key: desde_recepcion ? 'factura_compra_desde_recepcion' : 'factura_compra', origen_type: 'CabeceraFactura',
            origen_id: factura.id, revision: 1, estado: 'procesada')
          asiento = contabilizacion&.cabeza_asiento_contable
          lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'cuenta_por_pagar')&.to_a || []
          origen = lineas.first
          unless contabilizacion&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? && lineas.one? &&
              origen.tercero_type == 'Suplidor' && origen.tercero_id.to_s == nota.suplidor_id.to_s &&
              origen.valor_debito.to_d.zero? && origen.valor_credito.to_d == factura.total_factura.to_d && origen.valor_credito.to_d.positive?
            raise CuentaNoResueltaError, 'La factura no conserva una CxP histórica única y verificable del suplidor.'
          end
          cuenta = CuentaContable.find_by(id: origen.cuenta_contable_auxiliar_id, estado: true, is_control: false)
          control = cuenta&.cuenta_control
          unless cuenta&.tipo == 'R' && cuenta.origen == 'C' && cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 2 &&
              control&.estado? && control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
            raise CuentaNoResueltaError, 'La cuenta histórica CxP ya no es una auxiliar activa válida.'
          end
          return [cuenta, nil, origen.cuenta_comun]
        end

        if linea.selector_key == 'cuenta_por_pagar_fx' && linea.ambito == 'documento'
          partida = PartidaCuentaPagarDivisa.find_by(cabecera_factura_id: factura.id, evento: 'factura', lado: 'credito')
          origen = partida&.detalle_asiento_contable
          posting = origen && ContabilizacionAutomatica.find_by(
            cabeza_asiento_contable_id: origen.cabeza_asiento_contable_id,
            evento_key: 'factura_compra_credito_extranjera', origen_type: 'CabeceraFactura', origen_id: factura.id,
            revision: 1, estado: 'procesada'
          )
          unless posting&.procesada_historicamente? && origen&.rol_contable == 'cuenta_por_pagar' &&
              origen.tercero_type == 'Suplidor' && origen.tercero_id.to_s == nota.suplidor_id.to_s &&
              origen.valor_credito.present? && origen.valor_debito.blank?
            raise CuentaNoResueltaError, 'No existe una línea CxP FX histórica verificable para esta factura.'
          end
          cuenta = CuentaContable.find_by(id: origen.cuenta_contable_auxiliar_id, estado: true, is_control: false)
          raise CuentaNoResueltaError, 'La cuenta auxiliar histórica de CxP ya no está activa.' unless cuenta
          return [cuenta, nil, origen.cuenta_comun]
        end

        if linea.selector_key == 'itbis_compras' && linea.ambito == 'documento'
          posting = ContabilizacionAutomatica.find_by(evento_key: local ? 'factura_compra' : 'factura_compra_credito_extranjera',
            origen_type: 'CabeceraFactura', origen_id: factura.id, revision: 1, estado: 'procesada')
          asiento = posting&.cabeza_asiento_contable
          lineas = asiento&.detalles_asientos_contables&.where(rol_contable: 'itbis_compras')&.to_a || []
          origen = lineas.first
          unless posting&.procesada_historicamente? && asiento&.estado? && asiento.is_validated? &&
              lineas.one? && origen.origen_detalle_id.nil? && origen.valor_debito.to_d.positive? && origen.valor_credito.to_d.zero?
            raise CuentaNoResueltaError, 'La compra no conserva una cuenta única de ITBIS histórico por documento.'
          end
          cuenta = CuentaContable.find_by(id: origen.cuenta_contable_auxiliar_id, estado: true, is_control: false)
          raise CuentaNoResueltaError, 'La cuenta histórica de ITBIS ya no está activa.' unless cuenta
          return [cuenta, nil, origen.cuenta_comun]
        end

        detalle_nota = contexto[:origen_detalle] || contexto['origen_detalle']
        unless detalle_nota.is_a?(DetalleNotaCreditoCompra) && detalle_nota.persisted? &&
            detalle_nota.nota_credito_compra_id == nota.id && detalle_nota.detalle_factura&.cabecera_factura_id == factura.id
          raise CuentaNoResueltaError, 'El componente requiere su detalle persistido de nota ligado a la factura origen.'
        end
        cuenta_origen = linea.selector_key.to_s
        roles_factura = [cuenta_origen]
        asignacion = detalle_nota.detalle_factura.asignacion_recepcion_compra if local
        detalles = if asignacion
          historica = asignacion.linea_inventario_historica if cuenta_origen == 'inventario'
          Array(historica)
        else
          ContabilizacionAutomatica.joins(:cabeza_asiento_contable)
          .where(evento_key: local ? 'factura_compra' : 'factura_compra_credito_extranjera', origen_type: 'CabeceraFactura', origen_id: factura.id,
            revision: 1, estado: 'procesada')
          .first&.cabeza_asiento_contable&.detalles_asientos_contables&.where(
            origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_nota.detalle_factura_id,
            rol_contable: roles_factura
          )&.to_a || []
        end
        detalles.select! do |detalle|
          (detalle.valor_debito.to_d.positive? && detalle.valor_credito.to_d.zero?) ||
            (detalle.valor_credito.to_d.positive? && detalle.valor_debito.to_d.zero?)
        end
        raise CuentaNoResueltaError, "La factura no conserva una cuenta histórica única y no ambigua de #{cuenta_origen} para el detalle #{detalle_nota.detalle_factura_id}." unless detalles.one?
        cuenta = CuentaContable.find_by(id: detalles.first.cuenta_contable_auxiliar_id, estado: true, is_control: false)
        raise CuentaNoResueltaError, 'La cuenta histórica del componente ya no está activa.' unless cuenta
        [cuenta, nil, detalles.first.cuenta_comun]
      end

      def resolver_cuenta_politica_fx(linea, contexto)
        if %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(linea.plantilla_asiento_automatico&.key)
          deposito = contexto[:deposito] || contexto['deposito']
          origen = contexto[:origen_configuracion_liquidacion_deposito] || contexto['origen_configuracion_liquidacion_deposito']
          unless deposito.is_a?(Deposito) && deposito.persisted? && origen.is_a?(OrigenConfiguracionLiquidacionDeposito) &&
              origen.persisted? && origen.configuracion_liquidacion_deposito&.publicada_at.present? &&
              origen.configuracion_liquidacion_deposito.vigente_desde <= deposito.fecha_equivalente.to_date
            raise CuentaNoResueltaError, 'La diferencia FX del depósito requiere su política de origen versionada.'
          end
          cuenta = case linea.selector_key.to_s
          when 'ganancia_realizada' then origen.cuenta_ganancia_realizada_fx
          when 'perdida_realizada' then origen.cuenta_perdida_realizada_fx
          end
          unless cuenta&.persisted? && cuenta.estado? && !cuenta.is_control && cuenta.tipo == TipoGrupo.nominal
            raise CuentaNoResueltaError, "La política FX del depósito no tiene una cuenta nominal activa para #{linea.selector_key}."
          end
          return [cuenta, nil, false]
        end
        if linea.plantilla_asiento_automatico&.key == 'revaluacion_bancaria_fx'
          conciliacion = contexto[:conciliacion_bancaria] || contexto['conciliacion_bancaria']
          politica = contexto[:politica_moneda_extranjera] || contexto['politica_moneda_extranjera']
          configuracion = politica&.configuracion_moneda_extranjera
          unless conciliacion.is_a?(ConciliacionBancaria) && conciliacion.persisted? &&
              politica.is_a?(PoliticaMonedaExtranjera) && politica.persisted? &&
              politica.evento_key == 'conciliacion_bancaria_fx' && configuracion&.publicada_at.present? &&
              configuracion.id.to_s == conciliacion.configuracion_moneda_extranjera_id.to_s
            raise CuentaNoResueltaError, 'La plantilla de revaluación requiere la política FX versionada del extracto.'
          end
          cuenta = case linea.selector_key.to_s
          when 'ganancia_no_realizada_fx' then politica.cuenta_ganancia_realizada
          when 'perdida_no_realizada_fx' then politica.cuenta_perdida_realizada
          end
          unless cuenta&.persisted? && cuenta.estado? && !cuenta.is_control && cuenta.tipo == TipoGrupo.nominal
            raise CuentaNoResueltaError, "La política FX no tiene una cuenta nominal activa para #{linea.selector_key}."
          end
          return [cuenta, nil, false]
        end

        recibo = contexto[:recibo] || contexto['recibo']
        pago = contexto[:pago_factura] || contexto['pago_factura']
        politica = contexto[:politica_moneda_extranjera] || contexto['politica_moneda_extranjera']
        configuracion = politica.configuracion_moneda_extranjera if politica.is_a?(PoliticaMonedaExtranjera)
        es_pago = linea.plantilla_asiento_automatico&.key == 'pago_suplidor_fx'
        documento = es_pago ? pago : recibo
        tipo_documento = es_pago ? PagoFactura : RecibosIngreso
        evento = es_pago ? 'pago_suplidor_fx' : 'recibo_ingreso'
        borrador = !es_pago && contexto[:recibo_fx_borrador] == true && documento.is_a?(RecibosIngreso) &&
          documento.new_record? && (contexto[:recibo_borrador] || contexto['recibo_borrador']).equal?(documento)
        unless documento.is_a?(tipo_documento) && (documento.persisted? || borrador) &&
            linea.plantilla_asiento_automatico&.key == evento && politica.is_a?(PoliticaMonedaExtranjera) && politica.persisted? &&
            politica.evento_key == evento && configuracion&.publicada_at.present? &&
            configuracion.version.to_s == contexto[:configuracion_moneda_extranjera]&.version.to_s &&
            configuracion.vigente_desde <= documento.fecha_equivalente.to_date
          raise CuentaNoResueltaError, 'La línea FX requiere la política publicada e inmutable del recibo.'
        end
        cuenta = case linea.selector_key.to_s
        when 'ganancia_realizada' then politica.cuenta_ganancia_realizada
        when 'perdida_realizada' then politica.cuenta_perdida_realizada
        end
        unless cuenta&.persisted? && cuenta.estado? && !cuenta.is_control && cuenta.tipo == TipoGrupo.nominal
          raise CuentaNoResueltaError, "La política FX no tiene una cuenta nominal activa para #{linea.selector_key}."
        end
        [cuenta, nil, false]
      end

      def resolver_cuenta_bancaria_recibo_fx(linea, contexto)
        recibo = contexto[:recibo] || contexto['recibo']
        tender = contexto[:tender_recibo_divisa] || contexto['tender_recibo_divisa']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        borrador = contexto[:recibo_fx_borrador] == true && recibo.is_a?(RecibosIngreso) && recibo.new_record? &&
          tender.is_a?(TenderReciboDivisa) && tender.new_record?
        unless linea.ambito == 'pago' && linea.importe_key == 'valor_funcional_recibido' &&
            (borrador || (recibo.is_a?(RecibosIngreso) && recibo.persisted? && tender.is_a?(TenderReciboDivisa) &&
              tender.persisted? && tender.recibos_ingreso_id == recibo.id)) && banco.is_a?(CuentaBancaria) && banco.persisted? &&
            banco.id == tender.cuenta_bancaria_id && linea.selector_key == 'banco_recibo_fx' &&
            (contexto[:origen_detalle] || contexto['origen_detalle']).is_a?(TenderReciboDivisa) &&
            (contexto[:origen_detalle] || contexto['origen_detalle']).id == tender.id
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere el banco snapshot del tender FX persistido."
        end
        unless banco.estado? && banco.divisa_id.to_s == tender.divisa_id.to_s &&
            banco.cuenta_contable_id.to_s == tender.cuenta_contable_id.to_s
          raise CuentaNoResueltaError, 'El banco debe permanecer activo y coincidir con el snapshot de cuenta y divisa del tender FX.'
        end
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, 'La cuenta contable del tender FX')
        [cuenta, nil, false]
      end

      def resolver_cuenta_bancaria_revaluacion_fx(linea, contexto)
        conciliacion = contexto[:conciliacion_bancaria] || contexto['conciliacion_bancaria']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        unless %w[banco_ganancia_revaluacion_fx banco_perdida_revaluacion_fx].include?(linea.rol_contable_semantico) &&
            linea.selector_key == 'banco_revaluacion_fx' && conciliacion.is_a?(ConciliacionBancaria) &&
            conciliacion.persisted? && banco.is_a?(CuentaBancaria) && banco.persisted? &&
            conciliacion.cuenta_bancaria_id == banco.id && banco.divisa_id == conciliacion.divisa_id &&
            banco.divisa&.estado? && !banco.divisa.is_principal &&
            conciliacion.configuracion_moneda_extranjera&.publicada_at.present?
          raise CuentaNoResueltaError, 'La revaluación requiere el banco y la divisa snapshot de la conciliación.'
        end
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, 'La cuenta contable de la revaluación FX')
        [cuenta, nil, false]
      end

      def resolver_cuenta_bancaria_tarjeta(_linea, contexto)
        evidencia = contexto[:liquidacion_tarjeta] || contexto['liquidacion_tarjeta']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        unless evidencia.is_a?(::LiquidacionTarjeta) && evidencia.persisted? && banco.is_a?(CuentaBancaria) && banco.persisted? &&
            banco.estado? && banco.divisa&.estado? && banco.divisa.is_principal && banco.divisa_id == evidencia.divisa_id &&
            banco.cuenta_contable_id == evidencia.cuenta_contable_banco_id && banco.cuenta_contable_id != evidencia.cuenta_contable_puente_id
          raise CuentaNoResueltaError, 'El banco de la liquidación no coincide con la evidencia en moneda funcional.'
        end
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, 'La cuenta bancaria de liquidación de tarjeta')
        [cuenta, nil, false]
      end

      def resolver_cuenta_bancaria_pago_mixto(linea, contexto)
        pago = contexto[:pago_factura] || contexto['pago_factura']
        evidencia = contexto[:pago_local_mixto] || contexto['pago_local_mixto']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        unless pago.is_a?(PagoFactura) && pago.persisted? && evidencia.is_a?(::PagoSuplidorLocalMixto) && evidencia.persisted? &&
            evidencia.pago_factura_id == pago.id && banco.is_a?(CuentaBancaria) && banco.persisted? &&
            evidencia.cuenta_bancaria_id == banco.id && banco.estado? && banco.divisa_id == evidencia.divisa_id &&
            banco.divisa&.estado? && banco.divisa.is_principal && banco.cuenta_contable_id == evidencia.cuenta_contable_banco_id
          raise CuentaNoResueltaError, 'El banco del pago mixto no coincide con su evidencia local.'
        end
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, 'La cuenta bancaria del pago mixto')
        raise CuentaNoResueltaError, 'El banco del pago mixto debe ser un auxiliar de activo.' unless cuenta.grupo_cuenta&.grupo.to_i == 1 && cuenta.origen == 'D'
        [cuenta, nil, false]
      end

      def resolver_cuenta_bancaria_pago_suplidor_fx(linea, contexto)
        pago = contexto[:pago_factura] || contexto['pago_factura']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        tender = contexto[:tender_input] || contexto['tender_input'] || {}
        divisa_id = tender[:divisa_id] || tender['divisa_id']
        unless linea.ambito == 'pago' && linea.importe_key == 'valor_funcional_pagado' &&
            linea.selector_key == 'banco_pago_suplidor_fx' && pago.is_a?(PagoFactura) && pago.persisted? &&
            banco.is_a?(CuentaBancaria) && banco.persisted? && banco.id.to_s == (tender[:cuenta_bancaria_id] || tender['cuenta_bancaria_id']).to_s
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere el banco FX del pago a suplidor persistido."
        end
        unless banco.estado? && banco.divisa&.estado? && !banco.divisa.is_principal &&
            banco.divisa_id.to_s == divisa_id.to_s && banco.cuenta_contable_id.present?
          raise CuentaNoResueltaError, 'El banco debe estar activo, en la misma moneda FX y tener cuenta contable propia.'
        end
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, 'La cuenta contable del pago FX a suplidor')
        raise CuentaNoResueltaError, 'La cuenta bancaria del pago FX debe pertenecer al grupo 1 de activos.' unless cuenta.grupo_cuenta&.grupo.to_i == 1

        [cuenta, nil, false]
      end

      def resolver_cuenta_transitoria_cheque(linea, contexto)
        cheque = contexto[:cheque] || contexto['cheque']
        pago = contexto[:pago_factura] || contexto['pago_factura']
        detalle = contexto[:detalle_transito_historico] || contexto['detalle_transito_historico']
        unless linea.selector_key == 'cheque_pendiente_liquidacion' && cheque.is_a?(Cheque) && cheque.persisted? &&
            cheque.estado? && cheque.estado_liquidacion == 'pendiente_liquidacion' && pago.is_a?(PagoFactura) &&
            pago.persisted? && cheque.pago_factura_id == pago.id && detalle.is_a?(DetalleAsientoContable) && detalle.persisted? &&
            detalle.rol_contable == 'pago_suplidor_cheque' && detalle.valor_credito.present? && detalle.valor_debito.nil?
          raise CuentaNoResueltaError, 'La plantilla requiere la cuenta auxiliar acreedora del cheque pendiente registrada en el asiento original del pago.'
        end
        cuenta = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        control = cuenta&.cuenta_control
        unless cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
            cuenta.grupo_cuenta&.grupo.to_i == 2 && control&.estado? && control.is_control &&
            control.id == detalle.cuenta_contable_control_id && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
          raise CuentaNoResueltaError, 'La cuenta transitoria histórica debe ser un pasivo auxiliar real activo del grupo 2.'
        end
        [cuenta, nil, detalle.cuenta_comun == true]
      end

      def resolver_cuenta_bancaria_liquidacion_cheque(linea, contexto)
        cheque = contexto[:cheque] || contexto['cheque']
        pago = contexto[:pago_factura] || contexto['pago_factura']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        unless linea.selector_key == 'banco_cheque_liquidacion' && cheque.is_a?(Cheque) && cheque.persisted? &&
            cheque.estado? && cheque.estado_liquidacion == 'pendiente_liquidacion' && pago.is_a?(PagoFactura) &&
            pago.persisted? && cheque.pago_factura_id == pago.id && banco.is_a?(CuentaBancaria) &&
            banco.persisted? && banco.id == cheque.cuenta_bancaria_id
          raise CuentaNoResueltaError, 'La plantilla requiere el banco persistido del cheque pendiente del suplidor.'
        end
        unless banco.estado? && banco.divisa&.estado? && banco.divisa.is_principal && banco.divisa_id == cheque.divisa_id
          raise CuentaNoResueltaError, 'El banco del cheque debe estar activo y usar la moneda funcional.'
        end
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, "La cuenta contable del cheque #{cheque.id}")
        unless cuenta.grupo_cuenta&.grupo.to_i == 1
          raise CuentaNoResueltaError, 'La cuenta contable del banco debe pertenecer al grupo 1 de activos.'
        end
        [cuenta, nil, false]
      end

      def resolver_cuenta_por_pagar_historica(linea, contexto, factura)
        pago = contexto[:pago_factura] || contexto['pago_factura']
        suplidor = contexto[:tercero] || contexto['tercero']
        unless pago.is_a?(PagoFactura) && pago.persisted? && factura.tipo.to_s.downcase == 'compra' &&
            condicion_credito?(factura.condicion) && factura.suplidor_id.to_s == pago.suplidor_id.to_s &&
            suplidor.is_a?(Suplidor) && suplidor.id.to_s == pago.suplidor_id.to_s
          raise CuentaNoResueltaError, 'La factura de compra debe pertenecer al suplidor del pago y ser a crédito.'
        end
        unless factura.divisa&.estado? && factura.divisa.is_principal
          raise CuentaNoResueltaError, 'Los pagos de facturas en moneda extranjera requieren su flujo de conversión específico.'
        end

        desde_recepcion = factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
        if desde_recepcion && ReversionFacturaRecepcionCompra.exists?(cabecera_factura_id: factura.id)
          raise CuentaNoResueltaError, 'La factura desde recepción fue revertida.'
        end
        contabilizaciones = ContabilizacionAutomatica.where(
          evento_key: desde_recepcion ? 'factura_compra_desde_recepcion' : 'factura_compra', origen_type: 'CabeceraFactura', origen_id: factura.id,
          revision: 1, estado: 'procesada'
        ).order(revision: :desc).to_a
        contabilizacion = contabilizaciones.first
        asiento = contabilizacion&.cabeza_asiento_contable
        raise CuentaNoResueltaError, "La factura #{factura.id} no conserva una contabilización histórica de CxP." unless asiento&.persisted?
        if desde_recepcion && !(contabilizacion.procesada_historicamente? && asiento.estado? && asiento.is_validated?)
          raise CuentaNoResueltaError, 'La factura desde recepción requiere un asiento histórico validado.'
        end
        lineas = asiento.detalles_asientos_contables.where(rol_contable: 'cuenta_por_pagar').to_a
        unless lineas.one? && lineas.first.valor_credito.present? && lineas.first.valor_debito.blank? &&
            lineas.first.tercero_type == 'Suplidor' && lineas.first.tercero_id.to_s == suplidor.id.to_s &&
            BigDecimal(lineas.first.valor_credito.to_s).round(2) == BigDecimal(factura.total_factura.to_s).round(2)
          raise CuentaNoResueltaError, "La factura #{factura.id} no tiene una única línea histórica de CxP atribuida al suplidor."
        end

        detalle = lineas.first
        cuenta = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        unless cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
            cuenta.grupo_cuenta&.grupo.to_i == 2 && cuenta.cuenta_control&.estado? && cuenta.cuenta_control.is_control
          raise CuentaNoResueltaError, "La cuenta histórica CxP de la factura #{factura.id} ya no es una auxiliar activa válida."
        end
        [cuenta, nil, detalle.cuenta_comun]
      end

      def resolver_cuenta_por_pagar_fx_historica(linea, contexto, factura)
        pago = contexto[:pago_factura] || contexto['pago_factura']
        suplidor = contexto[:tercero] || contexto['tercero']
        unless pago.is_a?(PagoFactura) && pago.persisted? && factura.tipo.to_s.casecmp('compra').zero? &&
            condicion_credito?(factura.condicion) && factura.suplidor_id.to_s == pago.suplidor_id.to_s &&
            suplidor.is_a?(Suplidor) && suplidor.id.to_s == pago.suplidor_id.to_s &&
            factura.divisa&.estado? && !factura.divisa.is_principal
          raise CuentaNoResueltaError, 'La factura debe ser una compra FX a crédito del suplidor del pago.'
        end

        partida = PartidaCuentaPagarDivisa.find_by(cabecera_factura_id: factura.id, evento: 'factura', lado: 'credito')
        detalle = partida&.detalle_asiento_contable
        contabilizacion = ContabilizacionAutomatica.find_by(
          cabeza_asiento_contable_id: detalle&.cabeza_asiento_contable_id,
          evento_key: 'factura_compra_credito_extranjera', origen_type: 'CabeceraFactura',
          origen_id: factura.id, revision: 1, estado: 'procesada'
        )
        unless partida&.evento == 'factura' && partida.lado == 'credito' && contabilizacion&.procesada_historicamente? &&
            detalle&.rol_contable.to_s == 'cuenta_por_pagar' && detalle.tercero_type == 'Suplidor' &&
            detalle.tercero_id.to_s == suplidor.id.to_s && detalle.valor_credito.present? && detalle.valor_debito.blank?
          raise CuentaNoResueltaError, "La factura FX #{factura.id} no conserva una línea histórica de CxP procesada identificable."
        end
        cuenta = CuentaContable.find_by(id: detalle.cuenta_contable_auxiliar_id)
        unless cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
            cuenta.grupo_cuenta&.grupo.to_i == 2 && cuenta.cuenta_control&.estado? && cuenta.cuenta_control.is_control
          raise CuentaNoResueltaError, "La CxP histórica de la factura #{factura.id} no conserva una auxiliar válida."
        end
        [cuenta, nil, detalle.cuenta_comun]
      end

      def resolver_cuenta_bancaria_deposito(linea, contexto)
        deposito = contexto[:deposito] || contexto['deposito']
        banco = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
        tipo_template = linea.plantilla_asiento_automatico.key.delete_prefix('deposito_').delete_prefix('fx_')
        tipo_esperado = { 'traslado_caja' => 'traslado_caja', 'cobro_vinculado' => 'cobro_vinculado', 'otro' => 'otro' }[tipo_template]
        unless linea.selector_key == 'banco_deposito' && deposito.is_a?(Deposito) && deposito.persisted? && deposito.estado? &&
            banco.is_a?(CuentaBancaria) && banco.persisted? && deposito.cuenta_bancaria_id == banco.id &&
            deposito.tipo_origen == tipo_esperado
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere la cuenta bancaria del depósito persistido y su origen esperado."
        end
        raise CuentaNoResueltaError, 'La cuenta bancaria debe usar la misma divisa del depósito.' unless banco.estado? && banco.divisa_id == deposito.divisa_id
        cuenta = banco.cuenta_contable
        validar_cuenta_bancaria_activo!(cuenta, "La cuenta contable bancaria del depósito #{deposito.id}")
        [cuenta, nil, false]
      end

      def resolver_cuenta_origen_deposito(linea, contexto)
        deposito = contexto[:deposito] || contexto['deposito']
        origen_config = contexto[:origen_configuracion_liquidacion_deposito] || contexto['origen_configuracion_liquidacion_deposito']
        cuenta_resuelta = contexto[:cuenta_contable_contrapartida_deposito] || contexto['cuenta_contable_contrapartida_deposito']
        tipo_template = linea.plantilla_asiento_automatico.key.delete_prefix('deposito_').delete_prefix('fx_')
        unless linea.selector_key == 'cuenta_contrapartida_deposito' && deposito.is_a?(Deposito) && deposito.persisted? &&
            deposito.estado? && deposito.tipo_origen == tipo_template && origen_config.is_a?(OrigenConfiguracionLiquidacionDeposito) &&
            origen_config.persisted? && origen_config.habilitado? && origen_config.tipo_origen == tipo_template &&
            origen_config.configuracion_liquidacion_deposito&.publicada_at.present? &&
            cuenta_resuelta.is_a?(CuentaContable) && cuenta_resuelta.persisted?
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere el origen contable del depósito, su configuración publicada y la cuenta snapshot resuelta."
        end
        expected_id = case origen_config.modo_contrapartida
        when 'cuenta_fija' then origen_config.cuenta_contable_id
        when 'seleccion_documento' then deposito.cuenta_contable_contrapartida_id
        when 'cuenta_origen_vinculada'
          recibo = contexto[:recibo_ingreso] || contexto['recibo_ingreso']
          tender = contexto[:tender_recibo_divisa] || contexto['tender_recibo_divisa']
          cheque = contexto[:cheque_recibido] || contexto['cheque_recibido']
          banco_destino = contexto[:cuenta_bancaria] || contexto['cuenta_bancaria']
          if cheque.is_a?(::ChequeRecibido) && cheque.persisted? && recibo.is_a?(RecibosIngreso) &&
              recibo.persisted? && recibo.estado == true && cheque.recibos_ingreso_id == recibo.id &&
              banco_destino.is_a?(CuentaBancaria) && cheque.cuenta_transitoria_id != banco_destino.cuenta_contable_id
            cheque.cuenta_transitoria_id
          else
          unless recibo.is_a?(RecibosIngreso) && recibo.persisted? && recibo.estado == true &&
              tender.is_a?(TenderReciboDivisa) && tender.persisted? && tender.recibos_ingreso_id == recibo.id &&
              tender.cuenta_contable_id.present? && banco_destino.is_a?(CuentaBancaria) &&
              tender.cuenta_contable_id.to_s != banco_destino.cuenta_contable_id.to_s
            raise CuentaNoResueltaError, 'La línea requiere un recibo FX activo y su cuenta bancaria histórica distinta al banco destino.'
          end
          tender.cuenta_contable_id
          end
        else
          raise CuentaNoResueltaError, 'El modo de contrapartida del depósito no es compatible.'
        end
        unless expected_id.present? && expected_id.to_s == cuenta_resuelta.id.to_s
          raise CuentaNoResueltaError, 'La cuenta de contrapartida no coincide con el origen explícito guardado.'
        end
        cuenta_bancaria_vinculada = CuentaBancaria.where(cuenta_contable_id: cuenta_resuelta.id)
          .or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta_resuelta.id)).exists?
        if cuenta_bancaria_vinculada && origen_config.modo_contrapartida != 'cuenta_origen_vinculada'
          raise CuentaNoResueltaError, 'Las contrapartidas que son cuentas bancarias deben procesarse como Transferencia, no como depósito.'
        end
        control = cuenta_resuelta.cuenta_control
        unless cuenta_resuelta.estado? && cuenta_resuelta.is_control == false && cuenta_resuelta.tipo == 'R' &&
            control&.estado? && control.is_control && control.id == cuenta_resuelta.cuenta_control_id && control.grupo_cuenta_id == cuenta_resuelta.grupo_cuenta_id
          raise CuentaNoResueltaError, 'La cuenta de contrapartida debe ser una cuenta auxiliar real activa con cuenta control activa.'
        end
        [cuenta_resuelta, nil, false]
      end

      def validar_cuenta_bancaria_activo!(cuenta, prefijo)
        control = cuenta&.cuenta_control
        unless cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
            cuenta.cuenta_control_id.present? && control&.estado? && control.is_control &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id && cuenta.grupo_cuenta&.grupo.to_i == 1
          raise CuentaNoResueltaError, "#{prefijo} debe ser un auxiliar activo de activo del grupo 1 con cuenta control activa."
        end
      end

      def resolver_cuenta_origen_regularizacion(linea, contexto)
        case linea.selector_key
        when 'costo_ventas_faltante'
          faltante = contexto[:faltante_inventario_valorizado] || contexto['faltante_inventario_valorizado']
          unless faltante.is_a?(FaltanteInventarioValorizado) && faltante.persisted? &&
              faltante.contabilidad_habilitada_snapshot == true && faltante.cuenta_contable_costo_ventas_id.present?
            raise CuentaNoResueltaError, "La línea #{linea.orden} requiere un faltante persistido con snapshot histórico de COGS."
          end
          cuenta = CuentaContable.find_by(id: faltante.cuenta_contable_costo_ventas_id)
          control = CuentaContable.find_by(id: faltante.cuenta_contable_costo_ventas_control_id)
          unless cuenta&.estado && !cuenta.is_control && cuenta.cuenta_control_id == control&.id &&
              control&.estado && control.is_control && cuenta.grupo_cuenta&.grupo.to_i == 5 && control.grupo_cuenta&.grupo.to_i == 5
            raise CuentaNoResueltaError, 'La cuenta COGS histórica del faltante ya no está activa o no es una auxiliar válida del grupo 5.'
          end
          [cuenta, nil, faltante.cuenta_comun_costo_ventas_snapshot == true]
        when 'inventario_compra_fuente'
          fuente = contexto[:fuente_asiento_inventario_compra] || contexto['fuente_asiento_inventario_compra']
          unless fuente.is_a?(FuenteAsientoInventarioCompra) && fuente.persisted? &&
              fuente.movimiento_inventario_valorizado&.tipo == 'compra' && fuente.movimiento_inventario_valorizado&.direccion == 'entrada'
            raise CuentaNoResueltaError, "La línea #{linea.orden} requiere una fuente contable de compra persistida."
          end
          cuenta = CuentaContable.find_by(id: fuente.cuenta_contable_auxiliar_id)
          control = CuentaContable.find_by(id: fuente.cuenta_contable_control_id)
          unless cuenta&.estado && !cuenta.is_control && cuenta.cuenta_control_id == control&.id &&
              control&.estado && control.is_control && cuenta.grupo_cuenta&.grupo.to_i == 1 && control.grupo_cuenta&.grupo.to_i == 1
            raise CuentaNoResueltaError, 'La cuenta de inventario histórica de la compra ya no está activa o no es una auxiliar válida del grupo 1.'
          end
          detalle = fuente.detalle_asiento_contable
          [cuenta, nil, detalle&.cuenta_comun == true]
        else
          raise CuentaNoResueltaError, "La cuenta origen #{linea.selector_key} no está permitida para la regularización de faltantes."
        end
      end

      def resolver_cuenta_snapshot_reversion_faltante(linea, contexto)
        reversion = contexto[:reversion_asignacion_regularizacion_faltante] || contexto['reversion_asignacion_regularizacion_faltante']
        unless reversion.is_a?(ReversionAsignacionRegularizacionFaltante) && reversion.persisted? &&
            reversion.estado == 'pendiente' && ReversionAsignacionRegularizacionFaltante::HABILITADA &&
            Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] == true &&
            Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] == true
          raise CuentaNoResueltaError, "La línea #{linea.orden} requiere una reversa parcial pendiente y autorizada."
        end

        cuenta_id, grupo, lado_esperado = case linea.selector_key.to_s
        when 'inventario' then [reversion.cuenta_contable_inventario_id, 1, 'debito']
        when 'costo_ventas' then [reversion.cuenta_contable_costo_ventas_id, 5, 'credito']
        else
          raise CuentaNoResueltaError, "El snapshot #{linea.selector_key} no está permitido para la reversa parcial."
        end
        unless linea.lado == lado_esperado
          raise CuentaNoResueltaError, "El rol #{linea.selector_key} debe ser #{lado_esperado}."
        end
        cuenta = CuentaContable.find_by(id: cuenta_id)
        control = CuentaContable.find_by(id: cuenta&.cuenta_control_id)
        unless cuenta&.estado? && cuenta.is_control == false && control&.estado? && control.is_control == true &&
            cuenta.grupo_cuenta&.grupo.to_i == grupo && control.grupo_cuenta_id == cuenta.grupo_cuenta_id
          raise CuentaNoResueltaError, "La cuenta histórica de #{linea.selector_key} ya no está activa o pertenece a otro grupo."
        end
        [cuenta, nil, false]
      end

      def condicion_credito?(condicion)
        condicion.to_s.strip.unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').casecmp('credito').zero?
      end
    end
  end
end
