require 'bigdecimal'

class DetalleConduce < ApplicationRecord
  before_validation :capturar_cogs_conduce_independiente, on: :create

  belongs_to :cabecera_conduce
  belongs_to :detalle_factura, optional: true
  belongs_to :articulo
  has_many :asignaciones_devolucion_nota, class_name: 'AsignacionDespachoNotaCredito',
    dependent: :restrict_with_error, inverse_of: :detalle_conduce
  has_many :asignaciones_factura_independiente, class_name: 'AsignacionConduceFactura',
    dependent: :restrict_with_error, inverse_of: :detalle_conduce


  validates :articulo,    presence: { :message => "Articulo no puede estar vacío." }
  validates :cantidad,    presence: { :message => "Cantidad no puede estar vacío." }, numericality: { greater_than: 0, :message => "La cantidad debe de ser mayor a 0." }
  validates :cantidad_en_unidades, presence: { message: "Cantidad en unidades no puede estar vacía." }, numericality: { greater_than: 0, message: "La cantidad en unidades debe ser mayor a 0." }
  validates :unidad,      presence: { :message => "Medida no puede estar vacío." }
  validates :cogs_conduce_independiente_snapshot,
    inclusion: { in: ConfiguracionInventarioCosteo::COGS_CONDUCE_INDEPENDIENTE }, allow_nil: true


  def self.crear_actualizar_detalle_conduce(params, padre, is_save=false, idempotency_key: nil)
    res = Response.new

    if params["id"].present? && padre.respond_to?(:id) && padre.id.present?
      detalle_original = DetalleConduce.lock.find_by(id: params["id"], cabecera_conduce_id: padre.id)
    end
    if is_save && params["id"].present? && detalle_original.nil?
      res.add_msg('El detalle indicado no pertenece a este conduce o ya no existe.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end
    detalle_anterior = detalle_original&.dup
    detalle_conduce  = detalle_original || DetalleConduce.new

    if is_save && detalle_original && detalle_original.detalle_factura&.cabecera_factura&.is_adelantada?
      res.add_msg('Un conduce vinculado a una factura adelantada no se puede editar. Anúlelo y registre uno nuevo.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if is_save && detalle_original&.cogs_conduce_independiente_snapshot.present?
      res.add_msg('Un conduce con política independiente valorizada no se puede editar; requiere reversa compensatoria antes de reemplazarlo.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if is_save && detalle_original && detalle_original.detalle_factura_id.to_s != params['detalle_factura_id'].to_s
      res.add_msg('No se puede cambiar la factura vinculada a un detalle existente. Anule el conduce y registre uno nuevo.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    detalle_conduce.detalle_factura_id     = params["detalle_factura_id"]
    detalle_conduce.articulo_id            = params["articulo_id"]
    detalle_conduce.cantidad               = params["cantidad"]
    detalle_conduce.cantidad_en_unidades   = params["cantidad_en_unidades"]
    detalle_conduce.unidad                 = params["unidad"]
    detalle_conduce.cabecera_conduce       = padre if is_save

    detalle_conduce.valid?

    detalle_conduce.errors.delete(:cabecera_conduce) if !is_save

    if is_save && detalle_conduce.errors.empty?
      res_reversion = detalle_conduce.revertir_movimiento_activo!(
        detalle_anterior,
        padre,
        idempotency_key: idempotency_key
      ) if detalle_original
      unless res_reversion.nil? || res_reversion.status_valid
        res.add_msgs(res_reversion.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      unless detalle_conduce.save
        res.add_msgs(detalle_conduce.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    end

    res_proceso = detalle_conduce.procesos_detalle(
      params,
      padre,
      idempotency_key: idempotency_key,
      evento: detalle_original ? 'conduce_edicion_salida' : 'conduce_salida'
    )

    if res_proceso.status_valid && detalle_conduce.errors.empty?
      res.set_data(detalle_conduce)
    else
      res.add_msgs(res_proceso.get_msgs.to_a)
      res.add_msgs(detalle_conduce.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end


  def self.validar_e_inicializar(items, padre)
    res_valid = Response.new
    array_valid=[]

    items.each do |item|
      res_temp = self.crear_actualizar_detalle_conduce(item, padre, !item[:id].nil?)

      if res_temp.status_valid
        array_valid.push(res_temp.get_data)
      else
        return res_temp
      end
    end

    res_valid.set_data array_valid
    return res_valid
  end

    # ===================================================================================================================================================

  def procesos_detalle(params, padre, idempotency_key: nil, evento: 'conduce_salida')
    res = Response.new

    if self.detalle_factura_id
      detalle_factura = self.detalle_factura
      factura = detalle_factura.cabecera_factura
      if factura.is_adelantada?
        factura.lock!
        detalle_factura.with_lock do
          unless factura.estado?
            res.add_msg('No se puede despachar una factura adelantada anulada.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end
          unless articulo_id == detalle_factura.articulo_id
            res.add_msg('El artículo del conduce debe coincidir con el artículo de la factura adelantada.')
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end

          begin
            evento = Inventario::EventoSalidaFacturaAdelantada.evento_de(factura)
          rescue Inventario::EventoSalidaFacturaAdelantada::Error => error
            res.add_msg(error.message)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end
          self.evento_salida_factura_adelantada = evento
          unless save
            res.add_msgs(errors.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end

          begin
            retirado_despues = Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_despacho!(detalle_factura, cantidad_en_unidades)
          rescue Inventario::EventoSalidaFacturaAdelantada::Error => error
            res.add_msg(error.message)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end

          detalle_factura.retirado = retirado_despues
          detalle_factura.save!

          cantidad_fisica = evento == 'al_conducir' ? cantidad_en_unidades : BigDecimal('0')
          res_movimiento = registrar_movimiento_fisico(
            cantidad_fisica,
            '-',
            padre,
            params,
            idempotency_key: idempotency_key,
            evento: evento == 'al_conducir' ? evento : 'conduce_documental'
          )
          unless res_movimiento.status_valid
            res.add_msgs(res_movimiento.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end

          if evento == 'al_conducir' && Inventario::MovimientoFisico.inventariable?(articulo)
            begin
              Inventario::SalidaConduceValorizada.new.registrar!(
                conduce: padre,
                detalle: self,
                movimiento_fisico: res_movimiento.get_data,
                actor: User.find(get_current_user[:id])
              )
            rescue Inventario::SalidaConduceValorizada::Error => error
              res.add_msg(error.message)
              res.set_status(HTTP_STATUS_CODE[:conflict])
              return res
            end
          end
        end
        return res
      end

      factura.lock!
      detalle_factura.with_lock do
        unless factura.estado?
          res.add_msg('No se puede asociar un conduce a una factura anulada.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
        unless articulo_id == detalle_factura.articulo_id
          res.add_msg('El artículo del conduce debe coincidir con el artículo de la factura.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end

        res_movimiento = registrar_movimiento_fisico(
          BigDecimal('0'),
          '-',
          padre,
          params,
          idempotency_key: idempotency_key,
          evento: 'conduce_documental_factura'
        )
        unless res_movimiento.status_valid
          res.add_msgs(res_movimiento.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end
      return res
    end

    if Inventario::MovimientoFisico.inventariable?(articulo)
      unless ActiveRecord::Base.connection.transaction_open?
        res.add_msg('La salida independiente requiere una transacción que confirme juntos el movimiento físico y su WAC.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end

      case cogs_conduce_independiente_snapshot
      when 'al_conducir'
        if contabilidad_habilitada_snapshot.nil?
          res.add_msg('El conduce no conserva el estado histórico de contabilidad; no se puede determinar si requiere COGS.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      when 'al_facturar'
        unless ConfiguracionInventarioCosteo::AL_FACTURAR_CONDUCE_INDEPENDIENTE_HABILITADO
          res.add_msg('La política al_facturar para conduces independientes sigue bloqueada hasta integrar factura, notas de crédito y sus reversas.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
        if contabilidad_habilitada_snapshot.nil?
          res.add_msg('El conduce no conserva el estado de contabilidad; no se puede determinar el tratamiento del costo diferido.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      else
        res.add_msg('Configure la política de costo para conduces independientes antes de registrar una salida inventariable.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    end

    res_movimiento = registrar_movimiento_fisico(
      cantidad_en_unidades,
      '-',
      padre,
      params,
      idempotency_key: idempotency_key,
      evento: evento
    )
    unless res_movimiento.status_valid
      res.add_msgs(res_movimiento.get_msgs.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    if Inventario::MovimientoFisico.inventariable?(articulo)
      begin
        Inventario::SalidaConduceValorizada.new.registrar!(
          conduce: padre,
          detalle: self,
          movimiento_fisico: res_movimiento.get_data,
          actor: User.find(get_current_user[:id])
        )
      rescue Inventario::SalidaConduceValorizada::Error => error
        res.add_msg(error.message)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    end

    res
  end

  def capturar_cogs_conduce_independiente
    return unless Inventario::MovimientoFisico.inventariable?(articulo)

    if detalle_factura_id.blank?
      configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: 'principal')
      self.cogs_conduce_independiente_snapshot = configuracion&.cogs_conduce_independiente
      self.contabilidad_habilitada_snapshot = system_has_contabilidad == true
      return
    end

    factura = detalle_factura&.cabecera_factura
    if factura&.is_adelantada? && factura.evento_salida_factura_adelantada == 'al_conducir'
      self.contabilidad_habilitada_snapshot = system_has_contabilidad == true
    end
  end

    # ===================================================================================================================================================

  def procesoAnularConduceDetalle(conduce, reversion:)
    res             = Response.new

    detalle_factura = self.detalle_factura
    if detalle_factura&.cabecera_factura&.is_adelantada?
      factura = detalle_factura.cabecera_factura
      factura.lock!
      detalle_factura.with_lock do
        begin
          retirado_despues = Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_anulacion!(detalle_factura, cantidad_en_unidades)
          evento = Inventario::EventoSalidaFacturaAdelantada.validar_evento!(evento_salida_factura_adelantada)
        rescue Inventario::EventoSalidaFacturaAdelantada::Error => error
          res.add_msg(error.message)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end

        detalle_factura.retirado = retirado_despues
        detalle_factura.save!

        res_movimiento = revertir_movimiento_conduce!(conduce, evento, reversion)
        unless res_movimiento.status_valid
          res.add_msgs(res_movimiento.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end

      end
    else
      res_movimiento = revertir_movimiento_conduce!(conduce, nil, reversion)
      unless res_movimiento.status_valid
        res.add_msgs(res_movimiento.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    return res
  end

  def revertir_movimiento_activo!(detalle_snapshot, conduce, idempotency_key:)
    movimiento_original = movimiento_conduce_activo
    if movimiento_original
      registrar_reversa_movimiento!(movimiento_original, conduce, "conduce:#{idempotency_key}:reverse:#{id}")
    else
      return Response.new if detalle_snapshot.articulo && !inventariable_articulo?(detalle_snapshot.articulo)

      respuesta = Response.new
      respuesta.add_msg('No se puede editar este conduce histórico porque no tiene un movimiento físico fuente enlazado. Registre un conduce nuevo y solicite revisión del historial antes de corregirlo.')
      respuesta.set_status(HTTP_STATUS_CODE[:conflict])
      respuesta
    end
  end

  private

  def registrar_movimiento_fisico(cantidad, operador, padre, params, idempotency_key:, evento:)
    payload = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
    movimiento = attributes.deep_stringify_keys.merge(payload.deep_stringify_keys.slice('vende_sin_inventario'))
    movimiento['cantidad_en_unidades'] = cantidad
    movimiento['articulo_id'] = articulo_id
    fingerprint = Inventario::Idempotency.fingerprint(
      {
        conduce_id: padre.id,
        detalle_id: id,
        articulo_id: articulo_id,
        cantidad_en_unidades: cantidad.to_s,
        evento: evento,
        detalle_factura_id: detalle_factura_id,
        actor_id: get_current_user[:id]
      }
    )
    MovimientosInventario.movimientos_de_inventario(
      movimiento,
      operador,
      padre.fecha_equivalente,
      'conduce',
      padre,
      origen: padre,
      detalle_origen: self,
      evento: evento,
      request_key: idempotency_key.present? ? "conduce:#{idempotency_key}:line:#{id}" : nil,
      request_fingerprint: idempotency_key.present? ? fingerprint : nil,
      vende_sin_inventario: payload['vende_sin_inventario'] || payload[:vende_sin_inventario]
    )
  end

  def revertir_movimiento_conduce!(conduce, evento, reversion)
    movimiento_original = movimiento_conduce_activo
    if movimiento_original
      reversa_key = "conduce:cancel:#{reversion.id}:detail:#{id}:movement:#{movimiento_original.id}"
      registrar_reversa_movimiento!(movimiento_original, conduce, reversion, reversa_key)
    elsif evento == 'al_facturar'
      # La salida pertenece a la factura; el conduce histórico no debe reponerla.
      Response.new
    else
      return Response.new if articulo && !inventariable_articulo?(articulo)

      respuesta = Response.new
      respuesta.add_msg('No se puede anular este conduce histórico porque no tiene un movimiento físico fuente enlazado. El documento se mantiene activo para evitar alterar incorrectamente la existencia; solicite revisión del historial.')
      respuesta.set_status(HTTP_STATUS_CODE[:conflict])
      respuesta
    end
  end

  def inventariable_articulo?(registro_articulo)
    registro_articulo && registro_articulo.nombre != 'Transporte' && registro_articulo.tipo_articulo&.tipo != TipoArticuloType.servicio
  end

  def movimiento_conduce_activo
    MovimientosInventario.where(
      origen_detalle_type: self.class.name,
      origen_detalle_id: id,
      reversa_de_id: nil
    ).where("evento LIKE 'conduce_%'").order(id: :desc).detect { |movimiento| !movimiento.reversa.present? }
  end

  def registrar_reversa_movimiento!(movimiento, conduce, reversion, request_key = nil)
    if request_key.nil?
      request_key = reversion
      reversion = nil
    end
    fecha = reversion&.fecha_efectiva || Date.current
    motivo = reversion&.motivo || 'Corrección de detalle del conduce'
    actor_id = reversion&.user_id || get_current_user[:id]
    operador_original = OperadoresMovimiento.return_operador(movimiento.accion)
    operador = operador_original == '+' ? '-' : '+'
    fingerprint = Inventario::Idempotency.fingerprint(
      conduce_id: conduce.id,
      detalle_id: id,
      reversa_de_id: movimiento.id,
      fecha_efectiva: fecha,
      motivo: motivo,
      request_key: request_key,
      actor_id: actor_id
    )
    MovimientosInventario.movimientos_de_inventario(
      movimiento,
      operador,
      fecha.strftime('%d/%m/%Y'),
      'conduce',
      conduce,
      origen: movimiento.origen || conduce,
      detalle_origen: movimiento.origen_detalle || self,
      reversa_de: movimiento,
      evento: 'conduce_reversa',
      request_key: request_key,
      request_fingerprint: fingerprint
    )
  end

end
