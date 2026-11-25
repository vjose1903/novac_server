class TipoArticuloCuentaContable < ApplicationRecord
  self.table_name = "tipo_articulo_cuentas_contables"

  belongs_to :configuracion_entidad_cuenta, optional: true
  belongs_to :origen_tipo, polymorphic: true

  belongs_to :cuenta_contable_control,   class_name: 'CuentaContable', optional: true
  belongs_to :cuenta_contable_auxiliar,  class_name: 'CuentaContable', optional: true

  validates :key,              presence: true,       uniqueness: { scope: [:origen_tipo_type, :origen_tipo_id], case_sensitive: false, :message => "<Tipo Articulo> Cuenta contable ya está registrada." }

  # ============================================================================================================================================

  def self.create_update_tipo_articulo_cuenta_contable(params, padre, is_save=false)
    res                                                   = Response.new

    tipo_articulo_cuenta                                  = TipoArticuloCuentaContable.where(:id => params[:id]).first_or_create

    tipo_articulo_cuenta.key                              = params[:key]                             if params.has_key?(:key)                             || !params[:key].nil?
    tipo_articulo_cuenta.entidad                          = params[:entidad]                         if params.has_key?(:entidad)                         || !params[:entidad].nil?
    tipo_articulo_cuenta.configuracion_entidad_cuenta_id  = params[:configuracion_entidad_cuenta_id] if params.has_key?(:configuracion_entidad_cuenta_id) || !params[:configuracion_entidad_cuenta_id].nil?
    tipo_articulo_cuenta.origen_tipo                      = padre

    result_procesos                                       = tipo_articulo_cuenta.procesos_cuentas(params)

    tipo_articulo_cuenta.valid?

    tipo_articulo_cuenta.errors.delete(:origen_tipo) if !is_save

    if result_procesos.status_valid && tipo_articulo_cuenta.errors.empty? && (!is_save || (is_save && tipo_articulo_cuenta.save!))
      res.set_data(tipo_articulo_cuenta)
    else
      res.add_msgs(result_procesos.get_msgs.to_a)
      res.add_msgs(tipo_articulo_cuenta.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ============================================================================================================================================

  def procesos_cuentas(params)
    res = Response.new

    if params[:is_control]
      if self.cuenta_contable_control_id.nil?
        res                                         = CatEntidadContable.createCuenta(params[:cuenta_contable], params[:descripcion_cuenta], true, params[:is_auto_created])
        return res unless res.status_valid
        self.cuenta_contable_control_id             = res.get_data()[:id]
      else
        cuenta_contable_control = self.cuenta_contable_control
        cuenta_contable_control.descripcion = params[:descripcion_cuenta].upcase
        unless cuenta_contable_control.save
          res.add_msgs(cuenta_contable_control.errors.full_messages)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      end
    end

    if params[:has_comun] || !params[:is_control]

      if self.cuenta_contable_auxiliar_id.nil?
        cuenta_control = params[:is_control] ? self.cuenta_contable_control : params[:cuenta_contable]
        cuenta_control ||= self.configuracion_entidad_cuenta.cuenta_contable

        unless cuenta_control.nil?
          res                                       = CatEntidadContable.createCuenta(cuenta_control, params[:descripcion_cuenta_comun], false, params[:is_auto_created])
          return res unless res.status_valid
          self.cuenta_contable_auxiliar_id          = res.get_data()[:id]
        else
          res.add_msgs("Problemas al encontrar la cuenta control para la cuenta auxiliar de: #{params[:descripcion_cuenta_comun]}")
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      else
        cuenta_contable_auxiliar = self.cuenta_contable_auxiliar
        cuenta_contable_auxiliar.descripcion = params[:descripcion_cuenta_comun]
        cuenta_orphan, relacion_orphan = buscar_cuenta_auxiliar_subtipo_huerfana(params[:descripcion_cuenta_comun], cuenta_contable_auxiliar)

        if cuenta_orphan
          relacion_orphan.destroy!
          self.cuenta_contable_auxiliar = cuenta_orphan
          cuenta_orphan.descripcion = params[:descripcion_cuenta_comun]
          cuenta_contable_auxiliar = cuenta_orphan
        end

        unless cuenta_contable_auxiliar.save
          res.add_msgs(cuenta_contable_auxiliar.errors.full_messages)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          return res
        end
      end
    end

    return res
  end

  private

  def buscar_cuenta_auxiliar_subtipo_huerfana(descripcion, cuenta_actual)
    return [nil, nil] unless self.origen_tipo_type == 'SubTipoArticulo'

    cuenta_huerfana = CuentaContable
      .where(estado: true, nivel: cuenta_actual.nivel, cuenta_control_id: cuenta_actual.cuenta_control_id, is_control: false)
      .where('LOWER(descripcion) = LOWER(?)', descripcion)
      .where.not(id: cuenta_actual.id)
      .first
    return [nil, nil] unless cuenta_huerfana

    relacion_huerfana = TipoArticuloCuentaContable
      .where(key: self.key, origen_tipo_type: 'SubTipoArticulo', cuenta_contable_auxiliar_id: cuenta_huerfana.id)
      .where.not(origen_tipo_id: SubTipoArticulo.select(:id))
      .first
    return [nil, nil] unless relacion_huerfana

    otra_relacion = TipoArticuloCuentaContable
      .where(cuenta_contable_auxiliar_id: cuenta_huerfana.id)
      .where.not(id: relacion_huerfana.id)
      .exists?
    return [nil, nil] if otra_relacion

    [cuenta_huerfana, relacion_huerfana]
  end


  # ============================================================================================================================================

  def self.validar_e_inicializar(items, padre)
    res_valid   = Response.new
    array_valid = []

    items.each do |item|
      res_temp  = self.create_update_tipo_articulo_cuenta_contable(item, padre, !item[:id].nil?)

      if res_temp.status_valid
        array_valid.push(res_temp.get_data)
      else
        return res_temp
      end
    end

    res_valid.set_data array_valid
    return res_valid
  end
end
