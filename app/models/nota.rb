class Nota < ApplicationRecord

  # Creation helpers share context only within the current request thread.
  def self.dgii_creation_context
    Thread.current[:novac_dgii_creation_context] ||= {}
    Thread.current[:novac_dgii_creation_context][name] ||= {}
  end

  belongs_to :cliente, optional: true
  belongs_to :user
  belongs_to :tipo_factura

  has_many :facturas_aplicadas,      dependent: :destroy
  has_many :detalles_facturas_notas, through: :facturas_aplicadas, dependent: :destroy
  has_one :dgii_send_job, as: :document, dependent: :restrict_with_error

  def dgii_print_mode
    return 'normal' if %w[accepted accepted_conditional].include?(dgii_fiscal_status)
    return 'blocked' if dgii_fiscal_status == 'rejected' || dgii_send_status == 'needs_review'
    return 'contingency' if dgii_contingency

    'wait'
  end

  def dgii_send_job_id
    dgii_send_job&.id
  end

  has_one  :document_reference_as_origin,     :as => :document_origin,     dependent: :destroy, class_name: 'DocumentReference'
  has_one  :document_reference_as_referenced, :as => :document_referenced, dependent: :destroy, class_name: 'DocumentReference'

  validates :user,      presence: { :message => 'Falta el usuario creador de la nota.' }
  validates :total,     presence: { :message => 'El total de la nota no puede estar vacio.' }


  def self.models_includes
    includes = [{user: :documentos_de_identidad}, {cliente: :documentos_de_identidad}, :tipo_factura, {facturas_aplicadas: :cabecera_factura}, {detalles_facturas_notas: [:articulo, :detalle_factura]} ]
    return includes
  end

  def self.create_nota(params)
    res                                    = Response.new
    dgii_result = nil
    dgii_job_id = nil
    dgii_route = nil

    DgiiServiceStatusPoller.refresh_snapshot if params[:serie] == SerieFactura.electronica && dgii_microservice_enabled?

    Nota.transaction do
      ActiveRecord::Base.connection.execute('SELECT pg_advisory_xact_lock(874310237)')
      dgii_creation_context[:tipo_de_factura]                 = TipoFactura.find_by_id(params[:tipo_factura_id])
      dgii_creation_context[:is_electronica]                  = params[:serie].present? && params[:serie] == SerieFactura.electronica
      dgii_creation_context[:increment_secuencia_comprobante] = false
      dgii_creation_context[:res_valid_dgii]                  = nil
      dgii_creation_context[:dgii_route]                       = nil

      res_check_facturas                    = Nota.check_facturas(params)

      if res_check_facturas.status_valid
        data_facturas                       = res_check_facturas.get_data

        res_secuencias                      = Nota.find_secuencias(params)

        if res_secuencias.status_valid

          data_secuencias                   = res_secuencias.get_data
          num_factura_blank                 = Nota.where({numero_documento: data_secuencias[:numero_documento], tipo_factura_id: params[:tipo_factura_id] })

          if num_factura_blank.blank?

            res_valid                       = Response.new

            # NOTA DE CREDITO
            tipos_nota_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica]
            if params[:cliente_id] && tipos_nota_credito.include?(params[:tipo_factura_id])
              res_valid                     = Cliente.calculate_balance_cliente(params[:cliente_id], params[:total].to_f.abs, '-', true)
            end


            # NOTA DE DEBITO
            tipos_nota_debito = [TiposNotasId.debito, TiposNotasId.debito_electronica]
            if res_valid.status_valid && params[:cliente_id] && tipos_nota_debito.include?(params[:tipo_factura_id])
              res_valid                     = Cliente.calculate_balance_cliente(params[:cliente_id], params[:total].to_f.abs, '+')
            end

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

              res = crear_actualizar_dependencias(dependencias, params, false) { |key_object, dependencia_data|
                nota.facturas_aplicadas     = dependencia_data if key_object == 'facturas_aplicadas'
              }


              if res.status_valid && nota.errors.empty? && nota.save!

                nota.identificador          = Nota.makeIdentificador(nota)

                if nota.save!
                  if dgii_creation_context[:is_electronica] && dgii_microservice_enabled?
                    route, job = DgiiWorkerControl.reserve_creation_job!(nota, DGII_MANAGER.snapshot(nota))
                    dgii_job_id = job.id
                    dgii_creation_context[:dgii_route] = route
                    dgii_creation_context[:increment_secuencia_comprobante] = true
                    res.set_data(nota, { all: true })
                    res.add_msg("#{nota.tipo_factura.descripcion} creada y encolada para envío a DGII.") if route == :queued
                  else
                    dgii_creation_context[:increment_secuencia_comprobante] = true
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

      dgii_result = dgii_creation_context[:res_valid_dgii]
      raise ActiveRecord::Rollback unless res.status_valid
    end
    dgii_route = dgii_creation_context[:dgii_route]

    res = dgii_result if !dgii_result.nil? && !dgii_result.status_valid

    if dgii_job_id && res.status_valid
      DgiiSendWorker.process_direct_initial_job!(dgii_job_id) if dgii_route == :direct
      job = DgiiSendJob.find(dgii_job_id)
      res.set_data(job.document,
        { all: true, dgii_send_job_id: true, dgii_print_mode: true })
      if job.document.dgii_print_mode == 'contingency'
        res.add_msg('La nota quedó en cola y se imprimirá en contingencia.')
      end
    end

    return res
  ensure
    dgii_creation_context.clear
  end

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
    if cliente_id
      operation = tipo_nota == TiposNotas.credito ? '+' : '-'
      result = Cliente.calculate_balance_cliente(cliente_id, total.to_d.abs, operation, true)
      return result unless result.status_valid
    end

    facturas_aplicadas.order(:cabecera_factura_id).each do |factura_aplicada|
      result = factura_aplicada.cabecera_factura.with_lock do
        factura_aplicada.cabecera_factura.retirar_nota_a_cabecera_factura(factura_aplicada)
      end
      return result unless result.status_valid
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
    return true unless dgii_creation_context[:is_electronica]

    return false unless factura.numero_comprobante.present? && factura.fecha_equivalente.present?
    return true unless factura.serie == SerieFactura.electronica

    fiscal_status = factura.dgii_fiscal_status
    return %w[accepted accepted_conditional].include?(fiscal_status) if fiscal_status.present?
    return false if factura.dgii_send_status.present?

    ['aceptado', 'aceptado condicional'].include?(factura.is_aceptada.to_s.strip.downcase)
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


    data_secuencias[:actual_secuencia_nota]       = dgii_creation_context[:tipo_de_factura].secuencia_factura
    if data_secuencias[:actual_secuencia_nota].nil?
      res.add_msg('No existe la secuencia para este tipo de nota; contacte a soporte.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    data_secuencias[:numero_documento]            = (data_secuencias[:actual_secuencia_nota][:secuencia] || 0) + 1

    numero_comprobante                            = Nota.format_comprobante(next_secuencia_comprobante, params)
    data_secuencias[:numero_comprobante]          = numero_comprobante

    

    res.set_data(data_secuencias)
    return res
  end

  # ===================================================================================================================================================

  def self.format_comprobante(next_secuencia_comprobante, params)
    comprobante = nil

    serie_indicator                        = dgii_creation_context[:is_electronica] ? 'E' : 'B'
    secuencial_length                      = dgii_creation_context[:is_electronica] ? '10' : '8'

    # data_secuencias[:numero_comprobante]   = "B#{dgii_creation_context[:tipo_de_factura].referencia}#{"%08d" % next_secuencia_comprobante}"
    comprobante                            = "#{serie_indicator}#{dgii_creation_context[:tipo_de_factura].referencia}#{"%0#{secuencial_length}d" % next_secuencia_comprobante}"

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
      puts "dgii_creation_context[:increment_secuencia_comprobante] >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>> ".red + " #{dgii_creation_context[:increment_secuencia_comprobante]}"
      puts " "
      puts " "
      puts " "
      if dgii_creation_context[:increment_secuencia_comprobante]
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

    query       = "lower(notas.numero_comprobante || ' ' || notas.fecha_equivalente || ' ' || notas.total || ' ' || coalesce(notas.no_cliente_nombre,'') || ' ' || coalesce(notas.no_cliente_direccion,'') || ' ' || coalesce(clientes.nombre, '') || ' ' || coalesce(clientes.apellido, '')) like lower('%#{arg}%')"

    if tipo_nota.present?
      referencias = tipo_nota.split(',').map(&:strip)
      query += " AND tipo_facturas.referencia IN (?)"

      notas = Nota
        .joins('left join clientes on clientes.id = notas.cliente_id inner join tipo_facturas on tipo_facturas.id = notas.tipo_factura_id')
        .where(query, referencias)
        .order('notas.id DESC')
    else
      notas = Nota
        .joins('left join clientes on clientes.id = notas.cliente_id inner join tipo_facturas on tipo_facturas.id = notas.tipo_factura_id')
        .where(query)
        .order('notas.id DESC')
    end

    if notas.length > 0
      res.set_data(notas, { all: true }, Nota.models_includes)
    else
      res.set_data([])
      cantidad_registros = Nota.count
      res.add_msg(cantidad_registros == 0 ? "No existen notas registradas." : 'No existen notas con las especificaciones introducidas')
      res.set_status(HTTP_STATUS_CODE[:conflict])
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
