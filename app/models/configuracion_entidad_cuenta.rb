class ConfiguracionEntidadCuenta < ApplicationRecord
  belongs_to :cuenta_contable

  validates :key,              presence: true
  validates :entidad,          presence: true
  validate :identidad_natural_inmutable, on: :update
  validate :cuenta_raiz_valida_al_cambiar, on: :update
  validate :cuenta_raiz_inmutable_si_esta_en_uso, on: :update

  def otras_validaciones(params)
    if self.cuenta_contable_id.nil?
      self.errors.add(:base, "Debe de especificar cual sera la cuenta contable correspondiente para #{self.descripcion}.")
    end

    agrupacion_disponible = {
      'individual' => self.has_individual,
      'categoria' => self.has_categoria,
      'sub_categoria' => self.has_sub_categoria
    }
    if self.agrupacion_default.present? && !agrupacion_disponible[self.agrupacion_default]
      self.errors.add(:agrupacion_default, 'debe corresponder a una agrupación habilitada.')
    end
  end

  def identidad_natural_inmutable
    campos = %i[entidad key is_nacional].select { |campo| public_send("will_save_change_to_#{campo}?") }
    return if campos.empty?

    errors.add(:base, 'No se puede cambiar entidad, clave ni moneda de una configuración contable existente.')
  end

  def cuenta_raiz_inmutable_si_esta_en_uso
    return unless will_save_change_to_cuenta_contable_id? && configuracion_en_uso?

    errors.add(:cuenta_contable, 'no se puede cambiar porque la configuración ya tiene cuentas o plantillas relacionadas.')
  end

  def cuenta_raiz_valida_al_cambiar
    return unless will_save_change_to_cuenta_contable_id?

    cuenta_raiz = CuentaContable.find_by(id: cuenta_contable_id)
    return if cuenta_raiz&.estado && cuenta_raiz.is_control && cuenta_raiz.cuenta_control_id.nil?

    errors.add(:cuenta_contable, 'debe ser una cuenta raíz activa de control.')
  end

  # ============================================================================================================================================

  def self.models_includes
    includes = [ :cuenta_contable ]
    return includes
  end

  private

  def configuracion_en_uso?
    EntidadCuentaContable.exists?(configuracion_entidad_cuenta_id: id) ||
      CategoriaEntidadContable.exists?(configuracion_entidad_cuenta_id: id) ||
      TipoArticuloCuentaContable.exists?(configuracion_entidad_cuenta_id: id) ||
      LineaPlantillaAsientoAutomatico.exists?(configuracion_entidad_cuenta_id: id)
  end

  public

  # ============================================================================================================================================

  def self.filtrar( params, parametros_opcionales={} )

    res                   = Response.new
    filter_target         = params[:filter_target]

    configs_filtered      = ConfiguracionEntidadCuenta.all.where({ entidad: filter_target }).order('id ASC').includes(ConfiguracionEntidadCuenta.models_includes)

    if !configs_filtered.empty? && configs_filtered.length > 0
      res.set_data(serialize_parser(configs_filtered, parametros_opcionales))
    else
      res.set_data([])
      res.add_msg('No existen configuraciones para entidades contables con las especificaciones introducidas.')
      res.set_status(HTTP_STATUS_CODE[:ok])
    end

    return res
  end

  # =========================================================================================================================================================

  def self.create_update_configuracion_entidad_cuenta(params, configuracion_entidad_cuenta, is_save=false)

    res = Response.new
    ConfiguracionEntidadCuenta.transaction do

      configuracion_entidad_cuenta                        = ConfiguracionEntidadCuenta.where(:id => params[:cuenta_contable_id]).first_or_create if configuracion_entidad_cuenta.nil?

      configuracion_entidad_cuenta.descripcion            = params[:descripcion]          if params.has_key?(:descripcion)
      configuracion_entidad_cuenta.entidad                = params[:entidad]              if params.has_key?(:entidad)
      configuracion_entidad_cuenta.cuenta_contable_id     = params[:cuenta_contable_id]   if params.has_key?(:cuenta_contable_id)
      configuracion_entidad_cuenta.key                    = params[:key]                  if params.has_key?(:key)
      configuracion_entidad_cuenta.is_nacional            = params[:is_nacional]          if params.has_key?(:is_nacional)
      configuracion_entidad_cuenta.has_comun              = params[:has_comun]            if params.has_key?(:has_comun)
      configuracion_entidad_cuenta.has_individual         = params[:has_individual]       if params.has_key?(:has_individual)
      configuracion_entidad_cuenta.has_categoria          = params[:has_categoria]        if params.has_key?(:has_categoria)
      configuracion_entidad_cuenta.has_sub_categoria      = params[:has_sub_categoria]    if params.has_key?(:has_sub_categoria)
      configuracion_entidad_cuenta.agrupacion_default     = params[:agrupacion_default]   if params.has_key?(:agrupacion_default)
      configuracion_entidad_cuenta.valid?

      configuracion_entidad_cuenta.otras_validaciones(params)

      if configuracion_entidad_cuenta.errors.empty? && configuracion_entidad_cuenta.save!

        res.set_data(configuracion_entidad_cuenta)
        res.add_msg("Configuración entidad cuenta actualizada correctamente.")
      end

      unless configuracion_entidad_cuenta.errors.empty?
        res.add_msgs(configuracion_entidad_cuenta.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

        transaction_rollback if !configuracion_entidad_cuenta.errors.empty? || !res.status_valid
    end

    return res
  end

  # =========================================================================================================================================================

  def self.molde_cuenta(cuenta_control, descripcion, is_control=false, is_auto_created=false)
    return {
      grupo_cuenta_id: cuenta_control.grupo_cuenta_id,
      descripcion: descripcion,
      cuenta_control_id: cuenta_control.id,
      is_control: is_control,
      origen: cuenta_control.origen,
      tipo: cuenta_control.tipo,
      action: 'create',
      is_auto_created: is_auto_created
    }.with_indifferent_access
  end

  # =========================================================================================================================================================

end
