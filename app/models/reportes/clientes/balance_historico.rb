module Reportes
  module Clientes
    module BalanceHistorico
      extend self

      def get_balance_cliente_historico(params)
        cliente_id = params[:cliente_id]
        desde = params[:desde]
        hasta = params[:hasta] || params[:desde]

        return { body: [], totalizacion: { balance: 0, facturado: 0, pagado: 0 }, sub_t: 'Cliente inactivo' } unless Cliente.where(id: cliente_id, estado: true).exists?

        fecha_desde = Date.parse(desde).beginning_of_day
        fecha_hasta = Date.parse(hasta).end_of_day
        query = {
          'cliente_id' => cliente_id,
          'fecha_equivalente' => fecha_desde..fecha_hasta,
          'tipo' => 'venta',
          'condicion' => 'Crédito',
          'estado' => true,
          'is_nota' => false
        }

        facturas_detalle = []
        total_facturado = 0
        total_pagado = 0
        total_balance = 0

        facturas = CabeceraFactura.joins(:cliente).includes(:divisa).where(query).where(clientes: { estado: true }).where(Reportes::Shared::CommonHelpers.external_invoice_filter_sql(params)).order('fecha_equivalente ASC').to_a
        factura_ids = facturas.map(&:id)

        pagos_por_factura = if factura_ids.empty?
          {}
        else
          DetalleRecibo.joins(:recibos_ingreso)
                       .where(cabecera_factura_id: factura_ids)
                       .where('recibos_ingresos.fecha_equivalente <= ?', fecha_hasta)
                       .where(recibos_ingresos: { estado: true })
                       .group(:cabecera_factura_id)
                       .sum(:deposito)
        end

        notas_por_factura = if factura_ids.empty?
          {}
        else
          FacturaAplicada.joins(:nota)
                         .where(cabecera_factura_id: factura_ids)
                         .where('notas.fecha_equivalente <= ?', fecha_hasta)
                         .where(notas: { estado: true })
                         .where(tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica])
                         .group(:cabecera_factura_id)
                         .sum(:total)
        end

        facturas.each do |factura|
          # Los importes de facturas extranjeras están en otra unidad monetaria.
          # Solo el subledger verificado puede presentarlos en la sección FX; nunca
          # se agregan a los totales funcionales legacy.
          next if factura_moneda_extranjera_o_ambigua?(factura)

          pagos_recibos = pagos_por_factura[factura.id] || 0
          notas_credito = notas_por_factura[factura.id] || 0

          total_pagos_factura = pagos_recibos + notas_credito
          balance_factura = factura.total_factura - total_pagos_factura

          total_facturado += factura.total_factura
          total_pagado += total_pagos_factura
          total_balance += balance_factura

          facturas_detalle << {
            numero_documento: factura.numero_comprobante,
            fecha_equivalente: factura.fecha_equivalente,
            total_factura: factura.total_factura,
            total_pagado: total_pagos_factura,
            balance_pendiente: balance_factura
          }
        end

        cliente = Cliente.find_by_id(cliente_id)
        cliente_nombre = cliente ? cliente.nombre_completo : 'Cliente no encontrado'
        fx = Contabilidad::MonedaExtranjera::CuentasCobrarDivisas.new.detalle_cliente(
          cliente_id: cliente_id,
          as_of: fecha_hasta.to_date.iso8601,
          page: 1,
          per_page: Contabilidad::MonedaExtranjera::CuentasCobrarDivisas::MAX_PER_PAGE
        )
        bloqueos_fx = (fx[:bloqueos_fx] || []).map(&:deep_dup)
        facturas.select { |factura| factura_moneda_extranjera_o_ambigua?(factura) }.each do |factura|
          bloqueo_existente = bloqueos_fx.find do |bloqueo|
            Array(bloqueo[:documentos]).any? { |documento| documento[:id].to_i == factura.id }
          end
          if bloqueo_existente
            documento = bloqueo_existente[:documentos].find { |item| item[:id].to_i == factura.id }
            documento.merge!(identidad_fx(factura))
            next
          end
          next if snapshot_fx_completo?(factura) && PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: factura.id, evento: 'factura')

          bloqueos_fx << {
            codigo: 'factura_fx_sin_evidencia_historica',
            mensaje: 'Factura extranjera excluida de los totales funcionales porque no conserva snapshot y partida CxC verificables.',
            documentos: [identidad_fx(factura)]
          }
        end
        sub_titulo = "Cliente: #{cliente_nombre}, "
        sub_titulo += desde == hasta ? "Fecha: #{formatearFecha(desde, TipoFecha.sin_hora)}" : "Desde: #{formatearFecha(desde, TipoFecha.sin_hora)}, Hasta: #{formatearFecha(hasta, TipoFecha.sin_hora)}"

        {
          body: facturas_detalle,
          totalizacion: { balance: total_balance, facturado: total_facturado, pagado: total_pagado },
          saldos_por_divisa: fx[:saldos_por_divisa],
          facturas_fx: fx[:facturas_fx],
          bloqueos_fx: bloqueos_fx,
          as_of_fx: fx[:as_of],
          moneda_funcional: fx[:moneda_funcional],
          sub_t: sub_titulo
        }
      end

      def factura_moneda_extranjera_o_ambigua?(factura)
        divisa_funcional_snapshot = factura.divisa_funcional_codigo_snapshot.to_s.upcase
        codigo_snapshot = factura.divisa_codigo_snapshot.to_s.upcase
        tasa_no_funcional = factura.tasa_aplicada.present? && factura.tasa_aplicada.to_d != BigDecimal('1')
        snapshot_indica_fx = factura.configuracion_moneda_extranjera_id.present? || factura.fuente_tasa_fx.present? ||
          tasa_no_funcional ||
          (codigo_snapshot.present? && divisa_funcional_snapshot.present? && codigo_snapshot != divisa_funcional_snapshot) ||
          (factura.divisa.nil? && codigo_snapshot.present?)
        return true if snapshot_indica_fx && (factura.divisa.nil? || factura.divisa.is_principal)
        return !factura.divisa.is_principal if factura.divisa

        snapshot_indica_fx
      end

      def snapshot_fx_completo?(factura)
        factura.divisa.present? && !factura.divisa.is_principal &&
          factura.configuracion_moneda_extranjera_id.present? && factura.configuracion_moneda_extranjera_version.present? &&
          factura.divisa_codigo_snapshot.present? && factura.tasa_aplicada.to_d.positive? &&
          factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente&.to_date &&
          factura.total_divisa_decimal.present? && factura.total_funcional_decimal.present?
      end

      def codigo_divisa_factura(factura)
        factura.divisa_codigo_snapshot.presence || factura.divisa&.code.presence || factura.divisa&.simbolo.presence || factura.divisa&.nombre || 'Divisa desconocida'
      end

      def identidad_fx(factura)
        {
          id: factura.id,
          numero_documento: factura.numero_comprobante.presence || factura.numero_factura.to_s,
          fecha_equivalente: factura.fecha_equivalente&.to_date&.iso8601,
          divisa_id: factura.divisa_id,
          divisa_codigo: codigo_divisa_factura(factura),
          divisa_nombre: factura.divisa&.nombre
        }
      end

      alias call get_balance_cliente_historico
    end
  end
end
