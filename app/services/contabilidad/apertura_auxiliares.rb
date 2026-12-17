module Contabilidad
  class AperturaAuxiliares
    class Error < StandardError; end

    TIPOS = { 'cxc' => ['Cliente', 'cliente', 'cobrar', 'venta'], 'cxp' => ['Suplidor', 'suplidor', 'pagar', 'compra'] }.freeze

    def tipo_linea(linea)
      tipos = TIPOS.filter_map do |tipo, (_, entidad, key, _)|
        tipo if EntidadCuentaContable.joins(:configuracion_entidad_cuenta).where(
          cuenta_contable_id: linea.cuenta_contable_auxiliar_id,
          configuraciones_entidades_cuentas: { entidad: entidad, key: key }
        ).exists?
      end
      raise Error, 'La cuenta está asociada a CxC y CxP simultáneamente.' if tipos.size > 1
      tipos.first
    end

    # La carga identifica documentos operativos ya existentes; nunca crea facturas ni asientos.
    def capturar!(periodo:, lineas:, documentos:, apertura_id: nil)
      filas = Array(documentos).map { |d| d.to_h.with_indifferent_access }
      identidades = filas.map { |d| [d[:tipo], d[:entidad_type], d[:entidad_id].to_s, d[:numero_documento].to_s.strip] }
      raise Error, 'No repita documentos de apertura.' unless identidades.uniq == identidades
      por_linea = filas.group_by { |d| entero!(d[:detalle_asiento_contable_id]) }
      raise Error, 'Hay documentos para líneas fuera de la apertura.' unless (por_linea.keys - lineas.map(&:id)).empty?

      capturados = lineas.flat_map do |linea|
        tipo = tipo_linea(linea)
        entradas = por_linea.fetch(linea.id, [])
        if tipo.nil?
          raise Error, "Línea #{linea.id}: no es una cuenta CxC/CxP configurada." if entradas.any?
          next []
        end
        raise Error, "Línea #{linea.id}: faltan documentos de apertura." if entradas.empty?
        tipo_entidad, asociacion, key, clase = TIPOS.fetch(tipo)
        debito = linea.valor_debito.to_d
        credito = linea.valor_credito.to_d
        importe_gl = tipo == 'cxc' ? debito : credito
        contrario = tipo == 'cxc' ? credito : debito
        raise Error, "Línea #{linea.id}: sentido contable incorrecto." unless importe_gl.positive? && contrario.zero?
        snapshots = entradas.map do |entrada|
          entidad_id = entero!(entrada[:entidad_id])
          entidad = tipo_entidad.constantize.lock.find(entidad_id)
          numero = entrada[:numero_documento].to_s.strip
          fecha_documento = Date.iso8601(entrada[:fecha_documento].to_s)
          vencimiento = entrada[:fecha_vencimiento].present? ? Date.iso8601(entrada[:fecha_vencimiento].to_s) : nil
          unless entidad.estado? && numero.present? && numero.length <= 100 && fecha_documento < periodo.fecha_inicio &&
              (vencimiento.nil? || vencimiento >= fecha_documento)
            raise Error, 'Indique una entidad activa, número y fechas válidas anteriores al corte.'
          end
          existentes = AperturaAuxiliarDocumento.joins(apertura_contable_linea: :apertura_contable)
              .where(tipo: tipo, entidad_type: tipo_entidad, entidad_id: entidad_id, numero_documento: numero)
              .where(aperturas_contables: { estado: %w[borrador aprobada] })
          existentes = existentes.where.not(apertura_contable_lineas: { apertura_contable_id: apertura_id }) if apertura_id
          if existentes.exists?
            raise Error, "El documento #{numero} ya está capturado en una apertura activa."
          end
          mapeo = EntidadCuentaContable.joins(:configuracion_entidad_cuenta).where(
            cuenta_contable_id: linea.cuenta_contable_auxiliar_id, origen_entidad_type: tipo_entidad,
            origen_entidad_id: entidad_id, configuraciones_entidades_cuentas: { entidad: asociacion, key: key }
          ).to_a
          unless mapeo.one? && !!mapeo.first.is_comun == !!linea.cuenta_comun &&
              (linea.entidad_id.nil? || (linea.entidad_type == tipo_entidad && linea.entidad_id == entidad_id))
            raise Error, "Documento #{numero}: no coincide con la cuenta histórica de la línea."
          end
          divisa = Divisa.find(entero!(entrada[:divisa_id]))
          funcional = Divisa.find(entero!(entrada[:divisa_funcional_id]))
          if tipo == 'cxp' && mapeo.first.configuracion_entidad_cuenta.is_nacional != divisa.is_principal
            raise Error, "Documento #{numero}: la cuenta CxP no corresponde a su moneda."
          end
          principal = Divisa.where(estado: true, is_principal: true).pluck(:id)
          unless divisa.estado? && principal == [funcional.id]
            raise Error, "Documento #{numero}: las monedas no coinciden con la moneda funcional."
          end
          importe = decimal!(entrada[:importe_divisa], 6)
          tasa = decimal!(entrada[:tasa_aplicada], 10)
          valor = decimal!(entrada[:importe_funcional], 6)
          fecha_tasa = Date.iso8601(entrada[:fecha_tasa].to_s)
          unless fecha_tasa <= periodo.fecha_inicio && (importe * tasa).round(6) == valor && (!divisa.is_principal || tasa == 1)
            raise Error, "Documento #{numero}: el saldo o la conversión no coinciden con el corte."
          end
          if divisa.is_principal && importe != importe.round(2)
            raise Error, "Documento #{numero}: los cobros y pagos locales admiten hasta dos decimales."
          end
          { 'detalle_asiento_contable_id' => linea.id, 'tipo' => tipo,
            'entidad_type' => tipo_entidad, 'entidad_id' => entidad_id, 'divisa_id' => divisa.id,
            'divisa_funcional_id' => funcional.id, 'divisa_codigo' => codigo(divisa), 'divisa_funcional_codigo' => codigo(funcional),
            'fecha_corte' => periodo.fecha_inicio.iso8601, 'fecha_tasa' => fecha_tasa.iso8601,
            'importe_divisa' => importe.to_s('F'), 'tasa_aplicada' => tasa.to_s('F'), 'importe_funcional' => valor.to_s('F'),
            'numero_documento' => numero, 'fecha_documento' => fecha_documento.iso8601, 'fecha_vencimiento' => vencimiento&.iso8601,
            'mapeo_id' => mapeo.first.id,
            'cuenta_id' => linea.cuenta_contable_auxiliar_id }
        end
        suma = snapshots.sum { |s| s.fetch('importe_funcional').to_d }
        raise Error, "Línea #{linea.id}: los documentos no concilian exactamente con el mayor." unless suma == importe_gl
        snapshots
      end.sort_by { |s| [s.fetch('detalle_asiento_contable_id'), s.fetch('entidad_id'), s.fetch('numero_documento')] }
      claves = capturados.map { |d| [d.fetch('tipo'), d.fetch('entidad_id'), d.fetch('numero_documento')] }
      raise Error, 'No repita documentos de apertura.' unless claves.uniq == claves
      capturados
    rescue Date::Error, ArgumentError, TypeError
      raise Error, 'Los datos de fecha o importes de los documentos no son válidos.'
    end

    def guardar!(apertura, snapshots)
      snapshots.each do |s|
        linea = apertura.lineas.find_by!(detalle_asiento_contable_id: s.fetch('detalle_asiento_contable_id'))
        datos = s.except('detalle_asiento_contable_id', 'mapeo_id', 'cuenta_id')
        linea.apertura_auxiliar_documentos.create!(datos.merge('snapshot' => s))
      end
    end

    # Cabecera técnica para que los selectores y aplicaciones existentes reconozcan
    # el documento migrado. No pasa por el emisor de facturas ni genera inventario o GL.
    def crear_documentos_operativos!(apertura, actor)
      cxc = apertura.documentos_auxiliares.where(tipo: 'cxc').group_by(&:entidad_id)
      cxc.each do |id, docs|
        cliente = Cliente.lock.find(id)
        raise Error, 'El cliente ya tiene saldo operativo; concílielo antes de aprobar la apertura.' unless cliente.balance.to_d.zero?
        resultado = Cliente.calculate_balance_cliente(id, docs.sum(&:importe_funcional), '+')
        raise Error, resultado.get_msgs.to_a.join(' ') unless resultado.status_valid
      end
      apertura.documentos_auxiliares.order(:id).each do |doc|
        tipo = doc.tipo == 'cxc' ? 'venta' : 'compra'
        clave_tipo = doc.tipo == 'cxc' ? TiposFacturasKey.venta_credito : TiposFacturasKey.compra
        tipo_factura = TipoFacturaManagement.get_by_key(clave_tipo)
        raise Error, 'Falta el tipo documental requerido para reconocer auxiliares.' unless tipo_factura
        factura = CabeceraFactura.new(
          tipo_factura: tipo_factura, user_id: actor.id, tipo: tipo, condicion: 'Crédito',
          cliente_id: doc.tipo == 'cxc' ? doc.entidad_id : nil, suplidor_id: doc.tipo == 'cxp' ? doc.entidad_id : nil,
          fecha_equivalente: doc.fecha_documento, fecha_vencimiento: doc.fecha_vencimiento,
          numero_comprobante: doc.numero_documento, divisa_id: doc.divisa_id, estado: true,
          total_factura: doc.importe_divisa, balance: doc.importe_divisa, pagada: false, can_pagar: doc.tipo == 'cxp',
          es_apertura_auxiliar: true, is_nota: false
        )
        if doc.divisa_id != doc.divisa_funcional_id
          config = ::ConfiguracionMonedaExtranjera.where('vigente_desde <= ? AND publicada_at IS NOT NULL', doc.fecha_corte)
            .order(vigente_desde: :desc, version: :desc).first
          raise Error, 'Publique una configuración de moneda extranjera antes de aprobar auxiliares FX.' unless config
          factura.assign_attributes(
            tasa_aplicada: doc.tasa_aplicada, tasa_fecha_aplicada: doc.fecha_tasa,
            divisa_codigo_snapshot: doc.divisa_codigo, divisa_funcional_id: doc.divisa_funcional_id,
            divisa_funcional_codigo_snapshot: doc.divisa_funcional_codigo,
            configuracion_moneda_extranjera_id: config.id, configuracion_moneda_extranjera_version: config.version,
            fuente_tasa_fx: 'captura_manual', total_divisa_decimal: doc.importe_divisa,
            total_funcional_decimal: doc.importe_funcional
          )
        end
        factura.registrar_cabecera_apertura_auxiliar!
        doc.update_column(:cabecera_factura_id, factura.id)
      end
    end

    def verificar!(apertura)
      documentos = apertura.documentos_auxiliares.order(:apertura_contable_linea_id, :cabecera_factura_id).map(&:snapshot)
      lineas = DetalleAsientoContable.where(id: apertura.lineas.pluck(:detalle_asiento_contable_id)).order(:id).to_a
      actuales = capturar!(periodo: apertura.periodo_fiscal, lineas: lineas, documentos: documentos, apertura_id: apertura.id)
      raise Error, 'La evidencia documental cambió; descarte el borrador y capture nuevamente.' unless actuales == documentos
      actuales
    end

    def registrar_partidas_fx!(apertura)
      # Los documentos técnicos permiten liquidación local; FX conserva sus
      # importes y tasas en la evidencia y usa los escritores FX al liquidar.
      apertura.documentos_auxiliares.includes(:cabecera_factura, :apertura_contable_linea).each do |doc|
        next if doc.divisa_id == doc.divisa_funcional_id
        factura = doc.cabecera_factura
        comunes = { cabecera_factura: factura, divisa_id: doc.divisa_id, tasa_cambio_id: factura.tasa_cambio_id,
            apertura_auxiliar_documento: doc, evento: 'apertura', fuente_tasa: 'apertura',
          divisa_codigo_snapshot: doc.divisa_codigo, fecha_operacion: doc.fecha_corte, fecha_tasa: doc.fecha_tasa,
          importe_divisa: doc.importe_divisa, tasa_aplicada: doc.tasa_aplicada, importe_funcional: doc.importe_funcional, revision: 1 }
        if doc.tipo == 'cxc'
          PartidaCuentaCobrarDivisa.create!(comunes.merge(cliente_id: doc.entidad_id,
            configuracion_moneda_extranjera_id: factura.configuracion_moneda_extranjera_id,
            configuracion_moneda_extranjera_version: factura.configuracion_moneda_extranjera_version,
            origen: doc, lado: 'debito', idempotency_key: "apertura_cxc:#{doc.id}", detalle_asiento_contable_id: nil))
        else
          # Una línea GL común puede cubrir varios documentos: la partida inicial
          # referencia la evidencia, no duplica el detalle GL de la apertura.
          PartidaCuentaPagarDivisa.create!(comunes.merge(suplidor_id: doc.entidad_id, lado: 'credito',
            idempotency_key: "apertura_cxp:#{doc.id}", detalle_asiento_contable_id: nil))
        end
      end
    end

    private

    def entero!(valor)
      n = Integer(valor.to_s, 10)
      raise ArgumentError unless n.positive?
      n
    end

    def decimal!(valor, escala)
      n = BigDecimal(valor.to_s)
      raise ArgumentError unless n.finite? && n.positive? && n == n.round(escala)
      n
    end

    def codigo(divisa)
      divisa.code.presence || divisa.simbolo.presence || raise(Error, 'La moneda necesita un código identificable.')
    end
  end
end
