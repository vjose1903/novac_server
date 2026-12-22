require 'bigdecimal'

class DetalleFacturaNota < ApplicationRecord
  class CantidadEnUnidadesError < StandardError; end

  belongs_to :factura_aplicada
  belongs_to :articulo
  belongs_to :detalle_factura
	belongs_to :tipo_factura

  has_many :asignaciones_despachos, class_name: 'AsignacionDespachoNotaCredito',
    dependent: :restrict_with_error, inverse_of: :detalle_factura_nota

  before_save :proteger_nota_electronica_local
  before_destroy :proteger_nota_electronica_local

  def proteger_nota_electronica_local
    nota_id = factura_aplicada&.nota_id
    return unless nota_id && ReservaNotaCreditoElectronicaLocal.exists?(nota_id: nota_id)

    errors.add(:base, 'El detalle pertenece a una nota electrónica histórica.')
    throw :abort
  end

  def self.crear_detalle_factura_nota(params, padre, is_save=false)
    res = Response.new

    detalle_factura_nota                             = DetalleFacturaNota.new
    begin
      cantidad_en_unidades_calculada                 = self.calcular_cantidad_en_unidades(params)
    rescue CantidadEnUnidadesError => error
      res.add_msg(error.message)
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    detalle_factura_nota.articulo_id                 = params[:articulo_id]
    detalle_factura_nota.codigo                      = params[:codigo]
    detalle_factura_nota.detalle_factura_id          = params[:detalle_factura_id]
    detalle_factura_nota.unidad                      = params[:unidad]
    detalle_factura_nota.cantidad                    = params[:cantidad]
    detalle_factura_nota.cantidad_origin             = params[:cantidad_origin]
    detalle_factura_nota.cantidad_en_unidades        = cantidad_en_unidades_calculada
    detalle_factura_nota.itbis                       = params[:itbis]
    detalle_factura_nota.itbis_real                  = params[:itbis_real]
    detalle_factura_nota.costo                       = params[:costo]
    detalle_factura_nota.precio                      = params[:precio]
    detalle_factura_nota.precio_real                 = params[:precio_real]
    detalle_factura_nota.total                       = params[:total]
    detalle_factura_nota.descuento                   = params[:descuento]
    detalle_factura_nota.descuento_real              = params[:descuento_real]
		detalle_factura_nota.tipo_factura_id             = padre.tipo_factura_id

    detalle_factura_nota.valid?

    detalle_factura_nota.errors.delete(:factura_aplicada) if !is_save


    res_proceso                                      = Response.new if detalle_factura_nota.errors.empty?

    if res_proceso && res_proceso.status_valid && detalle_factura_nota.errors.empty? && (!is_save || (is_save && detalle_factura_nota.save!))
      res.set_data(detalle_factura_nota)
    else
      res.add_msgs(res_proceso.get_msgs.to_a) if res_proceso
      res.add_msgs(detalle_factura_nota.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  #  --------------------------------------------------------------------------------------------------------------------------------
  def procesos_detalles_facturas_notas(params, nota, cantidad_en_unidades)
    res                = Response.new

    tipos_nota_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica]

		if tipos_nota_credito.include?(nota[:tipo_factura_id]) && cantidad_en_unidades.to_f > 0
				operador         = '+'
				fecha            = nota[:fecha_equivalente]
				accion           = TiposNotas.get_tipo(nota[:tipo_factura_id])

	      res_valid        = MovimientosInventario.movimientos_de_inventario(params.merge('cantidad_en_unidades' => cantidad_en_unidades), operador, fecha, accion, nota )

	      unless res_valid.status_valid
	        res.add_msgs(res_valid.get_msgs.to_a)
	        res.set_status(HTTP_STATUS_CODE[:conflict])
	      end
		end

    return res
  end

  def self.calcular_cantidad_en_unidades(params)
    cantidad_valor = params[:cantidad].present? ? params[:cantidad] : params['cantidad']
    raise CantidadEnUnidadesError, 'Debe indicar la cantidad comercial devuelta.' if cantidad_valor.blank?

    cantidad = BigDecimal(cantidad_valor.to_s)
    raise CantidadEnUnidadesError, 'La cantidad comercial debe ser finita y no negativa.' unless cantidad.finite? && cantidad >= 0

    articulo_id = params[:articulo_id].present? ? params[:articulo_id] : params['articulo_id']
    articulo    = Articulo.includes(:contenido_articulos, :tipo_articulo).find_by(id: articulo_id)
    raise CantidadEnUnidadesError, 'No se encontró el artículo para convertir la cantidad devuelta.' unless articulo

    contenidos = Articulo.calcularContenidos(articulo).with_indifferent_access
    unidad     = params[:unidad].present? ? params[:unidad] : params['unidad']
    raise CantidadEnUnidadesError, 'Debe indicar la unidad comercial de la devolución.' if unidad.blank?
    unidad_key = self.normalizar_unidad(unidad, contenidos)

    multiplicador = contenidos[unidad_key]
    raise CantidadEnUnidadesError, 'La unidad indicada no corresponde a las unidades configuradas para el artículo.' if multiplicador.blank?

    factor = BigDecimal(multiplicador.to_s)
    raise CantidadEnUnidadesError, 'El factor de conversión del artículo no es válido.' unless factor.finite? && factor.positive?

    cantidad_base = (cantidad * factor).round(12, BigDecimal::ROUND_HALF_UP)
    if cantidad.positive? && cantidad_base.zero?
      raise CantidadEnUnidadesError, 'Una cantidad comercial positiva debe representar al menos una unidad base.'
    end

    cantidad_en_unidades = params[:cantidad_en_unidades].present? ? params[:cantidad_en_unidades] : params['cantidad_en_unidades']
    if cantidad_en_unidades.present?
      enviada = BigDecimal(cantidad_en_unidades.to_s)
      unless enviada.finite? && enviada >= 0 && enviada.round(12, BigDecimal::ROUND_HALF_UP) == cantidad_base
        raise CantidadEnUnidadesError, 'La cantidad en unidad base enviada no coincide con la conversión calculada por el servidor.'
      end
    end

    cantidad_base
  rescue ArgumentError, TypeError
    raise CantidadEnUnidadesError, 'La cantidad o su factor de conversión no es un número decimal válido.'
  end

  def self.normalizar_unidad(unidad, contenidos)
    return unidad if unidad.blank?

    unidad = unidad.to_s
    return unidad if contenidos[unidad].present?

    if unidad.match?(/\ASaco[_\s]?(?:de\s*)?(\d+)\z/i)
      return "Saco_#{$1}" if contenidos["Saco_#{$1}"].present?
    end

    if unidad.match?(/\A(Saco)\z/i) && contenidos['Saco'].present?
      return 'Saco'
    end

    unidad
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def procesos_remover_detalles_facturas_notas
    res                = Response.new

    tipo_nota = self.tipo_nota

    if tipo_nota == TiposNotas.credito && self.cantidad_en_unidades > 0
      operador         = '-'
      fecha            = self.factura_aplicada.nota.fecha_equivalente
      accion           = "devolución de #{TiposNotas.get_tipo(self.tipo_factura_id)}"

      res_valid        = MovimientosInventario.movimientos_de_inventario(self, operador, fecha, accion, factura_aplicada.nota,
        user_id: factura_aplicada.nota.user_id)

      unless res_valid.status_valid
        res.add_msgs(res_valid.get_msgs.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end
    end

    # TODO: colocar condicion para notas de debito

    return res
  end

  #  --------------------------------------------------------------------------------------------------------------------------------

  def self.validar_e_inicializar(items, padre, save)
    res_valid  = Response.new
    array_valid=[]

    items.each do |item|
      res_temp = self.crear_detalle_factura_nota(item, padre, !item[:id].nil?)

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
  def tipo_nota
    return TiposNotas.get_tipo(self.tipo_factura_id)
  end
end
