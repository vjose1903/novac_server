module Reportes
  module Clientes
    module CuentasCobrar
      extend self

      PORCENTAJE_MORA_DEFECTO = BigDecimal('2')

      # Valida porcentaje_mora solo cuando el reporte calcula mora (por_cliente con include_mora).
      # Devuelve nil si es válido o un Response 409 controlado.
      def validar_mora_cxc(params)
        return nil unless calcula_mora?(params)

        # Con mora deshabilitada (Firebase) el reporte no acepta include_mora; sin certeza de la configuracion => 503.
        error_configuracion = MoraConfiguracion.verificar_reporte(params[:empresa_id])
        return error_configuracion if error_configuracion

        return nil if porcentaje_mora_cxc(params)

        Response.new.tap do |res|
          res.add_msg('El porcentaje de mora no es válido (permitidos: 0, 1, 1.5 y 2).')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          res.set_data({ codigo: 'porcentaje_mora_invalido' })
        end
      end

      def calcula_mora?(params)
        params[:tipo] == Report::CxC.por_cliente && !params[:include_mora].nil? && params[:include_mora].to_s.to_boolean
      end

      # Porcentaje mensual del reporte: ausente => 2; fuera de PORCENTAJES_PERMITIDOS => nil.
      def porcentaje_mora_cxc(params)
        raw = params[:porcentaje_mora]
        return PORCENTAJE_MORA_DEFECTO if raw.nil? || raw.to_s.strip.empty?

        porcentaje = DetalleRecibo.monto_decimal(raw)
        porcentaje && CobroValidator::PORCENTAJES_PERMITIDOS.include?(porcentaje) ? porcentaje : nil
      end

      def get_cuentas_cobrar(params)
        current_user = get_current_user
        has_permiso_pre_venta = current_user.verificateHasPermiso('pre_venta').status_valid

        tipo = params[:tipo]
        cliente_id = params[:cliente_id]
        include_pagadas = params[:include_pagadas].nil? ? false : params[:include_pagadas].to_boolean
        # La mora solo se calcula en por_cliente (es el único tipo que expone fecha_vencimiento y pagos por factura).
        calcular_mora = calcula_mora?(params)
        porcentaje_mora = calcular_mora ? porcentaje_mora_cxc(params) : nil
        raise ArgumentError, 'porcentaje_mora inválido' if calcular_mora && porcentaje_mora.nil?
        fecha_calculo_mora = Date.current
        desde = params[:desde]
        hasta = params[:hasta] || params[:desde]
        antiguedad_columns = parse_antiguedad_columns(params)
        bucket_where_sql = build_antiguedad_filter_where(antiguedad_columns)

        fecha_desde = Date.parse(desde).beginning_of_day
        fecha_hasta = Date.parse(hasta).end_of_day

        query = {
          'cabecera_facturas.tipo' => has_permiso_pre_venta ? %w[venta pre_venta] : ['venta'],
          'cabecera_facturas.estado' => true,
          'cabecera_facturas.fecha_equivalente' => fecha_desde..fecha_hasta
        }
        query['cabecera_facturas.cliente_id'] = cliente_id if cliente_id.present?

        cliente_nombre = "clientes.nombre || ' ' || clientes.apellido AS cliente_nombre"

        base_select = "#{cliente_nombre}, clientes.id"
        bucket_selects = antiguedad_bucket_selects(antiguedad_columns, tipo)

        select_ = if tipo == Report::CxC.agrupado
          "#{base_select}, sum(cabecera_facturas.total_factura) as total_factura, " \
          "sum(cabecera_facturas.balance) as total_pendiente, " \
          "#{bucket_selects.join(', ')}"
        elsif tipo == Report::CxC.por_cliente
          "#{base_select}, cabecera_facturas.fecha_equivalente, cabecera_facturas.id, " \
          "cabecera_facturas.numero_comprobante, cabecera_facturas.tipo, cabecera_facturas.numero_factura, " \
          "cabecera_facturas.total_factura, cabecera_facturas.fecha_vencimiento, cabecera_facturas.condicion, " \
          "cabecera_facturas.balance as total_pendiente"
        else
          "#{base_select}, cabecera_facturas.fecha_equivalente, cabecera_facturas.id, " \
          "cabecera_facturas.numero_comprobante, cabecera_facturas.tipo, cabecera_facturas.numero_factura, " \
          "cabecera_facturas.total_factura, cabecera_facturas.balance as total_pendiente, " \
          "#{bucket_selects.join(', ')}"
        end

        joins_ = 'INNER JOIN clientes ON cabecera_facturas.cliente_id = clientes.id'

        if calcular_mora
          joins_ += <<-SQL
            LEFT JOIN (
              SELECT
                dr.cabecera_factura_id,
                jsonb_agg(
                  jsonb_build_object(
                    'id', ri.id,
                    'fecha_equivalente', ri.fecha_equivalente,
                    'deposito', dr.deposito,
                    'mora', dr.mora
                  )
                ) as pagos_array
              FROM detalle_recibos dr
              INNER JOIN recibos_ingresos ri ON ri.id = dr.recibos_ingreso_id
              GROUP BY dr.cabecera_factura_id
            ) AS pagos_agrupados ON pagos_agrupados.cabecera_factura_id = cabecera_facturas.id
          SQL

          select_ += ', pagos_agrupados.pagos_array as pagos'
        end

        group_by = case tipo
        when Report::CxC.agrupado
          'clientes.id, clientes.nombre, clientes.apellido'
        when Report::CxC.detallado
          'cabecera_facturas.id, clientes.id, clientes.nombre, clientes.apellido'
        when Report::CxC.por_cliente
          calcular_mora ? 'cabecera_facturas.id, clientes.id, clientes.nombre, clientes.apellido, pagos_agrupados.pagos_array' :
            'cabecera_facturas.id, clientes.id, clientes.nombre, clientes.apellido'
        else
          ''
        end

        facturas_pagadas_where = include_pagadas ? '' : 'cabecera_facturas.balance >= 1 AND cabecera_facturas.pagada = false'
        order_by = tipo == Report::CxC.agrupado ? '' : 'cabecera_facturas.fecha_equivalente ASC'

        facturas = CabeceraFactura.joins(joins_)
                                  .select(select_)
                                  .where(query)
                                  .where(facturas_pagadas_where)
                                  .where(bucket_where_sql)
                                  .where(clientes: { estado: true })
                                  .where(Reportes::Shared::CommonHelpers.external_invoice_filter_sql(params))
                                  .group(group_by)
                                  .order(order_by)

        total_facturado = BigDecimal('0')
        total_pendiente = BigDecimal('0')
        total_mora = BigDecimal('0')
        total_general = BigDecimal('0')

        cuentas = facturas.map do |cf|
          cabeza = cf.attributes
          total_facturado += BigDecimal((cabeza['total_factura'] || 0).to_s)
          total_pendiente += BigDecimal((cabeza['total_pendiente'] || 0).to_s)

          cabeza['tipo_documento'] = cabeza['tipo'] == 'venta' ? 'Factura' : 'Pre-venta'
          if tipo != Report::CxC.agrupado
            cabeza['numero_documento'] = cabeza['tipo'] == 'venta' ? cabeza['numero_comprobante'] : ("%08d" % cabeza['numero_factura'].to_s)
          end
          cabeza = sustituir_monto(cabeza, antiguedad_columns) if tipo == Report::CxC.detallado
          cabeza['pagos'] = (cabeza['pagos'] || []).reject(&:nil?)
          if calcular_mora
            mora, calculado = mora_factura(cabeza, porcentaje_mora, fecha_calculo_mora)
            cabeza['total_mora'] = mora.to_f
            cabeza['total_calculado'] = calculado.to_f
            total_mora += mora
            total_general += calculado
          end
          cabeza
        end

        cuentas.sort_by! { |item| -item['total_pendiente'].to_f } if tipo == Report::CxC.agrupado

        sub_titulo = cliente_id.present? ? "Cliente: #{Reportes::Shared::CommonHelpers.buscar_cliente({ cliente_id: cliente_id }.with_indifferent_access, ['nombre'])['nombre']}, " : ''
        sub_titulo += "Desde: #{formatearFecha(params['desde'], TipoFecha.sin_hora)}, Hasta: #{formatearFecha(params['hasta'], TipoFecha.sin_hora)}"

        if calcular_mora
          sub_titulo += ", Mora #{porcentaje_mora.to_s('F').sub(/\.0\z/, '')}% calculada al #{fecha_calculo_mora.strftime('%d/%m/%Y')} con el balance actual"
        end

        totalizacion = { bruto: 0, descuento: 0, itbis: 0, total: total_pendiente.round(2, BigDecimal::ROUND_HALF_UP).to_f, devuelto: 0, facturado: total_facturado.round(2, BigDecimal::ROUND_HALF_UP).to_f }
        totalizacion.merge!(mora: total_mora.round(2).to_f, total_general: total_general.round(2).to_f) if calcular_mora

        resultado = {
          body: cuentas,
          totalizacion: totalizacion,
          sub_t: sub_titulo
        }
        # Valores reales con los que el servidor calculo la mora (el cliente no debe inferirlos de lo que pidio ni de su reloj).
        # Solo en reportes con mora; se agregan a la respuesta sin cambiar el resto de la estructura.
        resultado[:mora_reporte] = { porcentaje_mora: porcentaje_mora.to_f, fecha_calculo_mora: fecha_calculo_mora.iso8601 } if calcular_mora
        resultado
      end

      alias call get_cuentas_cobrar

      # Mora de una factura del reporte con el calculador autoritativo (BigDecimal). Devuelve [mora, balance + mora].
      # Balance <= 0, vencimiento nulo/inválido, pagos nulos o fechas inválidas no generan mora ni excepción.
      def mora_factura(cabeza, porcentaje, fecha_calculo)
        balance = DetalleRecibo.monto_decimal(cabeza['total_pendiente']) || BigDecimal('0')
        mora = MoraCalculator.call(
          balance: balance, fecha_vencimiento: cabeza['fecha_vencimiento'], porcentaje: porcentaje,
          pagos: cabeza['pagos'], fecha_calculo: fecha_calculo
        ).mora
        [mora, (balance + mora).round(2, BigDecimal::ROUND_HALF_UP)]
      end

      def sustituir_monto(detalle, columnas_antiguedad = nil)
        columnas_antiguedad ||= antiguedad_bucket_keys
        columnas_antiguedad.each do |item|
          detalle[item] = detalle[item] >= 1 ? detalle['numero_documento'] : 0
        end
        detalle
      end

      def sustituirMonto(detalle, columnas_antiguedad = nil)
        sustituir_monto(detalle, columnas_antiguedad)
      end

      def antiguedad_bucket_definitions
        {
          'cero_to_treinta' => {
            aliases: %w[cero_to_treinta 0_30 0-30 0a30 0to30],
            condition: "trunc(((current_date - cabecera_facturas.fecha_equivalente::date))/30) = 0"
          },
          'treinta_uno_to_sesenta' => {
            aliases: %w[treinta_uno_to_sesenta 31_60 31-60 31a60 31to60],
            condition: "trunc(((current_date - cabecera_facturas.fecha_equivalente::date))/30) = 1"
          },
          'sesenta_uno_to_noventa' => {
            aliases: %w[sesenta_uno_to_noventa 61_90 61-90 61a90 61to90],
            condition: "trunc(((current_date - cabecera_facturas.fecha_equivalente::date))/30) = 2"
          },
          'noventa_uno_to_more' => {
            aliases: %w[noventa_uno_to_more 90_mas 90+ 91+ mayor_90 mayor_a_90 mas_de_90 over_90],
            condition: "trunc(((current_date - cabecera_facturas.fecha_equivalente::date))/30) >= 3"
          }
        }
      end

      def antiguedad_bucket_keys
        antiguedad_bucket_definitions.keys
      end

      def parse_antiguedad_columns(params)
        raw_columns = params[:columnas_antiguedad] || params[:antiguedad_columns] || params[:antiguedad]
        return antiguedad_bucket_keys if raw_columns.blank?

        selected_columns = Array(raw_columns)
                           .flat_map { |value| value.to_s.split(',') }
                           .map { |value| normalize_antiguedad_bucket(value) }
                           .compact
                           .uniq

        selected_columns.present? ? selected_columns : antiguedad_bucket_keys
      end

      def normalize_antiguedad_bucket(value)
        value_normalized = value.to_s.strip.downcase
        return nil if value_normalized.blank?

        antiguedad_bucket_definitions.each do |key, definition|
          return key if definition[:aliases].include?(value_normalized)
        end

        nil
      end

      def antiguedad_bucket_selects(columnas_antiguedad, tipo)
        columnas_antiguedad.map do |column|
          condition = antiguedad_bucket_definitions[column][:condition]
          prefix = tipo == Report::CxC.agrupado ? 'sum' : nil
          expression = "case when #{condition} then cabecera_facturas.balance else 0 end"
          prefix ? "#{prefix}(#{expression}) as #{column}" : "#{expression} as #{column}"
        end
      end

      def build_antiguedad_filter_where(columnas_antiguedad)
        columnas_antiguedad.map { |column| "(#{antiguedad_bucket_definitions[column][:condition]})" }.join(' OR ')
      end
    end
  end
end
