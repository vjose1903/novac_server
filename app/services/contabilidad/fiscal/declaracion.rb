require 'bigdecimal'

module Contabilidad
  module Fiscal
    class Declaracion
      def crear!(periodo_fiscal_id:, mes:, actor:)
        raise Error, 'Se requiere un usuario.' unless actor
        DeclaracionFiscal.transaction(isolation: :repeatable_read) do
          AdvisoryLock.acquire!('registro-fiscal')
          snapshot = Conciliacion.new.call(periodo_fiscal_id: periodo_fiscal_id, mes: mes)
          raise Error, snapshot['errores'].join(' ') if snapshot['errores'].any?
          huella = Documento.huella(snapshot)
          versiones = DeclaracionFiscal.where(periodo_fiscal_id: periodo_fiscal_id, mes: snapshot['mes'])
          ultima = versiones.order(:version).last
          next ultima if ultima && ultima.huella == huella
          DeclaracionFiscal.create!(periodo_fiscal_id: periodo_fiscal_id, mes: snapshot['mes'],
            configuracion_fiscal_id: snapshot['configuracion_id'], version: (ultima&.version || 0) + 1,
            snapshot: snapshot, huella: huella, actor: actor)
        end
      end

      def vigente?(declaracion)
        actual = Conciliacion.new.call(periodo_fiscal_id: declaracion.periodo_fiscal_id, mes: declaracion.mes)
        actual['errores'].empty? && Documento.huella(actual) == declaracion.huella
      rescue Error, ActiveRecord::RecordNotFound
        false
      end

      def exportar!(declaracion:, formato:)
        raise Error, 'La declaración cambió; genere una nueva versión.' unless vigente?(declaracion)
        archivo_historico!(declaracion: declaracion, formato: formato)
      end

      # Reconstruye el archivo exacto de la versión guardada, incluso tras una reapertura.
      def archivo_historico!(declaracion:, formato:)
        raise Error, 'Formato inválido.' unless %w[606 607].include?(formato)
        snapshot = declaracion.snapshot
        raise Error, 'El régimen no presenta este formato.' unless snapshot["presenta_#{formato}"]
        filas = snapshot.fetch('filas').select { |f| f['formato'] == formato }
        if formato == '607'
          filas = filas.reject do |f|
            f['documento']['ncf'].start_with?('B02') && BigDecimal(f['documento']['total']) < 250_000 &&
              !f['solo_retencion']
          end
        end
        raise Error, 'Sin operaciones: presente el formato en cero en la Oficina Virtual.' if filas.empty?
        raise Error, 'Demasiados registros para el formato.' if filas.size > 65_000
        periodo = snapshot.fetch('desde')[0, 7].delete('-')
        lineas = filas.map { |f| formato == '606' ? fila_606(f) : fila_607(f) }
        nombre = "DGII_F_#{formato}_#{snapshot.fetch('rnc')}_#{periodo}.TXT"
        ["#{formato}|#{snapshot.fetch('rnc')}|#{periodo}|#{lineas.size}\r\n" + lineas.map { |l| l.join('|') }.join("\r\n") + "\r\n", nombre]
      end

      private

      def dinero(v)
        n = BigDecimal(v.to_s)
        format('%.2f', n)
      end

      def fecha(v)
        v.present? ? Date.iso8601(v.to_s).strftime('%Y%m%d') : ''
      end

      def monto(d, k)
        dinero(d.fetch(k))
      end

      def fila_606(f)
        d, doc = f.fetch('datos'), f.fetch('documento')
        monto_base = BigDecimal(d.fetch('servicios').to_s) + BigDecimal(d.fetch('bienes').to_s)
        itbis_adelantar = BigDecimal(d.fetch('itbis_facturado').to_s) - BigDecimal(d.fetch('itbis_costo').to_s)
        codigos = f.fetch('codigo_isr').compact.map(&:to_s).uniq
        raise Error, 'Existen tipos de retención ISR incompatibles.' if codigos.size > 1
        pago = f['fecha_retencion'].presence || d['fecha_pago']
        [d['id_fiscal'], d['tipo_id'], d['tipo_bien'], doc['ncf'], doc['ncf_modificado'],
          fecha(doc['fecha']), fecha(pago), monto(d, 'servicios'), monto(d, 'bienes'), dinero(monto_base),
          monto(d, 'itbis_facturado'), dinero(f['retencion_itbis']), monto(d, 'itbis_proporcional'),
          monto(d, 'itbis_costo'), dinero(itbis_adelantar), monto(d, 'itbis_percibido'), codigos.first,
          dinero(f['retencion_isr']), monto(d, 'isr_percibido'), monto(d, 'isc'), monto(d, 'otros_impuestos'),
          monto(d, 'propina'), d['forma_pago']]
      end

      def fila_607(f)
        d, doc = f.fetch('datos'), f.fetch('documento')
        [d['id_fiscal'], d['tipo_id'], doc['ncf'], doc['ncf_modificado'], d['tipo_ingreso'],
          fecha(doc['fecha']), fecha(f['fecha_retencion']), monto(d, 'monto_facturado'),
          monto(d, 'itbis_facturado'), dinero(f['retencion_itbis']), monto(d, 'itbis_percibido'),
          dinero(f['retencion_isr']), monto(d, 'isr_percibido'), monto(d, 'isc'), monto(d, 'otros_impuestos'),
          monto(d, 'propina'), *%w[efectivo cheque tarjeta credito bono permuta otros].map { |k| monto(d, k) }]
      end
    end
  end
end
