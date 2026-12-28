require 'digest'
require 'bigdecimal'

module Contabilidad
  module Fiscal
    class Documento
      EVENTOS = {
        'venta' => %w[factura_venta_credito factura_venta_contado],
        'compra' => %w[factura_compra factura_compra_contado factura_compra_contado_efectivo factura_compra_credito_extranjera],
        'nota_venta' => %w[nota_credito_venta],
        'nota_debito_venta' => %w[nota_debito_venta],
        'nota_compra' => %w[nota_credito_compra_fx nota_credito_compra_local]
      }.freeze

      def self.cargar!(tipo, id)
        raise Error, 'Tipo de documento fiscal inválido.' unless EvidenciaFiscal::DOCUMENTOS.include?(tipo)
        new(tipo.constantize.find(id)).snapshot!
      end

      def initialize(documento)
        @doc = documento
      end

      def snapshot!
        case @doc
        when CabeceraFactura
          raise Error, 'Una apertura o documento preliminar no es fiscal.' if @doc.es_apertura_auxiliar? ||
            @doc.is_nota? || @doc.pre_factura.present? || @doc.cotizacion.present? || @doc.is_adelantada?
          lado = @doc.tipo.to_s.downcase
          raise Error, 'Factura sin tipo de venta o compra.' unless %w[venta compra].include?(lado)
          raise Error, 'Factura inactiva: revise su anulación y reverso fiscal.' unless @doc.estado?
          if @doc.serie == SerieFactura.electronica && @doc.tipo.to_s.downcase == 'venta'
            raise Error, 'El comprobante electrónico no está aceptado por DGII.' unless
              %w[accepted accepted_conditional].include?(@doc.dgii_fiscal_status)
          end
          fecha = @doc.fecha_equivalente&.to_date
          raise Error, 'El espejo fiscal no tiene asiento propio.' if ::ReemplazoFiscalElectronico.exists?(factura_fiscal_id: @doc.id)
          ncf = lado == 'venta' ? Contabilidad::ReemplazoFiscalElectronico.ncf_vigente(@doc) : @doc.numero_comprobante
          tercero = lado == 'venta' ? ['Cliente', @doc.cliente_id] : ['Suplidor', @doc.suplidor_id]
          if @doc.divisa && !@doc.divisa.is_principal?
            raise Error, 'Factura FX sin valores funcionales históricos.' unless @doc.total_funcional_redondeo_decimal && @doc.itbis_funcional_redondeo_decimal
            total = @doc.total_funcional_redondeo_decimal
            itbis = @doc.itbis_funcional_redondeo_decimal
          else
            # En moneda local las columnas de conversión pueden tener cero por defecto.
            total = @doc.total_factura
            itbis = @doc.itbis
          end
          moneda = @doc.divisa_codigo_snapshot.presence || @doc.divisa&.code
          tasa = @doc.tasa_aplicada
          original = nil
          evento = lado
        when Nota
          credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].compact.include?(@doc.tipo_factura_id)
          debito = @doc.tipo_factura_id == TiposNotasId.debito && @doc.serie != SerieFactura.electronica
          raise Error, 'Solo se admiten notas de crédito o débito local activas con asiento.' unless @doc.estado? && (credito || debito)
          facturas = @doc.facturas_aplicadas.includes(:cabecera_factura).map(&:cabecera_factura).compact
          raise Error, 'La nota debe afectar una sola factura fiscal.' unless facturas.one?
          original = Contabilidad::ReemplazoFiscalElectronico.ncf_vigente(facturas.first)
          fecha = @doc.fecha_equivalente&.to_date
          ncf = @doc.numero_comprobante
          tercero = ['Cliente', @doc.cliente_id]
          total, itbis = @doc.total, @doc.itbis
          raise Error, 'Nota de venta FX sin evidencia funcional.' if facturas.first.divisa && !facturas.first.divisa.is_principal?
          moneda, tasa = facturas.first.divisa_codigo_snapshot.presence || facturas.first.divisa&.code, facturas.first.tasa_aplicada
          lado, evento = 'venta', debito ? 'nota_debito_venta' : 'nota_venta'
          tipo_nota = 'debito' if debito
        when NotaCreditoCompra
          raise Error, 'La nota de compra no está aplicada localmente o fue revertida.' unless @doc.disposicion_local && !@doc.reversion_local
          fecha, ncf = @doc.fecha_equivalente&.to_date, @doc.numero_documento
          tercero = ['Suplidor', @doc.suplidor_id]
          original = @doc.cabecera_factura.numero_comprobante
          total = @doc.importe_funcional_estimado
          itbis = @doc.detalles.sum { |d| decimal(d.importe_itbis) * decimal(d.tasa_factura_snapshot) }.round(2)
          moneda, tasa = @doc.divisa_codigo_snapshot, @doc.tasa_factura_snapshot
          lado, evento = 'compra', 'nota_compra'
        else
          raise Error, 'Documento fiscal inválido.'
        end
        raise Error, 'Documento sin fecha o importe válido.' unless fecha && total && decimal(total) >= 0
        principal = Divisa.where(is_principal: true).to_a
        raise Error, 'La moneda funcional debe ser DOP.' unless principal.one? && principal.first.code.to_s.upcase == 'DOP'
        eventos = ContabilizacionAutomatica.where(origen_type: @doc.class.name, origen_id: @doc.id,
          evento_key: EVENTOS.fetch(evento), estado: 'procesada').to_a
        raise Error, 'Se requiere un único asiento fiscal automático procesado.' unless eventos.one? && eventos.first.procesada_historicamente?
        asiento = eventos.first.cabeza_asiento_contable
        raise Error, 'El asiento fiscal no está activo, validado o fechado correctamente.' unless asiento&.estado? &&
          asiento.is_validated? && asiento.fecha_equivalente&.to_date == fecha
        lineas = asiento.detalles_asientos_contables.order(:id).map do |linea|
          { id: linea.id, cuenta_id: linea.cuenta_contable_auxiliar_id, rol: linea.rol_contable,
            debito: decimal(linea.valor_debito_decimal || linea.valor_debito).to_s('F'),
            credito: decimal(linea.valor_credito_decimal || linea.valor_credito).to_s('F') }
        end
        raise Error, 'Asiento fiscal vacío o descuadrado.' if lineas.empty? ||
          lineas.sum { |l| decimal(l[:debito]) } != lineas.sum { |l| decimal(l[:credito]) }
        {
          tipo: lado, nota: evento.start_with?('nota_'), fecha: fecha.iso8601, ncf: ncf.to_s.upcase,
          ncf_modificado: original, tercero_type: tercero.first, tercero_id: tercero.last,
          moneda: moneda.to_s.upcase, tasa: tasa&.to_s, total: decimal(total).round(2).to_s('F'),
          itbis: itbis && decimal(itbis).round(2).to_s('F'), asiento_id: asiento.id, lineas: lineas
        }.merge(tipo_nota ? { tipo_nota: tipo_nota } : {}).deep_stringify_keys
      end

      def self.huella(snapshot)
        Digest::SHA256.hexdigest(JSON.generate(snapshot))
      end

      private

      def decimal(valor)
        BigDecimal((valor || 0).to_s)
      end
    end
  end
end
