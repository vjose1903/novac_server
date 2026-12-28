module Contabilidad
  module Fiscal
    class Conciliacion
      def call(periodo_fiscal_id:, mes:)
        periodo = PeriodoFiscal.find(periodo_fiscal_id)
        mes = Integer(mes.to_s, 10)
        raise Error, 'Mes inválido.' unless (1..12).cover?(mes) && periodo.rango_anual_calendario?
        desde = Date.new(periodo.fecha_inicio.year, mes, 1)
        hasta = desde.end_of_month
        config = ConfiguracionFiscal.vigente(desde)
        raise Error, 'No hay configuración fiscal vigente para el mes.' unless config
        errores, filas, ids_itbis, ids_retenciones = [], [], [], []
        fuentes = CabeceraFactura.where(tipo: %w[venta compra], fecha_equivalente: desde.beginning_of_day..hasta.end_of_day)
          .where(es_apertura_auxiliar: [false, nil], is_nota: [false, nil], pre_factura: nil, cotizacion: nil, is_adelantada: [false, nil])
          .where.not(id: ::ReemplazoFiscalElectronico.select(:factura_fiscal_id))
          .map { |d| ['CabeceraFactura', d.id] }
        fuentes.concat(Nota.where(fecha_equivalente: desde.beginning_of_day..hasta.end_of_day).map { |d| ['Nota', d.id] })
        fuentes.concat(NotaCreditoCompra.where(fecha_equivalente: desde..hasta).map { |d| ['NotaCreditoCompra', d.id] })
        retenciones = RetencionFiscal.where(fecha: desde..hasta).includes(:detalle_asiento_contable, :evidencia_fiscal).order(:id).to_a
        fuentes.concat(retenciones.map { |r| [r.evidencia_fiscal.documento_type, r.evidencia_fiscal.documento_id] })
        fuentes.uniq.sort.each do |tipo, id|
          evidencia = EvidenciaFiscal.where(documento_type: tipo, documento_id: id).order(:version).last
          unless evidencia
            errores << "#{tipo} ##{id}: falta clasificación fiscal."
            next
          end
          begin
            actual = Documento.cargar!(tipo, id)
            raise Error, 'Cambió el documento o su asiento; registre otra versión.' unless Documento.huella(actual) == evidencia.huella_documento
            config_documento = ConfiguracionFiscal.vigente(Date.iso8601(actual.fetch('fecha')))
            raise Error, 'Falta configuración fiscal de la fecha del documento.' unless config_documento
            Registro.new.send(:validar_formato!, actual, evidencia.formato, config_documento, evidencia.motivo_exclusion)
            Registro.new.send(:validar_itbis!, actual, config_documento, evidencia.detalle_itbis_ids, evidencia.datos)
            ids_itbis.concat(evidencia.detalle_itbis_ids)
            propias = retenciones.select { |r| r.evidencia_fiscal.documento_type == tipo && r.evidencia_fiscal.documento_id == id }
            propias.each do |r|
              raise Error, "Cambió el asiento de la retención ##{r.id}." unless
                Registro.snapshot_linea(r.detalle_asiento_contable) == r.linea_snapshot && r.linea_snapshot['activo'] && r.linea_snapshot['validado']
              ids_retenciones << r.detalle_asiento_contable_id
            end
            raise Error, 'Retenciones revertidas en otro mes requieren revisión de la declaración.' if
              propias.any? { |r| r.reversa_de_id && r.reversa_de.fecha < desde }
            next if evidencia.formato == 'excluido'
            fechas = propias.map(&:fecha).uniq
            raise Error, 'Hay varias fechas de retención; se requiere revisión de la declaración.' if fechas.size > 1
            fecha_doc = Date.iso8601(actual.fetch('fecha'))
            filas << { evidencia_id: evidencia.id, version: evidencia.version, documento_type: tipo, documento_id: id,
              formato: evidencia.formato, documento: actual, datos: evidencia.datos,
              fecha_retencion: fechas.first&.iso8601,
              retencion_itbis: neto(propias, 'itbis').to_s('F'), retencion_isr: neto(propias, 'isr').to_s('F'),
              codigo_isr: propias.select { |r| r.tipo == 'isr' && !r.reversa_de_id }.map(&:codigo_isr).uniq,
              retenciones: propias.map { |r| [r.id, r.linea_snapshot, r.reversa_de_id] },
              solo_retencion: fecha_doc < desde }.deep_stringify_keys if fecha_doc >= desde || propias.any?
          rescue Error, ActiveRecord::RecordNotFound => e
            errores << "#{tipo} ##{id}: #{e.message}"
          end
        end
        cuentas = config.cuentas.values.compact.map(&:to_i)
        roles = ConfiguracionFiscal::ROLES
        lineas = DetalleAsientoContable.joins(:cabeza_asiento_contable)
          .where(cabezas_asientos_contables: { periodo_fiscal_id: periodo.id, fecha_equivalente: desde..hasta, estado: true, is_validated: true })
          .where('detalles_asientos_contables.cuenta_contable_auxiliar_id IN (?) OR detalles_asientos_contables.rol_contable IN (?)',
            cuentas.presence || [0], roles).order(:id).to_a
        duplicadas = (ids_itbis + ids_retenciones).tally.select { |_id, n| n > 1 }.keys
        errores << "Líneas fiscales duplicadas: #{duplicadas.join(', ')}." if duplicadas.any?
        lineas.each do |l|
          next if ids_itbis.include?(l.id) || ids_retenciones.include?(l.id)
          errores << "Línea fiscal del mayor ##{l.id} sin evidencia asociada."
        end
        ncf_duplicados = filas.reject { |f| f['solo_retencion'] }.group_by { |f| [f['formato'], f['documento']['ncf']] }
          .select { |_k, v| v.size > 1 }
        errores << 'Existen comprobantes fiscales duplicados.' if ncf_duplicados.any?
        transiciones = ::TransicionMensualPeriodoFiscal
          .where(periodo_fiscal_id: periodo.id, accion: 'reopen_month', mes: [mes, nil]).order(:id)
          .pluck(:id, :accion, :fecha)
        consumo = filas.select do |f|
          f['formato'] == '607' && f['documento']['ncf'].start_with?('B02') &&
            BigDecimal(f['documento']['total']) < 250_000 && !f['solo_retencion']
        end
        resumen = { cantidad: consumo.size }
        %w[monto_facturado itbis_facturado isc otros_impuestos propina efectivo cheque tarjeta credito bono permuta otros].each do |k|
          resumen[k] = consumo.sum(BigDecimal('0')) { |f| BigDecimal(f['datos'].fetch(k).to_s) }.to_s('F')
        end
        { periodo_fiscal_id: periodo.id, mes: mes, desde: desde.iso8601, hasta: hasta.iso8601,
          configuracion_id: config.id, rnc: config.rnc, presenta_606: config.presenta_606, presenta_607: config.presenta_607,
          filas: filas, resumen_consumo: resumen, mayor: lineas.map { |l| Registro.snapshot_linea(l) }, transiciones: transiciones,
          errores: errores }.deep_stringify_keys
      rescue ArgumentError, Date::Error
        raise Error, 'Periodo o mes inválido.'
      end

      private

      def neto(retenciones, tipo)
        retenciones.select { |r| r.tipo == tipo }.sum(BigDecimal('0')) { |r| r.reversa_de_id ? -r.monto : r.monto }
      end
    end
  end
end
