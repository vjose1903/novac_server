require 'csv'
require 'base64'
require 'digest'

module Contabilidad
  class ImportacionAperturaContable
    CAMPOS = %w[tipo asiento linea cuenta_id entidad_type entidad_id cuenta_comun debito credito
      numero_documento fecha_documento fecha_vencimiento divisa_id divisa_funcional_id fecha_tasa
      importe_divisa tasa_aplicada importe_funcional regla_flujo_efectivo_id].freeze
    MAX_BYTES = 2.megabytes
    ENTIDADES = %w[Cliente Suplidor Articulo CuentaBancaria].freeze
    class Error < StandardError; end

    def previsualizar!(periodo_id:, fecha_asiento:, archivo_base64:)
      archivo = decodificar!(archivo_base64)
      datos = analizar(archivo)
      ActiveRecord::Base.transaction do
        periodo, fecha = validar_corte!(periodo_id, fecha_asiento)
        validar_datos!(datos, periodo)
        { errores: datos[:errores], filas: datos[:filas], asientos: datos[:lineas].keys.size,
          huella: Digest::SHA256.hexdigest(archivo), fecha_asiento: fecha.iso8601 }
      end
    end

    def importar!(periodo_id:, fecha_asiento:, lote:, archivo_base64:, actor:)
      raise Error, 'Se requiere un usuario autenticado.' unless actor&.persisted?
      lote = lote.to_s.strip
      raise Error, 'Indique una clave de lote válida (máximo 150 caracteres).' if lote.blank? || lote.length > 150
      archivo = decodificar!(archivo_base64)
      huella = Digest::SHA256.hexdigest(archivo)
      datos = analizar(archivo)
      raise Error, datos[:errores].map { |e| "Fila #{e[:fila]}: #{e[:mensaje]}" }.join(' ') if datos[:errores].any?
      ActiveRecord::Base.transaction do
        AdvisoryLock.acquire!('divisa-moneda-funcional')
        AdvisoryLock.acquire!('cuenta-bancaria-mapping')
        AperturaContable.bloquear!
        anterior = AperturaImportacionContable.find_by(lote: lote)
        if anterior
          raise Error, 'El lote ya se usó con otros datos.' unless anterior.huella == huella &&
            anterior.apertura_contable.periodo_fiscal_id.to_s == periodo_id.to_s &&
            anterior.fecha_asiento.iso8601 == fecha_asiento.to_s
          next anterior.apertura_contable
        end
        periodo, fecha = validar_corte!(periodo_id, fecha_asiento)
        validar_datos!(datos, periodo)
        raise Error, datos[:errores].map { |e| "Fila #{e[:fila]}: #{e[:mensaje]}" }.join(' ') if datos[:errores].any?
        asientos, ids_lineas = [], {}
        datos[:lineas].each do |nombre, filas|
          detalles = filas.map do |fila|
            detalle = { cuenta_contable_auxiliar_id: fila[:cuenta_id], valor_debito: fila[:debito].presence,
              valor_credito: fila[:credito].presence }
            detalle[:regla_flujo_efectivo_id] = fila[:regla_flujo_efectivo_id] if fila[:regla_flujo_efectivo_id].present?
            detalle
          end
          resultado = CabezaAsientoContable.create_update_asiento_contable(
            { tipo: AsientoContable.manual, fecha_equivalente: fecha.iso8601,
              comentario: "APERTURA CONTABLE: #{lote} / #{nombre}", detalles_asientos_contables: detalles }.with_indifferent_access,
            actor: actor
          )
          raise Error, resultado.get_msgs.join(' ').presence || 'No se pudo crear el asiento.' unless resultado.status_valid
          asiento = resultado.get_data
          asientos << asiento.id
          creados = asiento.detalles_asientos_contables.order(:id).to_a
          raise Error, 'El asiento no conservó todas las líneas.' unless creados.size == filas.size
          filas.zip(creados).each do |fila, detalle|
            raise Error, 'El orden de las líneas del asiento cambió.' unless detalle.cuenta_contable_auxiliar_id.to_s == fila[:cuenta_id]
            detalle.update!(entidad_type: fila[:entidad_type].presence, entidad_id: fila[:entidad_id].presence,
              cuenta_comun: fila[:cuenta_comun] == 'true')
            ids_lineas[[nombre, fila[:linea]]] = detalle.id
          end
        end
        documentos = datos[:documentos].map do |fila|
          fila.except(:fila, :asiento, :linea).merge(detalle_asiento_contable_id: ids_lineas.fetch([fila[:asiento], fila[:linea]]),
            entidad_type: fila[:tipo] == 'cxc' ? 'Cliente' : 'Suplidor')
        end
        apertura = AperturaContable.new.crear!(periodo_id: periodo.id, asiento_ids: asientos, documentos: documentos,
          request_key: "csv:#{lote}", actor: actor)
        AperturaImportacionContable.create!(apertura_contable: apertura, actor: actor, lote: lote, huella: huella,
          fecha_asiento: fecha, archivo: archivo)
        apertura
      end
    end

    private

    def decodificar!(valor)
      raise Error, 'El archivo supera 2 MB.' if valor.to_s.bytesize > ((MAX_BYTES + 2) / 3) * 4
      archivo = Base64.strict_decode64(valor.to_s)
      raise Error, 'Se requiere un CSV de hasta 2 MB.' if archivo.empty? || archivo.bytesize > MAX_BYTES
      archivo
    rescue ArgumentError
      raise Error, 'El archivo no es base64 válido.'
    end

    def validar_corte!(periodo_id, fecha_asiento)
      periodo = PeriodoFiscal.find(periodo_id)
      fecha = Date.iso8601(fecha_asiento.to_s)
      raise Error, 'La fecha del asiento debe ser anterior al corte.' unless fecha < periodo.fecha_inicio
      raise Error, 'El período de corte debe estar activo y abierto.' unless periodo.estado && periodo.is_open
      PeriodoFiscal.with_open_period_for!(fecha)
      PeriodoFiscal.with_open_period_for!(periodo.fecha_inicio)
      [periodo, fecha]
    rescue Date::Error
      raise Error, 'Indique una fecha de asiento válida.'
    end

    def analizar(archivo)
      texto = archivo.dup.force_encoding('UTF-8').delete_prefix("\uFEFF")
      raise Error, 'El CSV debe ser UTF-8 válido.' unless texto.valid_encoding? && !texto.include?("\0")
      csv = CSV.parse(texto, headers: true)
      raise Error, "Cabecera requerida: #{CAMPOS.join(',')}." unless csv.headers == CAMPOS
      raise Error, 'El CSV admite hasta 5000 filas.' if csv.size > 5000
      datos = { lineas: {}, documentos: [], errores: [], filas: csv.size }
      claves = {}
      csv.each_with_index do |row, i|
        fila = i + 2
        h = row.to_h.transform_keys(&:to_sym).transform_values { |v| v.to_s.strip }.merge(fila: fila)
        begin
          raise 'Número de columnas inválido.' unless row.fields.size == CAMPOS.size
          raise 'Indique asiento y línea (máximo 50 caracteres).' unless [h[:asiento], h[:linea]].all? { |v| v.present? && v.length <= 50 }
          case h[:tipo]
          when 'linea'
            raise 'Línea repetida.' if claves[[h[:asiento], h[:linea]]]
            entero!(h[:cuenta_id])
            raise 'Indique cuenta_comun como true o false.' unless %w[true false].include?(h[:cuenta_comun])
            if h[:entidad_type].present? || h[:entidad_id].present?
              raise 'Entidad inválida.' unless ENTIDADES.include?(h[:entidad_type])
              entero!(h[:entidad_id])
            end
            raise 'Una línea no admite datos de documento.' if CAMPOS[9...-1].any? { |k| h[k.to_sym].present? }
            entero!(h[:regla_flujo_efectivo_id]) if h[:regla_flujo_efectivo_id].present?
            lados = [h[:debito], h[:credito]].select(&:present?)
            raise 'Indique solo débito o crédito.' unless lados.size == 1
            decimal!(lados.first)
            claves[[h[:asiento], h[:linea]]] = h
            (datos[:lineas][h[:asiento]] ||= []) << h
          when 'cxc', 'cxp'
            raise 'Una fila de documento no admite datos de línea.' if %i[cuenta_id entidad_type cuenta_comun debito credito regla_flujo_efectivo_id].any? { |k| h[k].present? }
            %i[entidad_id divisa_id divisa_funcional_id].each { |k| entero!(h[k]) }
            raise 'Número de documento requerido (máximo 100).' if h[:numero_documento].blank? || h[:numero_documento].length > 100
            %i[fecha_documento fecha_tasa].each { |k| Date.iso8601(h[k]) }
            Date.iso8601(h[:fecha_vencimiento]) if h[:fecha_vencimiento].present?
            %i[importe_divisa tasa_aplicada importe_funcional].each { |k| decimal!(h[k], k == :tasa_aplicada ? 10 : 6) }
            datos[:documentos] << h
          else
            raise 'Tipo inválido: use linea, cxc o cxp.'
          end
        rescue ArgumentError, Date::Error, RuntimeError => e
          datos[:errores] << { fila: fila, mensaje: e.message }
        end
      end
      datos[:documentos].each do |doc|
        datos[:errores] << { fila: doc[:fila], mensaje: 'No existe la línea referenciada.' } unless claves[[doc[:asiento], doc[:linea]]]
      end
      datos[:lineas].each_value do |filas|
        filas.group_by { |f| f[:cuenta_id].to_i }.each_value do |repetidas|
          repetidas.drop(1).each { |f| datos[:errores] << { fila: f[:fila], mensaje: 'Agrupe una cuenta en una línea por asiento.' } }
        end
        debito = filas.sum { |f| f[:debito].to_d }
        credito = filas.sum { |f| f[:credito].to_d }
        datos[:errores] << { fila: filas.first[:fila], mensaje: 'El asiento no está balanceado.' } unless debito.positive? && debito == credito
      end
      datos[:errores] << { fila: nil, mensaje: 'Incluya al menos un asiento.' } if datos[:lineas].empty?
      datos
    rescue CSV::MalformedCSVError => e
      raise Error, "CSV inválido: #{e.message}"
    end

    def validar_datos!(datos, periodo)
      return if datos[:errores].any?
      if DetalleAsientoContable.joins(:cabeza_asiento_contable).where(cabezas_asientos_contables: { estado: true })
          .where('cabezas_asientos_contables.fecha_equivalente < ?', periodo.fecha_inicio).exists?
        datos[:errores] << { fila: nil, mensaje: 'Ya existe historia GL anterior al corte. Use la captura de asientos existentes para evitar duplicarla.' }
        return
      end
      datos[:lineas].each_value do |filas|
        filas.each do |f|
          cuenta = CuentaContable.find_by(id: f[:cuenta_id], estado: true, is_control: false)
          unless cuenta && cuenta.cuenta_control_id.present?
            datos[:errores] << { fila: f[:fila], mensaje: 'Cuenta auxiliar inválida o sin control.' }
            next
          end
          if f[:entidad_type].present? && !f[:entidad_type].constantize.exists?(id: f[:entidad_id])
            datos[:errores] << { fila: f[:fila], mensaje: 'Entidad inexistente.' }
          end
          linea = DetalleAsientoContable.new(cuenta_contable_auxiliar_id: cuenta.id)
          begin
            tipo = AperturaAuxiliares.new.tipo_linea(linea)
          rescue AperturaAuxiliares::Error => error
            datos[:errores] << { fila: f[:fila], mensaje: error.message }
            next
          end
          docs = datos[:documentos].select { |d| d[:asiento] == f[:asiento] && d[:linea] == f[:linea] }
          if (tipo && (docs.empty? || docs.any? { |d| d[:tipo] != tipo })) || (!tipo && docs.any?)
            datos[:errores] << { fila: f[:fila], mensaje: 'Los documentos no corresponden al tipo de cuenta.' }
          elsif tipo
            lado = tipo == 'cxc' ? :debito : :credito
            contrario = tipo == 'cxc' ? :credito : :debito
            unless f[lado].to_d.positive? && f[contrario].blank? && docs.sum { |d| d[:importe_funcional].to_d } == f[lado].to_d
              datos[:errores] << { fila: f[:fila], mensaje: 'Los documentos no concilian con el lado e importe del mayor.' }
            end
            docs.each do |d|
              tipo_entidad, entidad, key, = AperturaAuxiliares::TIPOS.fetch(tipo)
              mapeos = EntidadCuentaContable.joins(:configuracion_entidad_cuenta).where(
                cuenta_contable_id: cuenta.id, origen_entidad_type: tipo_entidad, origen_entidad_id: d[:entidad_id],
                configuraciones_entidades_cuentas: { entidad: entidad, key: key }
              ).to_a
              dim = f[:entidad_type].blank? || (f[:entidad_type] == tipo_entidad && f[:entidad_id].to_s == d[:entidad_id].to_s)
              unless tipo_entidad.constantize.where(estado: true).exists?(id: d[:entidad_id]) &&
                  mapeos.one? && !!mapeos.first.is_comun == (f[:cuenta_comun] == 'true') && dim
                datos[:errores] << { fila: d[:fila], mensaje: 'Entidad o cuenta histórica no coincide con el mapeo.' }
              end
              divisa = Divisa.find_by(id: d[:divisa_id], estado: true)
              funcional = Divisa.where(estado: true, is_principal: true).pluck(:id)
              divisa_funcional = Divisa.find_by(id: d[:divisa_funcional_id])
              codigo = ->(d) { d && (d.code.presence || d.simbolo.presence).to_s.strip.present? }
              unless divisa && funcional == [d[:divisa_funcional_id].to_i] && codigo.call(divisa) && codigo.call(divisa_funcional) &&
                  (!divisa.is_principal || (d[:tasa_aplicada].to_d == 1 && d[:importe_divisa].to_d == d[:importe_divisa].to_d.round(2))) &&
                  (tipo != 'cxp' || (mapeos.one? && mapeos.first.configuracion_entidad_cuenta.is_nacional == divisa.is_principal))
                datos[:errores] << { fila: d[:fila], mensaje: 'Moneda o cuenta de CxP no corresponde a la configuración.' }
              end
            end
          end
        end
      end
      datos[:documentos].group_by { |d| [d[:tipo], d[:entidad_id].to_i, d[:numero_documento]] }.each_value do |repetidos|
        repetidos.drop(1).each { |d| datos[:errores] << { fila: d[:fila], mensaje: 'Documento de apertura repetido.' } }
      end
      datos[:documentos].each do |d|
        importe, tasa, funcional = %i[importe_divisa tasa_aplicada importe_funcional].map { |k| d[k].to_d }
        unless (importe * tasa).round(6) == funcional && Date.iso8601(d[:fecha_documento]) < periodo.fecha_inicio &&
            Date.iso8601(d[:fecha_tasa]) <= periodo.fecha_inicio &&
            (d[:fecha_vencimiento].blank? || Date.iso8601(d[:fecha_vencimiento]) >= Date.iso8601(d[:fecha_documento]))
          datos[:errores] << { fila: d[:fila], mensaje: 'Fechas o conversión no coinciden con el corte.' }
        end
      end
    end

    def entero!(valor)
      n = Integer(valor.to_s, 10)
      raise 'Identificador inválido.' unless n.positive?
      n
    end

    def decimal!(valor, escala = 6)
      raise 'Importe o tasa inválidos.' unless valor.to_s.match?(/\A\d{1,14}(?:\.\d{1,#{escala}})?\z/) && valor.to_d.positive?
    end
  end
end
