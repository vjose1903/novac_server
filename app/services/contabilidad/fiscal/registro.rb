require 'bigdecimal'

module Contabilidad
  module Fiscal
    class Registro
      CAMPOS_606 = %w[tipo_bien servicios bienes itbis_facturado itbis_proporcional itbis_costo itbis_percibido isr_percibido isc otros_impuestos propina forma_pago].freeze
      CAMPOS_607 = %w[tipo_ingreso monto_facturado itbis_facturado itbis_percibido isr_percibido isc otros_impuestos propina efectivo cheque tarjeta credito bono permuta otros].freeze
      MONTO_606 = (CAMPOS_606 - %w[tipo_bien forma_pago]).freeze
      MONTO_607 = (CAMPOS_607 - %w[tipo_ingreso]).freeze

      def configurar!(atributos:, actor:)
        raise Error, 'Se requiere un usuario.' unless actor
        ConfiguracionFiscal.transaction do
          lock!
          fecha = Date.iso8601(atributos.fetch(:vigente_desde).to_s)
          raise Error, 'La vigencia debe comenzar el primer día de un mes.' unless fecha.day == 1
          ultima = ConfiguracionFiscal.order(:version).last
          raise Error, 'La vigencia debe ser posterior a la última versión.' if ultima && fecha <= ultima.vigente_desde
          ConfiguracionFiscal.create!(atributos.merge(vigente_desde: fecha, version: (ultima&.version || 0) + 1, actor: actor))
        end
      rescue Date::Error, KeyError => e
        raise Error, e.message
      end

      def registrar!(atributos:, actor:)
        raise Error, 'Se requiere un usuario.' unless actor
        EvidenciaFiscal.transaction do
          lock!
          tipo, id = atributos.values_at(:documento_type, :documento_id)
          if tipo == 'CabeceraFactura' && (::ReemplazoFiscalElectronico.where(factura_origen_id: id, estado: 'pendiente').exists? ||
              ::ReemplazoFiscalElectronico.exists?(factura_fiscal_id: id))
            raise Error, 'Resuelva el reemplazo antes de clasificar el documento económico.'
          end
          snapshot = Documento.cargar!(tipo, id)
          PeriodoFiscal.with_open_period_for!(snapshot.fetch('fecha'))
          config = ConfiguracionFiscal.vigente(Date.iso8601(snapshot.fetch('fecha')))
          raise Error, 'Configure primero el régimen fiscal vigente.' unless config
          formato = atributos[:formato].to_s
          validar_formato!(snapshot, formato, config, atributos[:motivo_exclusion])
          datos = (atributos[:datos] || {}).to_h.deep_stringify_keys
          ids = Array(atributos[:detalle_itbis_ids]).map { |v| Integer(v.to_s, 10) }.uniq.sort
          validar_datos!(snapshot, formato, datos)
          validar_itbis!(snapshot, config, ids, datos)
          anterior = EvidenciaFiscal.where(documento_type: tipo, documento_id: id).order(:version).last
          huella = Documento.huella(snapshot)
          if anterior && anterior.huella_documento == huella && anterior.formato == formato &&
            anterior.datos == datos && anterior.detalle_itbis_ids == ids && anterior.motivo_exclusion == atributos[:motivo_exclusion]
            next anterior
          end
          EvidenciaFiscal.create!(documento_type: tipo, documento_id: id, version: (anterior&.version || 0) + 1,
            formato: formato, datos: datos, detalle_itbis_ids: ids, motivo_exclusion: atributos[:motivo_exclusion],
            documento_snapshot: snapshot, huella_documento: huella, actor: actor)
        end
      rescue ArgumentError, Date::Error, PeriodoFiscal::PeriodoCerradoError => e
        raise Error, e.message
      end

      def retener!(atributos:, actor:, reversa_de: nil)
        raise Error, 'Se requiere un usuario.' unless actor
        RetencionFiscal.transaction do
          lock!
          original = reversa_de && RetencionFiscal.lock.find(reversa_de)
          if original
            raise Error, 'La retención ya fue revertida o es una reversa.' if original.reversa_de_id || original.reversa
            if ContabilizacionAutomatica.exists?(cabeza_asiento_contable_id: original.detalle_asiento_contable.cabeza_asiento_contable_id)
              raise Error, 'Revierta la retención desde su aplicación contable.'
            end
            evidencia = original.evidencia_fiscal
            tipo, codigo, monto = original.tipo, original.codigo_isr, original.monto
            raise Error, 'Indique el motivo de la reversa.' if atributos[:motivo].blank?
          else
            evidencia = EvidenciaFiscal.find(atributos.fetch(:evidencia_fiscal_id))
            ultima = EvidenciaFiscal.where(documento_type: evidencia.documento_type, documento_id: evidencia.documento_id).order(:version).last
            raise Error, 'La evidencia fue reemplazada; utilice la versión vigente.' unless ultima&.id == evidencia.id
            actual = Documento.cargar!(evidencia.documento_type, evidencia.documento_id)
            raise Error, 'El documento cambió; registre su evidencia antes de retener.' unless Documento.huella(actual) == evidencia.huella_documento
            tipo, codigo = atributos.values_at(:tipo, :codigo_isr)
            monto = decimal!(atributos[:monto])
            existentes = RetencionFiscal.joins(:evidencia_fiscal).where(evidencias_fiscales: {
              documento_type: evidencia.documento_type, documento_id: evidencia.documento_id }, tipo: tipo, reversa_de_id: nil)
            if existentes.where.not(id: RetencionFiscal.where.not(reversa_de_id: nil).select(:reversa_de_id)).exists?
              raise Error, 'Ya existe una retención activa de este tipo para el documento.'
            end
          end
          fecha = Date.iso8601(atributos.fetch(:fecha).to_s)
          PeriodoFiscal.with_open_period_for!(fecha)
          raise Error, 'Tipo o importe de retención inválido.' unless %w[itbis isr].include?(tipo) && monto.positive?
          raise Error, 'No se admiten retenciones para una nota o exclusión.' if evidencia.formato == 'excluido' || evidencia.documento_snapshot['nota']
          raise Error, 'La retención debe ser posterior o simultánea al documento.' if fecha < Date.iso8601(evidencia.documento_snapshot.fetch('fecha'))
          config = ConfiguracionFiscal.vigente(fecha)
          direccion = evidencia.documento_snapshot['tipo'] == 'compra' ? 'pagar' : 'cobrar'
          cuenta_id = config&.cuentas&.fetch("retencion_#{tipo}_#{direccion}", nil) || config&.cuentas&.fetch("retencion_#{tipo}", nil)
          raise Error, 'Falta configurar la cuenta de retención.' unless cuenta_id
          raise Error, 'El tipo de retención de ISR de compras es obligatorio.' if tipo == 'isr' &&
            evidencia.formato == '606' && !((1..9).map(&:to_s).include?(codigo.to_s))
          linea = DetalleAsientoContable.find(atributos.fetch(:detalle_asiento_contable_id))
          asiento = linea.cabeza_asiento_contable
          raise Error, 'La línea debe pertenecer a un asiento manual activo y validado de la misma fecha.' unless asiento.estado? &&
            asiento.is_validated? && asiento.fecha_equivalente.to_date == fecha && asiento.tipo == AsientoContable.manual &&
            !asiento.contabilizacion_automatica
          raise Error, 'La cuenta o el tercero no corresponden a la retención.' unless linea.cuenta_contable_auxiliar_id == cuenta_id.to_i &&
            linea.tercero_type == evidencia.documento_snapshot['tercero_type'] &&
            linea.tercero_id == evidencia.documento_snapshot['tercero_id']
          compra = evidencia.documento_snapshot['tipo'] == 'compra'
          credito = compra ^ original.present?
          valor = decimal!(credito ? (linea.valor_credito_decimal || linea.valor_credito || 0) : (linea.valor_debito_decimal || linea.valor_debito || 0))
          opuesto = decimal!(credito ? (linea.valor_debito_decimal || linea.valor_debito || 0) : (linea.valor_credito_decimal || linea.valor_credito || 0))
          raise Error, 'La línea no coincide con el importe o sentido de la retención.' unless valor == monto && opuesto.zero?
          RetencionFiscal.create!(evidencia_fiscal: evidencia, detalle_asiento_contable: linea, reversa_de: original,
            tipo: tipo, codigo_isr: codigo, fecha: fecha, monto: monto, motivo: atributos[:motivo],
            linea_snapshot: self.class.snapshot_linea(linea), actor: actor)
        end
      rescue KeyError, ArgumentError, Date::Error, PeriodoFiscal::PeriodoCerradoError => e
        raise Error, e.message
      end

      def self.snapshot_linea(linea)
        asiento = linea.cabeza_asiento_contable
        { id: linea.id, asiento_id: asiento.id, fecha: asiento.fecha_equivalente.to_date.iso8601,
          activo: asiento.estado?, validado: asiento.is_validated?, tipo: asiento.tipo,
          cuenta_id: linea.cuenta_contable_auxiliar_id, tercero_type: linea.tercero_type, tercero_id: linea.tercero_id,
          debito: (linea.valor_debito_decimal || linea.valor_debito || 0).to_d.to_s('F'),
          credito: (linea.valor_credito_decimal || linea.valor_credito || 0).to_d.to_s('F') }.deep_stringify_keys
      end

      private

      def lock!
        AdvisoryLock.acquire!('registro-fiscal')
      end

      def decimal!(v)
        raise Error, 'Indique importes explícitos con hasta dos decimales.' unless v.to_s.match?(/\A\d+(?:\.\d{1,2})?\z/)
        BigDecimal(v.to_s)
      end

      def validar_formato!(doc, formato, config, motivo)
        ncf = doc['ncf']
        raise Error, 'NCF inválido.' unless ncf.match?(/\A(?:B\d{10}|E\d{12})\z/)
        if formato == 'excluido'
          raise Error, 'Solo se excluyen ventas electrónicas de 607 con motivo explícito.' unless doc['tipo'] == 'venta' &&
            ncf.start_with?('E') && config.modo_emisor != 'no_electronico' && motivo.present?
        else
          esperado = doc['tipo'] == 'compra' ? '606' : '607'
          raise Error, "El documento corresponde al formato #{esperado}." unless formato == esperado
          raise Error, 'Una venta electrónica no se remite en 607.' if formato == '607' && ncf.start_with?('E')
          patron_nota = doc['tipo_nota'] == 'debito' ? /\AB03/ : /\A(?:B04|E34)/
          raise Error, 'La nota debe tener NCF del tipo correspondiente.' if doc['nota'] && !ncf.match?(patron_nota)
        end
        moneda = doc['moneda']
        raise Error, 'No hay moneda histórica identificada.' if moneda.blank?
      end

      def validar_datos!(doc, formato, datos)
        return if formato == 'excluido'
        id, tipo = datos.values_at('id_fiscal', 'tipo_id')
        valido = case tipo.to_s
                 when '1' then id.to_s.match?(/\A\d{9}\z/)
                 when '2' then id.to_s.match?(/\A\d{11}\z/)
                 when '3' then formato == '607' && id.to_s.match?(/\A[A-Za-z0-9]{1,30}\z/)
                 end
        consumo_sin_id = formato == '607' && doc['ncf'].start_with?('B02') &&
          BigDecimal(doc.fetch('total')) < 250_000 && id.blank? && tipo.blank?
        raise Error, 'Identificación fiscal inválida.' unless valido || consumo_sin_id
        tercero = doc['tercero_type'].safe_constantize&.find_by(id: doc['tercero_id']) if doc['tercero_type'].present?
        identificaciones = tercero&.documentos_de_identidad&.where(principal: true)&.pluck(:documento)&.map { |v| v.to_s.gsub(/[^a-zA-Z0-9]/, '') } || []
        raise Error, 'La identificación no coincide con el documento principal del tercero.' if !consumo_sin_id && identificaciones.any? &&
          !identificaciones.include?(id.to_s)
        if doc['nota']
          raise Error, 'La nota no coincide con el NCF modificado.' unless datos['ncf_modificado'] == doc['ncf_modificado'] &&
            datos['ncf_modificado'].to_s.match?(/\A(?:B\d{10}|E\d{12})\z/)
        elsif datos['ncf_modificado'].present?
          raise Error, 'Una factura no debe indicar NCF modificado.'
        end
        campos = formato == '606' ? CAMPOS_606 : CAMPOS_607
        raise Error, 'Faltan campos fiscales o hay campos desconocidos.' unless (campos - datos.keys).empty? &&
          (datos.keys - campos - %w[id_fiscal tipo_id ncf_modificado fecha_pago tasa_banco_central fecha_tasa_banco_central]).empty?
        montos = formato == '606' ? MONTO_606 : MONTO_607
        montos.each { |k| decimal!(datos[k]) }
        codigo = formato == '606' ? 'tipo_bien' : 'tipo_ingreso'
        rango = formato == '606' ? (1..11) : (1..6)
        raise Error, 'Clasificación fiscal inválida.' unless rango.map(&:to_s).include?(datos[codigo].to_s)
        if formato == '606'
          raise Error, 'Forma de pago inválida.' unless (1..7).map(&:to_s).include?(datos['forma_pago'].to_s)
          base = decimal!(datos['servicios']) + decimal!(datos['bienes'])
          raise Error, 'Distribución de ITBIS inválida.' if decimal!(datos['itbis_costo']) + decimal!(datos['itbis_proporcional']) > decimal!(datos['itbis_facturado'])
        else
          base = decimal!(datos['monto_facturado'])
        end
        raise Error, 'Las percepciones requieren un flujo fiscal específico; no se admiten importes sin respaldo.' if
          %w[itbis_percibido isr_percibido].any? { |k| decimal!(datos[k]).positive? }
        total = base + %w[itbis_facturado isc otros_impuestos propina].sum { |k| decimal!(datos[k]) }
        raise Error, 'Los importes fiscales no coinciden con el total histórico.' unless total == BigDecimal(doc.fetch('total'))
        if formato == '607'
          pago = %w[efectivo cheque tarjeta credito bono permuta otros].sum { |k| decimal!(datos[k]) }
          raise Error, 'Los medios de pago no coinciden con el total.' unless pago == total || (doc['nota'] && pago.zero?)
        end
        if doc['moneda'] != 'DOP'
          tasa = BigDecimal(datos.fetch('tasa_banco_central', '').to_s)
          fecha_tasa = Date.iso8601(datos.fetch('fecha_tasa_banco_central', '').to_s)
          raise Error, 'La tasa oficial debe coincidir con la tasa histórica y fecha del documento.' unless tasa.positive? &&
            tasa == BigDecimal(doc.fetch('tasa').to_s) && fecha_tasa == Date.iso8601(doc.fetch('fecha'))
        end
        Date.iso8601(datos['fecha_pago']) if datos['fecha_pago'].present?
      rescue ArgumentError, Date::Error
        raise Error, 'Fecha o tasa fiscal inválida.'
      end

      def validar_itbis!(doc, config, ids, datos)
        monto = if datos['itbis_facturado'].present?
          decimal!(datos['itbis_facturado'])
        else
          BigDecimal(doc['itbis'].to_s.presence || '0')
        end
        raise Error, 'La empresa no utiliza ITBIS.' if !config.usa_itbis && monto.positive?
        rol = doc['tipo'] == 'compra' ? 'itbis_compras' : 'itbis_ventas'
        cuenta = config.cuentas[rol]&.to_i
        lineas = doc.fetch('lineas').select { |l| l['rol'] == rol || (cuenta && l['cuenta_id'] == cuenta) }
        raise Error, 'Las líneas de ITBIS indicadas no coinciden con el asiento histórico.' unless lineas.map { |l| l['id'] }.sort == ids
        raise Error, 'Cuenta de ITBIS histórica no configurada.' if lineas.any? && (!cuenta || lineas.any? { |l| l['cuenta_id'] != cuenta })
        credito = (doc['tipo'] == 'venta') ^ (doc['nota'] && doc['tipo_nota'] != 'debito')
        total = lineas.sum { |l| BigDecimal(l[credito ? 'credito' : 'debito']) - BigDecimal(l[credito ? 'debito' : 'credito']) }
        esperado = doc['itbis'] && BigDecimal(doc['itbis'])
        raise Error, 'ITBIS fiscal y mayor no coinciden.' unless total == monto && (!esperado || esperado == monto)
      end
    end
  end
end
