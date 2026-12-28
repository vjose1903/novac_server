module DGII_MANAGER
  def self.context
    Thread.current[:dgii_manager_context] ||= {}
  end


  # ========================================================================================================
  # ENVIAR FACTURAS Y NOTAS A DGII
  # ========================================================================================================

  def self.send(document, certification_params = nil)
    context.clear
    DGII_MANAGER.determinate_document(document)
    context[:certification_params] = certification_params

    document_parsed = DGII_MANAGER.parse(
      document,
      certification_params: certification_params,
      is_nota: context[:is_nota],
      is_factura: context[:is_factura]
    )

    puts "DGII numero_comprobante enviado >>> ".yellow + "#{document_parsed[:numero_comprobante]}"

    response = send_document_to_dgii(document_parsed)
    response = response.with_indifferent_access
    data_response = (response[:data] || {}).with_indifferent_access
    data_response[:secuenciaUtilizada] = secuencia_utilizada?(response, data_response)

    estado = data_response[:estado].to_s.strip.downcase
    accepted_status = %w[aceptado accepted aceptado_condicional accepted_conditional].include?(estado) ||
      estado == 'aceptado condicional'
    rejected_status = %w[rechazado rejected].include?(estado)
    transmission_not_started = data_response[:transmissionStatus].to_s == 'not_started'

    if !accepted_status && !rejected_status && transmission_not_started
      document.dgii_send_status = 'queued'
      document.dgii_fiscal_status = nil
      document.dgii_sequence_status = data_response[:sequenceStatus].to_s == 'unknown' ? 'unknown' : 'reserved'
      document.is_aceptada = 'Pendiente'
      document.dgii_message = response[:message]
      assign_dgii_response_data(document, data_response)
      document.save!

      res = Response.new
      res.set_data(data_response)
      res.add_msg(response[:message].presence || 'DGII no inició la transmisión del e-CF.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if !accepted_status && !rejected_status
      document.dgii_send_status = 'unknown'
      document.dgii_fiscal_status = nil
      document.dgii_sequence_status = 'unknown'
      document.is_aceptada = 'Pendiente'
      document.dgii_message = response[:message]
      assign_dgii_response_data(document, data_response)
      document.save!

      res = Response.new
      res.set_data(data_response)
      res.add_msg(response[:message].presence || 'El resultado DGII es desconocido y requiere reconciliación.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    estado = data_response[:estado].presence || (rejected_status ? 'Rechazado' : 'Aceptado')
    fiscal_status = rejected_status ? 'rejected' : accepted_status && estado.to_s.downcase.include?('condicional') ? 'accepted_conditional' : 'accepted'
    document.dgii_send_status = fiscal_status
    document.dgii_fiscal_status = fiscal_status
    document.dgii_sequence_status = 'used'
    document.dgii_contingency = false
    document.is_aceptada          = estado
    document.dgii_message         = response[:message]
    not_valid                     = rejected_status

    document.estado               = false if not_valid

    assign_dgii_response_data(document, data_response, is_nota: document_context[:is_nota])

    res = build_dgii_response(data_response, response[:message], not_valid)
    if block_given?
      # A durable caller owns the atomic persistence of both the document and
      # its receipt inside the callback. Never save this possibly stale object
      # after the callback releases its request lock.
      yield(document, response, data_response, res)
    else
      document.save!
    end

    return res
  ensure
    context.clear
  end

  def self.snapshot(document)
    context.clear
    determinate_document(document)
    parse(document, is_nota: context[:is_nota], is_factura: context[:is_factura])
  ensure
    context.clear
  end

  def self.secuencia_utilizada?(response, data_response)
    data_response[:secuenciaUtilizada] == true
  end

  def self.send_document_to_dgii(document_parsed)
    client = BaseRequest::Client.new('novac-dgii')
    client.create_one(document_parsed)
  rescue StandardError => e
    status = e.is_a?(Faraday::TimeoutError) ? 504 : 502
    code = e.respond_to?(:response) && e.response.is_a?(Hash) ? e.response.dig(:body, :code) : nil
    {
      status: status,
      message: status == 504 ? 'Tiempo de espera agotado al comunicarse con DGII.' : 'No fue posible comunicarse con el servicio DGII.',
      data: { code: code || e.class.name, sequenceStatus: 'unknown', secuenciaUtilizada: false },
      error: true
    }.with_indifferent_access
  end

  def self.assign_dgii_response_data(document, data_response, is_nota:)
    document.fecha_hora_firma   = data_response[:fecha_hora_firma] if data_response[:fecha_hora_firma].present?
    document.trackId            = data_response[:trackId]          if data_response[:trackId].present?
    document.security_code      = data_response[:security_code]    if data_response[:security_code].present?
    document.xml_file_name      = data_response[:xml_file_name]    if data_response[:xml_file_name].present?
    document.qr_url_dgii        = data_response[:qr_url_dgii]      if data_response[:qr_url_dgii].present?
    document.razon              = data_response[:razon]            if context[:is_nota] && data_response[:razon].present?
  end

  def self.build_dgii_response(data_response, message, not_valid)
    res = Response.new
    res.set_data(data_response)
    res.add_msg(message)
    res.set_status(HTTP_STATUS_CODE[:conflict]) if not_valid
    res
  end

  def self.determinate_document(document)
    model_name  = document.model_name.element

    context[:is_nota]    = model_name == 'nota'
    context[:is_factura] = model_name == 'cabecera_factura'
  end

  def self.parse(document, certification_params: nil, is_nota:, is_factura:)
    process                     = document.attributes

    process[:cliente]           = parse_cliente(document, is_factura: is_factura)
    process[:fecha_vencimiento] = validate_fecha_vencimiento(document, certification_params: certification_params)
    process[:ncf_modificado]    = document.ncf_modificado

    return parse_factura(process, document) if context[:is_factura]
    return parse_nota(process, document)    if context[:is_nota]
  end

  # ========================================================================================================
  # FACTURAS
  # ========================================================================================================

  def self.parse_factura(process, document, certification_params: nil)
    process[:document_type]          = DocumentType.factura
    process[:TipoeCF]                = document.tipo_factura.referencia

    process[:detalle_facturas]       = parse_detalles(document)

    unless context[:certification_params] == nil
      process[:TipoeCF]              = context[:certification_params][:TipoeCF]
      process[:numero_comprobante]   = context[:certification_params][:numero_comprobante]
    end

    process.with_indifferent_access
  end

  def self.parse_detalles(document)
    detalles = document.detalle_facturas.map do | detalle |
      detalle_parsed = detalle.attributes

      articulo       = detalle.articulo
      add_articulo(detalle_parsed, articulo, calcular_itbis: clasificacion_itbis_detalle(detalle))

      detalle_parsed[:codigo]      = articulo.codigo
      detalle_parsed[:descripcion] = articulo.nombre.strip

      detalle_parsed.with_indifferent_access
    end

    detalles
  end


  # ========================================================================================================
  # NOTAS
  # ========================================================================================================

  def self.parse_nota(process, document, certification_params: nil)
    process[:document_type]            = DocumentType.nota
    process[:TipoeCF]                  = document.tipo_factura.referencia

    process[:facturas_aplicadas]       = parse_detalles_notas(document, certification_params: certification_params)

    nota_fx_credito = document.tipo_factura_id.to_i == TiposNotasId.credito_electronica.to_i
    nota_fx_debito = document.tipo_factura_id.to_i == TiposNotasId.debito_electronica.to_i &&
      (Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.nota_local?(document) ||
       Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.debito_fx_habilitado?)
    if (nota_fx_credito || nota_fx_debito) && Contabilidad::NotaCreditoVentaFx.aplica?(document)
      process[:nota_venta_fx_fiscal] = Contabilidad::Fiscal::NotaVentaFx.new.validar!(document)
    end


    unless context[:certification_params] == nil
      process[:TipoeCF]                = context[:certification_params][:TipoeCF]
      process[:numero_comprobante]     = context[:certification_params][:numero_comprobante]
    end

    process.with_indifferent_access
  end

  def self.parse_detalles_notas(document, certification_params: nil)
    detalles_nota = document.facturas_aplicadas.map do | detalle |
      detalle_nota_parsed           = detalle.attributes

      # TODO: hacer un metodo que me convierta el comprobante de la factura a tipo electronico si hay certification_params
      factura                       = detalle.cabecera_factura
      detalle_nota_parsed[:factura] = factura.attributes.merge(
        'numero_comprobante' => Contabilidad::ReemplazoFiscalElectronico.ncf_vigente(factura))

      unless context[:certification_params] == nil
      detalle_nota_parsed[:factura][:fecha_vencimiento] = validate_fecha_vencimiento(factura.attributes.with_indifferent_access)

      end

      detalle_nota_parsed[:detalles_facturas_notas] = detalle.detalles_facturas_notas.map do | detalle_factura_nota |
        detalle_factura_nota_parsed = detalle_factura_nota.attributes

        articulo                    = detalle_factura_nota.articulo
        detalle_origen               = detalle_factura_nota.detalle_factura
        add_articulo(
          detalle_factura_nota_parsed,
          articulo,
          calcular_itbis: clasificacion_itbis_detalle(detalle_origen, articulo: articulo)
        )

        detalle_factura_nota_parsed[:codigo]      = articulo.codigo
        detalle_factura_nota_parsed[:descripcion] = articulo.nombre.strip

        detalle_factura_nota_parsed.with_indifferent_access
      end

      detalle_nota_parsed.with_indifferent_access
    end

    return detalles_nota
  end


  # ========================================================================================================
  # SHARED
  # ========================================================================================================

  def self.parse_cliente(document, is_factura:)
    cliente            = document.cliente || nil

    return parse_cliente_registrado(cliente) unless cliente.nil?

    parse_cliente_casual(document, is_factura: is_factura)
  end

  def self.parse_cliente_casual(document, is_factura:)
    cliente_attributes                    = {}
    cliente_attributes[:nombre_completo]  = cliente_casual_nombre(document, is_factura: is_factura)
    cliente_attributes[:direccion]        = cliente_casual_direccion(document, is_factura: is_factura)

    documento       = cliente_casual_documento(document, is_factura: is_factura)
    tipo_documento  = tipo_documento_identidad(documento)

    if documento.present? && tipo_documento.present?
      cliente_attributes[:documentos_de_identidad] = [
        { descripcion: tipo_documento, documento: documento, principal: true }
      ]
    end

    cliente_attributes
  end

  def self.parse_cliente_registrado(cliente)
    cliente_attributes                           = cliente.attributes
    cliente_attributes[:nombre_completo]         = cliente.nombre_completo
    cliente_attributes[:documentos_de_identidad] = cliente.documentos_de_identidad
    cliente_attributes[:limite_credito]          = cliente.limite_credito
    cliente_attributes[:municipio]               = cliente.municipio
    cliente_attributes[:provincia]               = cliente.provincia
    cliente_attributes
  end

  def self.cliente_casual_nombre(document)
    return document.NoCliente_nombre if context[:is_factura]

    document.no_cliente_nombre
  end

  def self.cliente_casual_direccion(document)
    return document.NoCliente_direccion if context[:is_factura]

    document.no_cliente_direccion
  end

  def self.cliente_casual_documento(document)
    if context[:is_factura]
      return document.NoCliente_rnc.presence if document.respond_to?(:NoCliente_rnc)
      return nil
    end

    return document.no_cliente_rnc.presence if document.respond_to?(:no_cliente_rnc)

    document.facturas_aplicadas.first&.cabecera_factura&.NoCliente_rnc.presence
  end

  def self.tipo_documento_identidad(documento)
    digitos = documento.to_s.gsub(/[^0-9]/, '').length

    return Documentos.rnc    if digitos == 9
    return Documentos.cedula if digitos == 11

    nil
  end

  def self.clasificacion_itbis_detalle(detalle, articulo: nil)
    snapshot = detalle&.calcular_itbis_snapshot
    return snapshot unless snapshot.nil?

    (articulo || detalle&.articulo)&.calcular_itbis
  end

  def self.add_articulo(detalle_parsed, articulo, calcular_itbis:)
    articulo_parsed = articulo.attributes
    articulo_parsed['calcular_itbis'] = calcular_itbis
    articulo_parsed['tipo_articulo'] = articulo.tipo_articulo.attributes
    detalle_parsed[:articulo] = articulo_parsed
  end

  def self.validate_fecha_vencimiento(document, certification_params: nil)
    fecha_vencimiento = document[:fecha_vencimiento]
    puts " "
    puts " "
    puts " "
    puts "document          ".green + " #{document}"
    puts "fecha_vencimiento ".green + " #{fecha_vencimiento}"
    puts " "
    puts " "
    puts " "

    if fecha_vencimiento.nil?
      return nil
    end

    unless context[:certification_params] == nil
      cliente = document[:cliente]
      dias_credito = 30 # valor por defecto

      # Si existe cliente y tiene limite_credito, usamos ese valor
      if cliente && cliente[:limite_credito].present?
        dias_credito = cliente[:limite_credito]
      end

      # Calcular fecha base (fecha actual + días de crédito)
      fecha_base = Date.today + dias_credito.days

      # Crear DateTime con hora específica (7:59 AM)
      fecha_con_hora = DateTime.new(fecha_base.year, fecha_base.month, fecha_base.day, 7, 59, 0)
      # Convertir a formato ISO 8601 con milisegundos
      return fecha_con_hora.utc.iso8601(3)
    end

    return fecha_vencimiento

  end


  # ========================================================================================================
  # RECEPCION DE FACTURAS
  # ========================================================================================================

  def self.reception(params)
    res      = Response.new
    client   = BaseRequest::Client.new('novac-dgii-reception')


    begin
      response      = client.create_one(params)
    rescue StandardError => e
      puts "ERROR EN EL MICROSERVICIO DE DGII".red  + " #{e.to_json}"
      response = e.with_indifferent_access
    end

    data_response = response.with_indifferent_access[:data]

    res.set_data({xml: data_response}.with_indifferent_access)

    return res
  end


  # ========================================================================================================
  # VALIDATE COMMERCIAL APPROVAL
  # ========================================================================================================

  def self.validate_commercial_approval(params)
    res      = Response.new
    client   = BaseRequest::Client.new('novac-dgii-validate-commercial-approval')

    begin
      response      = client.create_one(params)
    rescue StandardError => e
      puts "ERROR EN EL MICROSERVICIO DE DGII".red  + " #{e.to_json}"
      response = e.with_indifferent_access
    end

    data_response = response.with_indifferent_access[:data]

    res.set_data(data_response.with_indifferent_access)

    return res
  end


  # ========================================================================================================
  # AUTHENTICATION TEST
  # ========================================================================================================

  def self.auth_test
    res      = Response.new
    client   = BaseRequest::Client.new('novac-dgii-test-authentication')

    begin
      response = client.get_all()
    rescue StandardError => e
      puts "ERROR EN EL MICROSERVICIO DE DGII".red  + " #{e.to_json}"
      response = e.with_indifferent_access
    end

    response = response.with_indifferent_access
    data_response = response[:data].is_a?(Hash) ? response[:data].with_indifferent_access : {}

    res.set_data(data_response)
    res.add_msg(response[:message]) if response[:message].present?
    res.set_status(response[:status].to_i == 200 && data_response[:token].present? ? HTTP_STATUS_CODE[:ok] : HTTP_STATUS_CODE[:conflict])

    return res
  end
end
