class DetalleFacturaSerializer < ActiveModel::Serializer
  extend FastSerializer

  attribute :id,                                         if: Proc.new { self.get_param('all') || self.get_param('id') }
  attribute :articulo_id,                                if: Proc.new { self.get_param('all') || self.get_param('articulo_id') }
  attribute :total,                                      if: Proc.new { self.get_param('all') || self.get_param('total') }
  attribute :descuento_valor,                            if: Proc.new { self.get_param('all') || self.get_param('descuento_valor') }
  attribute :itbis,                                      if: Proc.new { self.get_param('all') || self.get_param('itbis') }
  attribute :itbis_tratamiento_snapshot,                if: Proc.new { self.get_param('all') || self.get_param('itbis_tratamiento_snapshot') }
  attribute :cantidad,                                   if: Proc.new { self.get_param('all') || self.get_param('cantidad') }
  attribute :cantidad_en_unidades,                       if: Proc.new { self.get_param('all') || self.get_param('cantidad_en_unidades') }
  attribute :total_divisa_decimal,                       if: Proc.new { self.get_param('all') || self.get_param('total_divisa_decimal') }
  attribute :itbis_divisa_decimal,                       if: Proc.new { self.get_param('all') || self.get_param('itbis_divisa_decimal') }
  attribute :descuento_divisa_decimal,                   if: Proc.new { self.get_param('all') || self.get_param('descuento_divisa_decimal') }
  attribute :total_funcional_decimal,                    if: Proc.new { self.get_param('all') || self.get_param('total_funcional_decimal') }
  attribute :itbis_funcional_decimal,                    if: Proc.new { self.get_param('all') || self.get_param('itbis_funcional_decimal') }
  attribute :descuento_funcional_decimal,                if: Proc.new { self.get_param('all') || self.get_param('descuento_funcional_decimal') }
  attribute :retirado,                                   if: Proc.new { self.get_param('all') || self.get_param('retirado') }
  attribute :retirado_en_venta,                          if: Proc.new { self.get_param('all') || self.get_param('retirado_en_venta') }
  attribute :calcular_saco,                              if: Proc.new { self.get_param('all') || self.get_param('calcular_saco') }
  attribute :detalle_factura_nota,                       if: Proc.new { self.get_param('all') || self.get_param('detalle_factura_nota') }
  attribute :asignaciones_conduces,                      if: Proc.new { self.get_param('all') || self.get_param('asignaciones_conduces') }
  attribute :recepcion_compra_detalle_id,                if: Proc.new { self.get_param('all') || self.get_param('recepcion_compra_detalle_id') }
  attribute :is_devuelto,                                if: Proc.new { self.get_param('all') || self.get_param('is_devuelto') }
  attribute :is_defectuoso,                              if: Proc.new { self.get_param('all') || self.get_param('is_defectuoso') }

  attribute :articulo,                                   if: Proc.new { self.get_param('all') || self.get_param('articulo') }
  attribute :calcular_itbis,                             if: Proc.new { self.get_param('all') || self.get_param('calcular_itbis') }
  attribute :calcular_itbis_snapshot,                    if: Proc.new { self.get_param('all') || self.get_param('calcular_itbis') || self.get_param('calcular_itbis_snapshot') }
  attribute :es_cargo_indirecto,                         if: Proc.new { self.get_param('all') || self.get_param('es_cargo_indirecto') }
  attribute :cargo_indirecto_asignado_divisa,           if: Proc.new { self.get_param('all') || self.get_param('cargo_indirecto_asignado_divisa') }
  attribute :precio,                                     if: Proc.new { self.get_param('all') || self.get_param('precio') }
  attribute :costo,                                      if: Proc.new { self.get_param('all') || self.get_param('costo') }
  attribute :tipo,                                       if: Proc.new { self.get_param('all') || self.get_param('tipo') }
  attribute :codigo,                                     if: Proc.new { self.get_param('all') || self.get_param('codigo') }
  attribute :codigo_origen_snapshot,                     if: Proc.new { self.get_param('all') || self.get_param('codigo_origen_snapshot') }
  attribute :descripcion,                                if: Proc.new { self.get_param('all') || self.get_param('descripcion') }
  attribute :unidad,                                     if: Proc.new { self.get_param('all') || self.get_param('unidad') }
  attribute :peso_saco,                                  if: Proc.new { self.get_param('all') || self.get_param('peso_saco') }
  attribute :contenidos,                                 if: Proc.new { self.get_param('all') || self.get_param('contenidos') }
  attribute :articulo_estado,                            if: Proc.new { self.get_param('all') || self.get_param('articulo_estado') }
  attribute :actual_price,                               if: Proc.new { self.get_param('actual_price') }

  # La API conserva el contrato numérico que consume el frontend aunque la
  # persistencia use NUMERIC para comparar cantidades sin aritmética binaria.
  def cantidad_en_unidades
    object.cantidad_en_unidades&.to_f
  end

  def itbis_tratamiento_snapshot
    object.itbis_tratamiento_snapshot
  end

  def retirado
    object.retirado&.to_f
  end

  def codigo_origen_snapshot
    object.codigo
  end

  def recepcion_compra_detalle_id
    object.asignacion_recepcion_compra&.recepcion_compra_detalle_id
  end

  ALL_OR_FIELD_FIELDS = [:id, :articulo_id, :total, :descuento_valor, :itbis, :cantidad, :cantidad_en_unidades, :total_divisa_decimal, :itbis_divisa_decimal, :descuento_divisa_decimal, :total_funcional_decimal, :itbis_funcional_decimal, :descuento_funcional_decimal, :retirado, :retirado_en_venta, :calcular_saco, :detalle_factura_nota, :asignaciones_conduces, :is_devuelto, :is_defectuoso, :articulo, :calcular_itbis, :calcular_itbis_snapshot, :es_cargo_indirecto, :cargo_indirecto_asignado_divisa, :precio, :costo, :tipo, :codigo, :codigo_origen_snapshot, :descripcion, :unidad, :peso_saco, :contenidos, :articulo_estado].freeze

  def asignaciones_conduces
    object.asignaciones_despachos_independientes.order(:id).map do |asignacion|
      { detalle_conduce_id: asignacion.detalle_conduce_id, cantidad_base: asignacion.cantidad_base.to_f }
    end
  end

  def articulo
    articulo_in_detalle = get_param('articulo_in_detalle')

    @articuloSelect = object.articulo
    @articuloSelect['nombre']

    if articulo_in_detalle
      ArticuloSerializer.to_hash(@articuloSelect, { all: true })
    else
      @articuloSelect['nombre']
    end
  end

  def calcular_itbis
    object.calcular_itbis_snapshot.nil? ? object.articulo.calcular_itbis : object.calcular_itbis_snapshot
  end

  def calcular_itbis_snapshot
    object.calcular_itbis_snapshot
  end

  def tipo
    @articuloSelect.tipo_articulo.descripcion
  end

  def codigo
    object.articulo.codigo
  end

  def descripcion
    @unidad                     = object.unidad.split(" ")

    if @unidad.length > 1
      descripcion              = " (#{@unidad[2]} LBS) #{@articuloSelect['nombre']}"
      @peso_saco               = @unidad[2]
    else
      descripcion              = "#{@articuloSelect['nombre']}"

      descripcion += " D*" if object.is_defectuoso
    end

    descripcion
  end


  def unidad
    unidad = @unidad[0]
  end

  def peso_saco
    @peso_saco
  end

  def contenidos
    self.class.calcularContenidos(object.articulo, true)
  end

  def articulo_estado
    @articuloSelect['estado']
  end

  def actual_price
    self.class.costos_por_articulo(@articuloSelect)
  end

  def get_param(col)
    return @instance_options[:"#{col}"]
  end

  def self.calcularContenidos(articulo, sacos)
    contenido = articulo.contenido_articulos
    contenidos = {}

    es_producto_terminado = articulo.tipo_articulo&.codigo == "producto_terminado"
    if sacos && articulo["vendido_en"] == "Saco" && (articulo["calcular_saco"] || es_producto_terminado)
      [100, 50, 25].each do |c|
        contenidos["Saco_#{c}"] = c
      end
    end

    articulo['medida']                     = articulo['medida'] == "N/A" || articulo['medida'] == nil ? articulo.tipo_articulo.tipo.titleize : articulo['medida']
    contenidos[articulo["medida"]]         = contenido.length == 0 ? 1 : contenido.first["cantidad"]
    contenidos[contenido.first["medida"]]  = 1 if contenido.length > 0


    if contenido.length == 2

      cantPrincipal = 1
      cantHijo      = 1
      cantPadre     = 1

      contenido.each do |conte|
        cantPrincipal *= conte["cantidad"]
        cantPadre      = conte["cantidad"] if conte["referencia"] != nil
      end

      contenidos[articulo["medida"]]     = cantPrincipal
      contenidos[contenido[0]["medida"]] = cantPadre
      contenidos[contenido[1]["medida"]] = cantHijo
    end
    contenidos
  end

  def self.costos_por_articulo(articulo)
    obj = {}

    obj["#{articulo.medida}"]            = {}
    obj["#{articulo.medida}"]['costo']   = articulo.costo_principal
    obj["#{articulo.medida}"]['precio']  = articulo.precio_principal

    articulo.contenido_articulos.each do |conte|
      obj["#{conte.medida}"]           = {}
      obj["#{conte.medida}"]['costo']  = conte.costo
      obj["#{conte.medida}"]['precio'] = conte.precio
    end

    es_producto_terminado = articulo.tipo_articulo&.codigo == "producto_terminado"
    if articulo.calcular_saco || (es_producto_terminado && articulo["vendido_en"] == "Saco")
      costo_libra = obj.dig("Libra", "costo")
      precio_libra = obj.dig("Libra", "precio")
      medida_principal = obj.dig(articulo.medida)
      base_saco = if es_producto_terminado
        medida_principal
      else
        costo_quintal = obj.dig("Quintal", "costo") || (costo_libra && costo_libra * 100)
        precio_quintal = obj.dig("Quintal", "precio") || (precio_libra && precio_libra * 100)
        { "costo" => costo_quintal, "precio" => precio_quintal }
      end

      return obj unless base_saco&.dig("costo") && base_saco&.dig("precio")

      [100, 50, 25].each do | peso |
        obj["Saco_#{peso}"]              = {}
        obj["Saco_#{peso}"]['costo']     = (peso / 100.to_f) * base_saco["costo"]
        obj["Saco_#{peso}"]['precio']    = (peso / 100.to_f) * base_saco["precio"]
      end
    end

    obj
  end

  def self.to_hash(object, params={})
    fields = default_fields.select { |field| show_field?(field, params) }
    fields << :recepcion_compra_detalle_id if params[:all] || params[:recepcion_compra_detalle_id]
    serialize_record(object, fields, readers: readers(params))
  end

  def self.collection_to_hash(collection, params={})
    collection.map { |object| to_hash(object, params) }
  end

  def self.default_fields
    [:id, :articulo_id, :total, :descuento_valor, :itbis, :cantidad, :cantidad_en_unidades, :total_divisa_decimal, :itbis_divisa_decimal, :descuento_divisa_decimal, :total_funcional_decimal, :itbis_funcional_decimal, :descuento_funcional_decimal, :retirado, :retirado_en_venta, :calcular_saco, :detalle_factura_nota, :is_devuelto, :is_defectuoso, :articulo, :calcular_itbis, :calcular_itbis_snapshot, :es_cargo_indirecto, :cargo_indirecto_asignado_divisa, :precio, :costo, :tipo, :codigo, :codigo_origen_snapshot, :descripcion, :unidad, :peso_saco, :contenidos, :articulo_estado, :actual_price]
  end

  def self.show_field?(field, params)
    return params[:all] || params[field] if field == :itbis_tratamiento_snapshot
    return params[:all] || params[field] if field == :recepcion_compra_detalle_id
    return params[:all] || params[field] || params[:calcular_itbis] if field == :calcular_itbis_snapshot

    ALL_OR_FIELD_FIELDS.include?(field) ? (params[:all] || params[field]) : params[field]
  end

  def self.readers(params)
    {
      recepcion_compra_detalle_id: ->(record) { record.asignacion_recepcion_compra&.recepcion_compra_detalle_id },
      articulo: ->(record) { params[:articulo_in_detalle] ? ArticuloSerializer.to_hash(record.articulo, {all: true}) : record.articulo['nombre'] },
      calcular_itbis: ->(record) { record.calcular_itbis_snapshot.nil? ? record.articulo.calcular_itbis : record.calcular_itbis_snapshot },
      calcular_itbis_snapshot: ->(record) { record.calcular_itbis_snapshot },
      tipo: ->(record) { record.articulo.tipo_articulo.descripcion },
      codigo: ->(record) { record.articulo.codigo },
      descripcion: ->(record) {
        unidad_arr = record.unidad.split(" ")
        if unidad_arr.length > 1
          " (#{unidad_arr[2]} LBS) #{record.articulo['nombre']}"
        else
          descripcion = record.articulo['nombre'].to_s
          descripcion += " D*" if record.is_defectuoso
          descripcion
        end
      },
      unidad: ->(record) { record.unidad.split(" ").first },
      peso_saco: ->(record) {
        unidad_arr = record.unidad.split(" ")
        unidad_arr.length > 1 ? unidad_arr[2] : nil
      },
      contenidos: ->(record) { calcularContenidos(record.articulo, true) },
      articulo_estado: ->(record) { record.articulo['estado'] },
      actual_price: ->(record) { costos_por_articulo(record.articulo) }
    }
  end
end
