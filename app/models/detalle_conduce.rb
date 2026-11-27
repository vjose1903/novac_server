require 'bigdecimal'

class DetalleConduce < ApplicationRecord
  belongs_to :cabecera_conduce
  belongs_to :detalle_factura, optional: true
  belongs_to :articulo


  validates :articulo,    presence: { :message => "Articulo no puede estar vacío." }
  validates :cantidad,    presence: { :message => "Cantidad no puede estar vacío." }, numericality: { greater_than: 0, :message => "La cantidad debe de ser mayor a 0." }
  validates :cantidad_en_unidades, presence: { message: "Cantidad en unidades no puede estar vacía." }, numericality: { greater_than: 0, message: "La cantidad en unidades debe ser mayor a 0." }
  validates :unidad,      presence: { :message => "Medida no puede estar vacío." }


  def self.crear_actualizar_detalle_conduce(params, padre, is_save=false)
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

    detalle_conduce.detalle_factura_id     = params["detalle_factura_id"]
    detalle_conduce.articulo_id            = params["articulo_id"]
    detalle_conduce.cantidad               = params["cantidad"]
    detalle_conduce.cantidad_en_unidades   = params["cantidad_en_unidades"]
    detalle_conduce.unidad                 = params["unidad"]

    detalle_conduce.valid?

    detalle_conduce.errors.delete(:cabecera_conduce) if !is_save

    if is_save && detalle_original && detalle_conduce.errors.empty?
      conduce_original = detalle_original.cabecera_conduce
      res_reversion = MovimientosInventario.movimientos_de_inventario(
        detalle_anterior,
        "+",
        conduce_original.fecha_equivalente.strftime("%d/%m/%Y"),
        'conduce',
        conduce_original
      )
      unless res_reversion.status_valid
        res.add_msgs(res_reversion.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
        return res
      end
    end

    res_proceso                            = detalle_conduce.procesos_detalle(params, padre)

    if res_proceso.status_valid && detalle_conduce.errors.empty? && (!is_save || (is_save && detalle_conduce.save!))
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

  def procesos_detalle(params, padre)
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

          begin
            retirado_despues = Inventario::EventoSalidaFacturaAdelantada.retirado_despues_de_despacho!(detalle_factura, cantidad_en_unidades)
          rescue Inventario::EventoSalidaFacturaAdelantada::Error => error
            res.add_msg(error.message)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            return res
          end

          detalle_factura.retirado = retirado_despues.to_f
          detalle_factura.save!

          if evento == 'al_conducir'
            res_movimiento = MovimientosInventario.movimientos_de_inventario(params, "-", padre.fecha_equivalente.strftime("%d/%m/%Y"), 'conduce', padre)
            unless res_movimiento.status_valid
              res.add_msgs(res_movimiento.get_msgs.to_a)
              res.set_status(HTTP_STATUS_CODE[:conflict])
            end
          end
        end
        return res
      end
    end

    res_movimiento = MovimientosInventario.movimientos_de_inventario(params, "-", padre.fecha_equivalente.strftime("%d/%m/%Y"), 'conduce', padre)
    unless res_movimiento.status_valid
      res.add_msgs(res_movimiento.get_msgs.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    res
  end

    # ===================================================================================================================================================

  def procesoAnularConduceDetalle(conduce)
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

        detalle_factura.retirado = retirado_despues.to_f
        detalle_factura.save!

        if evento == 'al_conducir'
          res_movimiento = MovimientosInventario.movimientos_de_inventario(self, "+", DateTime.now.strftime("%d/%m/%Y"), 'conduce', conduce)
          unless res_movimiento.status_valid
            res.add_msgs(res_movimiento.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
          end
        end
      end
    else
      res_movimiento = MovimientosInventario.movimientos_de_inventario(self, "+", DateTime.now.strftime("%d/%m/%Y"), 'conduce', conduce)
      unless res_movimiento.status_valid
        res.add_msgs(res_movimiento.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    return res
  end

end
