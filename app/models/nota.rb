require 'bigdecimal'

class Nota < ApplicationRecord
  class CreationError < StandardError; end

  belongs_to :cliente, optional: true
  belongs_to :user
  belongs_to :tipo_factura

  has_many :facturas_aplicadas,      dependent: :destroy
  has_many :detalles_facturas_notas, through: :facturas_aplicadas, dependent: :destroy

  has_one  :document_reference_as_origin,     :as => :document_origin,     dependent: :destroy, class_name: 'DocumentReference'
  has_one  :document_reference_as_referenced, :as => :document_referenced, dependent: :destroy, class_name: 'DocumentReference'

  validates :user,      presence: { :message => 'Falta el usuario creador de la nota.' }
  validates :total,     presence: { :message => 'El total de la nota no puede estar vacío.' }


  def self.models_includes
    includes = [{user: :documentos_de_identidad}, {cliente: :documentos_de_identidad}, :tipo_factura, {facturas_aplicadas: :cabecera_factura}, {detalles_facturas_notas: [:articulo, :detalle_factura]} ]
    return includes
  end

  def self.create_nota(params)
    res = Response.new
    begin
      idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :nota)
      fingerprint_payload = Inventario::Idempotency.payload_from(params, wrapper: :nota)
        .merge('actor_id' => get_current_user[:id])
      fingerprint = Inventario::Idempotency.fingerprint(fingerprint_payload)
    rescue Inventario::Idempotency::Error => error
      message = error.message == 'Debe enviar una clave de idempotencia para registrar el movimiento.' ?
        'Debe enviar una clave de idempotencia para crear la nota.' : error.message
      res.add_msg(message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    request = nil
    reservation_created = false
    begin
      Nota.transaction do
        # Commit this reservation before any fiscal mutation or DGII request.
        Inventario::Ledger.lock!
        request = Inventario::Idempotency.find_request!(
          entity_type: 'nota', action: 'create', key: idempotency_key, fingerprint: fingerprint
        )
        unless request
          request = Inventario::Idempotency.store_request!(
            entity_type: 'nota', action: 'create', key: idempotency_key, fingerprint: fingerprint,
            record_id: 0, actor_id: get_current_user[:id],
            response_payload: { state: 'pending', status: HTTP_STATUS_CODE[:conflict], data: nil, msg: [] }
          )
          reservation_created = true
        end
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Inventario::Ledger::Error,
           ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    return replay_nota_request(request) unless reservation_created

    dgii_attempted = false
    begin
      Nota.transaction do
        Inventario::Ledger.lock!
        @nota_created_locally = nil
        @nota_dgii_commit_allowed = false
        @res_valid_dgii = nil
        lock_invoice_rows_and_validate_returns!(params)
        res = create_nota_transaction(params, idempotency_key: idempotency_key) { dgii_attempted = true }
        commit_dgii_response = dgii_attempted && @nota_dgii_commit_allowed && @nota_created_locally&.id && Nota.exists?(id: @nota_created_locally.id)

        if res.status_valid || commit_dgii_response
          response_data = res.get_data
          record_id = @nota_created_locally&.id || (response_data.respond_to?(:[]) ? (response_data[:id] || response_data['id']) : nil)
          raise CreationError, 'No se pudo identificar la nota creada para guardar su resultado idempotente.' if record_id.blank?

          persist_nota_request_result!(
            request: request,
            state: res.status_valid ? 'succeeded' : 'failed',
            response: res,
            record_id: record_id
          )
        else
          # The older nested transaction joins this transaction; rollback here
          # guarantees that all local effects are undone on a rejected result.
          raise ActiveRecord::Rollback
        end
      end
    rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict, Inventario::Ledger::Error,
           CreationError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
      res.add_msg(error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    rescue StandardError => error
      Rails.logger.error("Fallo al crear nota #{dgii_attempted ? 'después de enviar a DGII' : 'antes de enviar a DGII'}: #{error.message}")
      res.add_msg(dgii_attempted ?
        'No se pudo confirmar el resultado de DGII. Revise el estado antes de volver a intentar esta nota.' :
        'No se pudo crear la nota antes de enviarla a DGII.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    unless res.status_valid
      state = if dgii_attempted
        dgii_result_definitive_failure? ? 'failed' : 'uncertain'
      else
        'failed'
      end
      message = state == 'uncertain' ?
        'DGII pudo haber recibido esta nota, pero su resultado no es confirmable. El sistema no la reenviará; revise el estado con DGII o soporte.' : nil
      begin
        finalize_nota_request!(
          request: request,
          state: state,
          response: res,
          message: message,
          record_id: (@nota_created_locally&.id && Nota.exists?(id: @nota_created_locally.id)) ? @nota_created_locally.id : 0
        )
      rescue StandardError => receipt_error
        Rails.logger.error("No se pudo finalizar el recibo idempotente de nota: #{receipt_error.message}")
        res.add_msg('No se pudo guardar el resultado idempotente. No reenvíe la nota hasta confirmar el resultado con soporte.')
      end
    end

    res
  end

  def self.create_nota_transaction(params, idempotency_key:)
    res                                    = Response.new
    @tipo_de_factura                       = TipoFactura.find_by_id(params[:tipo_factura_id])
    @is_electronica                        = params[:serie].present? && params[:serie] == SerieFactura.electronica
    @increment_secuencia_comprobante       = false
    @res_valid_dgii                        = nil
    @nota_created_locally                  = nil
    @nota_dgii_commit_allowed              = false

    Nota.transaction do

      res_check_facturas                    = Nota.check_facturas(params)

      if res_check_facturas.status_valid
        data_facturas                       = res_check_facturas.get_data

        res_secuencias                      = Nota.find_secuencias(params)

        if res_secuencias.status_valid

          data_secuencias                   = res_secuencias.get_data
          num_factura_blank                 = Nota.where({numero_documento: data_secuencias[:numero_documento], tipo_factura_id: params[:tipo_factura_id] })

          if num_factura_blank.blank?

            res_valid                       = Response.new

            if res_valid.status_valid

              today_cuadre                  = CuadreCaja.blocks_documents_today?
              nota                          = Nota.new

              nota.cliente_id               = params[:cliente_id]
              nota.user_id                  = get_current_user[:id]
              nota.tipo_factura_id          = params[:tipo_factura_id]
              nota.bruto                    = params[:bruto]
              nota.itbis                    = params[:itbis]
              nota.total                    = params[:total]
              nota.numero_documento         = data_secuencias[:numero_documento]
              nota.numero_comprobante       = data_secuencias[:numero_comprobante]
              # Despues de un cuadre cerrado, notas/facturas/recibos comparten
              # CalendarEvent.next_working_day_after para saltar domingos y dias no laborables.
              nota.fecha_equivalente        = params[:fecha_equivalente] ? params[:fecha_equivalente] : today_cuadre ? CabeceraFactura.calculateNextDay : DateTime.now
              nota.fecha_valida             = params[:fecha_valida]
              nota.serie                    = params[:serie]
              nota.estado                   = true
              nota.no_cliente_nombre        = data_facturas[:no_cliente_nombre]
              nota.no_cliente_direccion     = data_facturas[:no_cliente_direccion]
              nota.no_cliente_rnc           = data_facturas[:no_cliente_rnc]
              nota.valid?

              dependencias                  = [ {modelo: FacturaAplicada, key_object: 'facturas_aplicadas', padre: nota} ]

              res = crear_actualizar_dependencias(dependencias, params) { |key_object, dependencia_data|
                nota.facturas_aplicadas     = dependencia_data if key_object == 'facturas_aplicadas'
              }


              if res.status_valid && nota.errors.empty? && nota.save!

                nota.identificador          = Nota.makeIdentificador(nota)

                if nota.save!
                  @nota_created_locally = nota
                  res_valid = persist_nota_details!(nota)
                  res_valid = apply_nota_balances_and_stock!(nota, params, idempotency_key) if res_valid.status_valid
                  res = res_valid unless res_valid.status_valid

                  if res_valid.status_valid && @is_electronica && dgii_microservice_enabled?
                    yield if block_given?
                    @res_valid_dgii                 = DGII_MANAGER.send(nota)
                    
                    data_response_dgii              = @res_valid_dgii.get_data
                    max_reintentos                  = 5
                    reintentos                      = 0

                    while !@res_valid_dgii.status_valid && data_response_dgii[:secuenciaUtilizada] == true && data_secuencias && reintentos < max_reintentos
                      break unless reasignar_secuencia_dgii(nota, data_secuencias)

                      reintentos += 1
                      yield if block_given?
                      @res_valid_dgii    = DGII_MANAGER.send(nota)
                      data_response_dgii = @res_valid_dgii.get_data
                    end

                    if data_response_dgii[:secuenciaUtilizada]
                      @increment_secuencia_comprobante = true
                    end

                    unless @res_valid_dgii.status_valid
                      unless @increment_secuencia_comprobante
                        res.add_msgs(@res_valid_dgii.get_msgs.to_a)
                        res.set_status(HTTP_STATUS_CODE[:conflict])
                      end
                    end
                  elsif res_valid.status_valid
                    @increment_secuencia_comprobante = true
                  end

                  res_valid                 = res.status_valid ? Nota.update_secuencias(data_secuencias) : res

                  if res_valid.status_valid
                    res.set_data(nota, {all: true})

                    realizando = nota.tipo_factura.descripcion
                    res.add_msg("#{realizando} creada correctamente.")
                  else
                    res.set_status(HTTP_STATUS_CODE[:conflict])
                  end

                else
                  res.add_msgs(res_valid.get_msgs.to_a)
                  res.add_msgs(nota.errors.to_a)
                  res.set_status(HTTP_STATUS_CODE[:conflict])
                end

              else
                res.add_msgs(nota.errors.to_a)
                res.set_status(HTTP_STATUS_CODE[:conflict])
              end

            else

              res.add_msgs(res_valid.get_msgs.to_a)
              res.set_status(HTTP_STATUS_CODE[:conflict])
            end

          else
            res.add_msg('El número de nota ya existe.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end

        else
          res.add_msgs(res_secuencias.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end

      else
        res.add_msgs(res_check_facturas.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      raise ActiveRecord::Rollback unless res.status_valid
    end

    if !@res_valid_dgii.nil? && !@res_valid_dgii.status_valid
      @nota_dgii_commit_allowed = res.status_valid
      res = @res_valid_dgii
    end

    return res
  end

  def self.lock_invoice_rows_and_validate_returns!(params)
    raise CreationError, 'No se puede editar una nota existente desde el endpoint de creación.' if params[:id].present?
    applications = params[:facturas_aplicadas] || params['facturas_aplicadas']
    raise CreationError, 'Debe especificar las facturas a aplicar.' unless applications.is_a?(Array) && applications.any?
    raise CreationError, 'La nota debe registrar aplicaciones nuevas, sin identificadores existentes.' if applications.any? { |row| row[:id].present? || row['id'].present? }

    invoice_ids = applications.map { |row| (row[:cabecera_factura_id] || row['cabecera_factura_id']).to_i }.uniq.sort
    invoices = CabeceraFactura.where(id: invoice_ids).order(:id).lock.to_a
    raise CreationError, 'Una o más facturas seleccionadas ya no existen.' unless invoices.map(&:id) == invoice_ids

    source_lines = applications.flat_map do |application|
      lines = application[:detalles_facturas_notas] || application['detalles_facturas_notas'] || []
      raise CreationError, 'Cada aplicación debe enviar una lista de detalles válida.' unless lines.is_a?(Array)
      raise CreationError, 'La nota debe registrar detalles nuevos, sin identificadores existentes.' if lines.any? { |line| line[:id].present? || line['id'].present? }

      invoice_id = (application[:cabecera_factura_id] || application['cabecera_factura_id']).to_i
      lines.map do |line|
        [invoice_id, (line[:detalle_factura_id] || line['detalle_factura_id']).to_i, line]
      end
    end
    source_detail_ids = source_lines.map { |(_, detail_id, _)| detail_id }.uniq.sort
    raise CreationError, 'Debe incluir los detalles de las facturas aplicadas.' if source_detail_ids.empty?
    invoice_details = DetalleFactura.where(id: source_detail_ids).order(:id).lock.to_a
    details_by_id = invoice_details.index_by(&:id)
    source_lines.each do |invoice_id, detail_id, line|
      source_detail = details_by_id[detail_id]
      article_id = (line[:articulo_id] || line['articulo_id']).to_i
      unless source_detail && source_detail.cabecera_factura_id == invoice_id && source_detail.articulo_id == article_id
        raise CreationError, 'Cada devolución debe corresponder al mismo artículo y detalle de la factura aplicada.'
      end
    end

    tipo_factura_id = params[:tipo_factura_id] || params['tipo_factura_id']
    credito = [TiposNotasId.credito, TiposNotasId.credito_electronica].include?(tipo_factura_id.to_i)
    return true unless credito

    # The ledger lock serializes note creation; these rows are also locked in
    # ascending ID order so existing active returns cannot race the ceiling check.
    existing_returns = DetalleFacturaNota.joins(factura_aplicada: :nota)
      .where(
        detalle_factura_id: source_detail_ids,
        notas: { estado: true, tipo_factura_id: [TiposNotasId.credito, TiposNotasId.credito_electronica].compact }
      )
      .order('detalles_facturas_notas.id ASC').lock('FOR UPDATE OF detalles_facturas_notas').to_a
    returned_by_source = existing_returns.each_with_object(Hash.new { |hash, key| hash[key] = BigDecimal('0') }) do |detail, totals|
      raise CreationError, 'Una devolución anterior no conserva su cantidad en unidad base; se requiere revisión antes de agregar otra.' if detail.cantidad_en_unidades.blank?

      totals[detail.detalle_factura_id] += BigDecimal(detail.cantidad_en_unidades.to_s)
    end
    pending_by_source = Hash.new { |hash, key| hash[key] = BigDecimal('0') }
    source_lines.each do |(_, detail_id, line)|
      begin
        units = BigDecimal(DetalleFacturaNota.calcular_cantidad_en_unidades(line).to_s)
        raise CreationError, 'La cantidad devuelta debe ser un número finito no negativo.' unless units.finite? && units >= 0
        pending_by_source[detail_id] += units
      rescue DetalleFacturaNota::CantidadEnUnidadesError => error
        raise CreationError, error.message
      rescue ArgumentError, TypeError
        raise CreationError, 'La cantidad devuelta debe ser un número decimal válido.'
      end
    end

    pending_by_source.each do |detail_id, pending_units|
      sold_units_value = details_by_id.fetch(detail_id).cantidad_en_unidades
      raise CreationError, 'La factura seleccionada no conserva la cantidad en unidad base necesaria para validar la devolución.' if sold_units_value.blank?

      sold_units = BigDecimal(sold_units_value.to_s)
      raise CreationError, 'La factura seleccionada tiene una cantidad base no válida.' unless sold_units.finite? && sold_units >= 0
      if returned_by_source[detail_id] + pending_units > sold_units
        raise CreationError, 'La cantidad devuelta en unidad base supera la cantidad facturada disponible.'
      end
    end

    true
  end

  def self.persist_nota_details!(nota)
    nota.facturas_aplicadas.each do |factura_aplicada|
      factura_aplicada.nota = nota
      factura_aplicada.save!
      factura_aplicada.detalles_facturas_notas.each do |detalle|
        detalle.factura_aplicada = factura_aplicada
        detalle.save!
      end
    end
    Response.new
  rescue ActiveRecord::RecordInvalid => error
    response = Response.new
    response.add_msgs(error.record.errors.full_messages)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.replay_nota_request(request)
    payload = request.response_payload
    state = payload['state']
    return Response.new(nil, payload['status'] || HTTP_STATUS_CODE[:ok], payload['data'], payload['msg'] || []) if %w[succeeded failed].include?(state)

    response = Response.new
    response.add_msg(
      state == 'uncertain' ?
        'DGII pudo haber recibido esta nota, pero su resultado no es confirmable. El sistema no la reenviará; revise el estado con DGII o soporte.' :
        'Esta nota ya está en proceso. El sistema no volverá a enviarla; consulte su estado con soporte si no se confirma.'
    )
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  def self.persist_nota_request_result!(request:, state:, response:, record_id:)
    request.lock!
    request.update!(
      record_id: record_id,
      response_payload: {
        state: state,
        status: response.get_status,
        data: response.get_data,
        msg: response.get_msgs
      }
    )
  end

  def self.finalize_nota_request!(request:, state:, response:, record_id:)
    Inventario::IdempotencyRequest.transaction do
      Inventario::Ledger.lock!
      request.lock!
      current_state = request.response_payload['state']
      next unless current_state == 'pending'

      uncertain = state == 'uncertain'
      message = 'DGII pudo haber recibido esta nota, pero su resultado no es confirmable. El sistema no la reenviará; revise el estado con DGII o soporte.'
      request.update!(
        record_id: record_id,
        response_payload: {
          state: state,
          status: uncertain ? HTTP_STATUS_CODE[:conflict] : response.get_status,
          data: uncertain ? nil : response.get_data,
          msg: uncertain ? [message] : response.get_msgs
        }
      )
    end
  end

  def self.dgii_result_definitive_failure?
    return false unless @res_valid_dgii && !@res_valid_dgii.status_valid

    data = @res_valid_dgii.get_data
    data.respond_to?(:[]) && (data[:estado].present? || data[:secuenciaUtilizada] == true)
  end

  def self.apply_nota_balances_and_stock!(nota, params, idempotency_key)
    response = Response.new
    credit_note = [TiposNotasId.credito, TiposNotasId.credito_electronica].include?(nota.tipo_factura_id)
    debit_note = [TiposNotasId.debito, TiposNotasId.debito_electronica].include?(nota.tipo_factura_id)

    if nota.cliente_id && credit_note
      response = Cliente.calculate_balance_cliente(nota.cliente_id, nota.total.to_f.abs, '-', true)
    elsif nota.cliente_id && debit_note
      response = Cliente.calculate_balance_cliente(nota.cliente_id, nota.total.to_f.abs, '+')
    end
    return response unless response.status_valid

    nota.facturas_aplicadas.each do |factura_aplicada|
      response = factura_aplicada.procesos_facturas_aplicadas(factura_aplicada, nota)
      return response unless response.status_valid

      next unless credit_note

      factura_aplicada.detalles_facturas_notas.each do |detalle|
        next unless BigDecimal(detalle.cantidad_en_unidades.to_s).positive?

        line_fingerprint = Inventario::Idempotency.fingerprint({
          nota_id: nota.id,
          detalle_factura_nota_id: detalle.id,
          detalle_factura_id: detalle.detalle_factura_id,
          articulo_id: detalle.articulo_id,
          cantidad_en_unidades: detalle.cantidad_en_unidades,
          fecha_efectiva: nota.fecha_equivalente,
          actor_id: get_current_user[:id]
        })
        response = MovimientosInventario.movimientos_de_inventario(
          detalle,
          '+',
          nota.fecha_equivalente,
          TiposNotas.get_tipo(nota.tipo_factura_id),
          nota,
          origen: nota,
          detalle_origen: detalle,
          evento: 'nota_credito_devolucion',
          request_key: "nota:#{idempotency_key}:detalle:#{detalle.id}:devolucion",
          request_fingerprint: line_fingerprint
        )
        return response unless response.status_valid
      end
    end

    response
  rescue ArgumentError, TypeError => error
    response.add_msg(error.message)
    response.set_status(HTTP_STATUS_CODE[:conflict])
    response
  end

  private_class_method :lock_invoice_rows_and_validate_returns!, :persist_nota_details!, :apply_nota_balances_and_stock!,
    :replay_nota_request, :persist_nota_request_result!, :finalize_nota_request!, :dgii_result_definitive_failure?

  private_class_method def self.reasignar_secuencia_dgii(nota, data_secuencias)
    paquete = data_secuencias[:actual_paquete_comprobante]
    return false unless paquete && paquete[:id]

    res = SecuenciaComprobante.aumentar_secuencia_comprobante(paquete[:id])
    return false unless res.status_valid

    paquete.reload
    comprobante = nota.numero_comprobante.to_s
    nota.numero_comprobante = comprobante.sub(/\d{10}\z/, format('%010d', paquete.secuencia))
    return false unless nota.save!

    data_secuencias[:numero_comprobante] = nota.numero_comprobante
    true
  end

  # ===================================================================================================================================================

  def revert_movimientos_facturas
    self.facturas_aplicadas.each do | factura_aplicada |
      factura_aplicada.cabecera_factura.reload
      result_revert = factura_aplicada.cabecera_factura.retirar_nota_a_cabecera_factura(factura_aplicada)
      return result_revert unless result_revert.status_valid
    end

    return Response.new
  end

  # ===================================================================================================================================================
  def tipo_nota
    return TiposNotas.get_tipo(self.tipo_factura_id)
  end

  # ===================================================================================================================================================
  def self.check_facturas(params)
    res            = Response.new
    obj_response   = {:no_cliente_nombre => nil, :no_cliente_direccion => nil, :no_cliente_rnc => nil, :is_same_client => true, :all_facturas_active => true }


    unless params[:facturas_aplicadas].present?
      res.add_msg('Debe especificar las facturas a aplicar.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      res.set_data(obj_response)
      return res
    end

    for factura_aplicada in params[:facturas_aplicadas]
      cabecera     = CabeceraFactura.find_by_id(factura_aplicada[:cabecera_factura_id])

      if cabecera.nil? || cabecera.estado == false
        obj_response[:all_facturas_active]       = false
        break
      else
        if cabecera.cliente_id != params[:cliente_id]
          obj_response[:is_same_client]          = false
          break
        end

        if !cabecera.NoCliente_nombre.nil?
          documento_actual = normalizar_documento_cliente_casual(cabecera.NoCliente_rnc)
          documento_actual = nil if documento_actual.blank?
          documento_previo = normalizar_documento_cliente_casual(obj_response[:no_cliente_rnc])
          documento_previo = nil if documento_previo.blank?

          if !obj_response[:no_cliente_nombre].nil? && (cabecera.NoCliente_nombre != obj_response[:no_cliente_nombre] || (documento_actual.present? && documento_previo.present? && documento_actual != documento_previo))
            obj_response[:is_same_client]         = false
            break
          else
            obj_response[:no_cliente_nombre]      = cabecera.NoCliente_nombre
            obj_response[:no_cliente_direccion]   = cabecera.NoCliente_direccion
            obj_response[:no_cliente_rnc]         = cabecera.NoCliente_rnc if cabecera.NoCliente_rnc.present?
          end

        end

        unless Nota.factura_permite_nota_electronica?(cabecera)
          obj_response[:facturas_validas_para_dgii] = false
          break
        end
      end
    end

    res.add_msg('Solo se le pueden realizar notas a facturas activas.') unless obj_response[:all_facturas_active]

    res.add_msg('Todas las facturas deben de ser del mismo cliente.') unless obj_response[:is_same_client]

    res.add_msg('Solo se pueden realizar notas electrónicas a facturas con comprobante, fecha de emisión válida y, si son electrónicas, aceptadas por DGII.') unless obj_response[:facturas_validas_para_dgii] != false

    res.set_status(HTTP_STATUS_CODE[:conflict]) if !obj_response[:is_same_client] || !obj_response[:all_facturas_active] || obj_response[:facturas_validas_para_dgii] == false

    res.set_data(obj_response)
    return res
  end

  def self.factura_permite_nota_electronica?(factura)
    return true unless @is_electronica

    return false unless factura.numero_comprobante.present? && factura.fecha_equivalente.present?
    return true unless factura.serie == SerieFactura.electronica

    factura.is_aceptada.to_s.downcase == 'aceptado'
  end

  def self.dgii_microservice_enabled?
    ActiveModel::Type::Boolean.new.cast(ENV.fetch('USE_DGII_MICROSERVICE', 'true'))
  end

  def self.normalizar_documento_cliente_casual(documento)
    documento.to_s.gsub(/[^0-9]/, '')
  end

  # ===================================================================================================================================================

  def self.find_secuencias(params)
    res = Response.new

    data_secuencias = {
      :actual_paquete_comprobante => nil,
      :actual_secuencia_nota   => nil,
      :numero_documento           => nil,
      :numero_comprobante         => nil,
    }


    res_actual_paquete                            = SecuenciaComprobante.get_paquete_rnc_by_estado(params[:tipo_factura_id], true)

    return res_actual_paquete unless res_actual_paquete.status_valid

    data_secuencias[:actual_paquete_comprobante]  = res_actual_paquete.get_data
    next_secuencia_comprobante                    = data_secuencias[:actual_paquete_comprobante][:secuencia]


    data_secuencias[:actual_secuencia_nota]       = @tipo_de_factura.secuencia_factura
    data_secuencias[:numero_documento]            = data_secuencias[:actual_secuencia_nota][:secuencia] + 1

    numero_comprobante                            = Nota.format_comprobante(next_secuencia_comprobante, params)
    data_secuencias[:numero_comprobante]          = numero_comprobante

    

    res.set_data(data_secuencias)
    return res
  end

  # ===================================================================================================================================================

  def self.format_comprobante(next_secuencia_comprobante, params)
    comprobante = nil

    serie_indicator                        = @is_electronica ? 'E' : 'B'
    secuencial_length                      = @is_electronica ? '10' : '8'

    # data_secuencias[:numero_comprobante]   = "B#{@tipo_de_factura.referencia}#{"%08d" % next_secuencia_comprobante}"
    comprobante                            = "#{serie_indicator}#{@tipo_de_factura.referencia}#{"%0#{secuencial_length}d" % next_secuencia_comprobante}"

    comprobante
  end

  # ===================================================================================================================================================

  def self.makeIdentificador(nota, cantidad_detalles = 0)
    fecha = nota.fecha_equivalente.kind_of?(String) ? DateTime.parse(nota.fecha_equivalente) : nota.fecha_equivalente

    array = [
      {value: "#{"%04d" % (nota.cliente_id || 0)}".reverse},
      {value: "#{"%04d" % nota.user_id}"},
      {value: "#{"%04d" % cantidad_detalles == 0 ? cantidad_detalles : nota.facturas_aplicadas.length }".reverse},
      {value: "#{nota.id} ".reverse},
      {value: "#{fecha.to_i} ".reverse},
  ]

    identificador = ""

    array.each do | item |
      identificador += "#{item[:value]}"
    end

    return identificador
  end

  # ===================================================================================================================================================
  def self.update_secuencias(data_secuencias)
    res   = Response.new

    if data_secuencias[:actual_secuencia_nota].update({ secuencia: data_secuencias[:numero_documento] })
      res_aumento  = nil
      puts " "
      puts " "
      puts " "
      puts "@increment_secuencia_comprobante >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>> ".red + " #{@increment_secuencia_comprobante}"
      puts " "
      puts " "
      puts " "
      if @increment_secuencia_comprobante
        res_aumento  = SecuenciaComprobante.aumentar_secuencia_comprobante(data_secuencias[:actual_paquete_comprobante][:id]) if data_secuencias[:actual_paquete_comprobante][:is_paquete]
      end

      unless res_aumento.nil?
        unless res_aumento.status_valid
          res.add_msgs(res_aumento.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end

    else
      res.add_msg("Error actualizando la tabla de secuencia de notas")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================
  def self.anular_nota(params)
    res = Response.new
    res.add_msg('Esta funcion aun no esta implementada.')
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return res
  end

  # =========================================================================================================================================================

  def self.filtrarNota(params, paginate_params)
    res         = Response.new(params)
    arg         = params[:arg]
    tipo_nota   = params[:tipo_nota] || nil

    query       = "lower(notas.numero_comprobante || ' ' || notas.fecha_equivalente || ' ' || notas.total || ' ' || coalesce(notas.no_cliente_nombre,'') || ' ' || coalesce(notas.no_cliente_direccion,'') || ' ' || coalesce(clientes.nombre, '') || ' ' || coalesce(clientes.apellido, '')) LIKE lower(?)"
    query_params = ["%#{Nota.sanitize_sql_like(arg.to_s.strip)}%"]

    if tipo_nota.present?
      referencias = tipo_nota.split(',').map(&:strip)
      query += " AND tipo_facturas.referencia IN (?)"
      query_params << referencias

      notas = Nota
        .joins('left join clientes on clientes.id = notas.cliente_id inner join tipo_facturas on tipo_facturas.id = notas.tipo_factura_id')
        .where(query, *query_params)
        .order('notas.id DESC')
    else
      notas = Nota
        .joins('left join clientes on clientes.id = notas.cliente_id inner join tipo_facturas on tipo_facturas.id = notas.tipo_factura_id')
        .where(query, *query_params)
        .order('notas.id DESC')
    end

    if notas.exists?
      res.set_data(notas, { all: true }, Nota.models_includes)
    else
      res.set_data([])
      cantidad_registros = Nota.count
      res.add_msg(cantidad_registros == 0 ? "No existen notas registradas." : 'No existen notas con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  # =====================================================================================================================
  def ncf_modificado
    return nil if self.document_reference_as_referenced.nil? || !self.document_reference_as_referenced.present?

    self.document_reference_as_referenced.document_origin.numero_comprobante
  end
  # =====================================================================================================================

end
