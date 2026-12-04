class Divisa < ApplicationRecord
  has_many :imagenes, :as => :origen_img, dependent: :destroy, class_name: 'Imagen'
  has_many :tasas_de_cambio, class_name: 'TasaCambio'

  validates :nombre, presence: { :message => 'Debe de especificar el nombre de la divisa.' }, uniqueness: { scope: [:estado], case_sensitive: false, :message => 'Divisa ya está registrada' }, :if => :estado
  validate :proteger_moneda_funcional_con_gl, if: :cambia_moneda_funcional?
  validate :validar_destino_moneda_funcional, if: :cambia_moneda_funcional?
  before_save :serializar_y_normalizar_moneda_funcional, if: :cambia_moneda_funcional?

  # =========================================================================================================================================================

  def self.models_includes
    includes = [:imagenes]
    return includes
  end

  # =========================================================================================================================================================

  def self.create_update_divisa(params, is_save=false )
    res                           = Response.new
    result_tasa                   = Response.new()
    Divisa.transaction do
      Contabilidad::AdvisoryLock.acquire!('divisa-moneda-funcional') if params.key?(:is_principal)

      divisa                      = Divisa.where(:id => params[:id]).first_or_create

      divisa.nombre               = params[:nombre]
      divisa.simbolo              = params[:simbolo]
      divisa.code                 = params[:code].to_s.upcase if params.has_key?(:code)
      divisa.is_principal         = params[:is_principal]   if params.has_key?(:is_principal)
      divisa.current_tasa         = params[:current_tasa]   if params.has_key?(:current_tasa)
      divisa.predeterminado       = params[:predeterminado] if params.has_key?(:predeterminado)

      divisa.valid?

      if divisa.errors.empty?
        if params.key?(:imagen)
          image = params[:imagen]
          if image.nil?
            divisa.imagenes = []
          else
            record = divisa.imagenes.first || divisa.imagenes.build
            record.assign_attributes(ImageUpload.new(image).record_attributes(divisa))
            record.save! if record.persisted?
            divisa.imagenes = [record]
          end
        else
          dependencias = [{ modelo: Imagen, key_object: 'imagenes', padre: divisa }]
          res = crear_actualizar_dependencias(dependencias, params, false) { |key_object, dependencia_data |
            divisa.imagenes = dependencia_data if key_object == 'imagenes'
          }
        end

        if res.status_valid && divisa.errors.empty? && (!is_save || (is_save && divisa.save))
          result_tasa             = TasaCambio.create_year_tasa_cambio(divisa, params[:current_tasa]) if params[:id].nil?

          res.set_data(divisa, { all: true })

          action = params[:id] ? 'actualizada' : 'creada'
          res.add_msg("Divisa #{action} correctamente.")
        end
      end

      if !divisa.errors.empty? || !res.status_valid
        res.add_msgs(res.get_msgs.to_a)
        res.add_msgs(divisa.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback if !divisa.errors.empty? || !res.status_valid

    end

    return res
  rescue ImageUpload::Invalid => error
    res.add_msg(error.message)
    res.set_status(:unprocessable_entity)
    res
  end

  # =========================================================================================================================================================
  def deactivate_or_reactivate(params)
		res         = Response.new

    unless self.predeterminado

      Divisa.transaction do
        Contabilidad::AdvisoryLock.acquire!('divisa-moneda-funcional')
        reactivando_principal = params[:status].to_boolean && !estado && is_principal
        principal_activa = Divisa.where(estado: true, is_principal: true).where.not(id: id).exists?
        otra_principal_legacy = Divisa.where(estado: false, is_principal: true).where.not(id: id).exists?

        if reactivando_principal && !principal_activa && otra_principal_legacy
          Divisa.where(estado: false, is_principal: true).update_all(is_principal: false)
          res.add_msg('Se limpiaron varias divisas históricas marcadas como principales. Seleccione una divisa activa como moneda funcional antes de reactivar esta divisa.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
        else
          self.estado = params[:status].to_boolean
          if self.save
            action = params[:status].to_boolean ? 'reactivada' : 'desactivada'

            res.add_msg("Divisa: #{self.nombre}, #{action} correctamente.")
          else
            res.add_msgs(errors.full_messages.presence || ["Error desactivando la divisa: #{self.nombre}."])
            res.set_status(HTTP_STATUS_CODE[:conflict])
            transaction_rollback
          end
        end
      end

    else
      res.add_msg("No se puede desactivar la divisa: #{self.nombre}, por que es predeterminada.")
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end


    return res

  end

  def cambia_moneda_funcional?
    will_save_change_to_is_principal? ||
      (will_save_change_to_estado? && ((estado == false && is_principal_in_database) || (estado == true && is_principal_in_database)))
  end

  def proteger_moneda_funcional_con_gl
    return unless DetalleAsientoContable.exists?

    errors.add(:is_principal, 'La moneda funcional no se puede cambiar después de iniciar movimientos contables.') if will_save_change_to_is_principal?
    if will_save_change_to_estado? && estado == false && is_principal_in_database
      errors.add(:estado, 'No se puede desactivar la moneda funcional después de iniciar movimientos contables.')
    end
  end

  def validar_destino_moneda_funcional
    if will_save_change_to_is_principal? && is_principal && !estado
      errors.add(:is_principal, 'Solo una divisa activa puede ser moneda funcional.')
      return
    end

    retirando_funcional = (will_save_change_to_is_principal? && !is_principal) ||
      (will_save_change_to_estado? && estado == false && is_principal_in_database)
    if will_save_change_to_estado? && estado == true && is_principal_in_database
      principals_activos = Divisa.where(estado: true, is_principal: true).where.not(id: id).exists?
      principals_legacy_inactivos = Divisa.where(estado: false, is_principal: true).where.not(id: id).exists?
      if !principals_activos && principals_legacy_inactivos
        errors.add(:estado, 'Hay varias divisas históricas marcadas como principales; resuelva la moneda funcional antes de reactivar esta divisa.')
      end
      return
    end
    return unless retirando_funcional

    alternativa = Divisa.where(estado: true, is_principal: true).where.not(id: id).exists?
    errors.add(:is_principal, 'Debe permanecer exactamente una divisa activa como moneda funcional.') unless alternativa
  end

  def serializar_y_normalizar_moneda_funcional
    Contabilidad::AdvisoryLock.acquire!('divisa-moneda-funcional')
    if will_save_change_to_is_principal? && is_principal
      unless estado
        errors.add(:is_principal, 'Solo una divisa activa puede ser moneda funcional.')
        throw(:abort)
      end
      Divisa.where(is_principal: true).where.not(id: id).update_all(is_principal: false)
    elsif will_save_change_to_estado? && estado == true && is_principal_in_database
      principal_activa = Divisa.where(estado: true, is_principal: true).where.not(id: id).order(:id).first
      if principal_activa
        self.is_principal = false
        Divisa.where(is_principal: true).where.not(id: principal_activa.id).update_all(is_principal: false)
      end
    elsif (will_save_change_to_is_principal? && !is_principal) || (will_save_change_to_estado? && estado == false && is_principal_in_database)
      # Desactivar la moneda funcional también cierra su selección: reactivarla
      # después no debe restaurarla automáticamente ni crear una segunda principal.
      self.is_principal = false if will_save_change_to_estado? && estado == false && is_principal_in_database
      otras = Divisa.where(estado: true, is_principal: true).where.not(id: id).order(:id).pluck(:id)
      if otras.empty?
        errors.add(:is_principal, 'Debe permanecer exactamente una divisa activa como moneda funcional.')
        throw(:abort)
      end
      self.is_principal = false if will_save_change_to_estado? && estado == false && is_principal_in_database
      Divisa.where(is_principal: true).where.not(id: otras.first).update_all(is_principal: false) if otras.any?
    end
  end

  # =========================================================================================================================================================

  def getMontoTasa(fecha)
    fecha_tasa = Date.parse(fecha.to_s)
    tasas_de_cambio.find_by(fecha_equivalente: fecha_tasa)
  end

end
