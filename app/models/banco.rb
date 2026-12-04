class Banco < ApplicationRecord

  has_many :cuentas_bancarias

  validates :nombre,  presence: true, uniqueness: { scope: [:estado], case_sensitive: false, :message => "Banco ya está registrado." },              :if => :estado
  validates :rnc,     uniqueness: { scope: [:estado], case_sensitive: false, :message => "RNC ya está registrado, en otro banco." }, if: -> { estado && rnc.present? }

  def otras_validaciones(params)
    if params.obj_has?(:validate_rnc) && params[:validate_rnc] == true && is_empty?(params[:rnc])
      self.errors.add(:rnc, :blank)
    end
  end

  def self.create_update_banco(params, is_save=false)
    res                                 = Response.new
    Banco.transaction do
      Contabilidad::AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      banco                             = Banco.where(:id => params[:id]).first_or_create

      banco.nombre                      = params[:nombre]
      banco.rnc                         = params[:rnc]
      banco.comentario                  = params[:comentario]
      banco.telefono                    = params[:telefono]
      banco.direccion                   = params[:direccion]
      banco.ejecutivo_cuenta            = params[:ejecutivo_cuenta]
      banco.telefono_ejecutivo_cuenta   = params[:telefono_ejecutivo_cuenta]
      banco.valid?
      banco.otras_validaciones(params)

      if banco.errors.empty?

        cuentas_recibidas = Array(params[:cuentas_bancarias])
        ids_recibidos = cuentas_recibidas.filter_map { |item| item[:id] if item.respond_to?(:[]) }.map(&:to_s)
        cuentas_legacy_omitidas = if banco.persisted? && params.key?(:cuentas_bancarias)
          banco.cuentas_bancarias.to_a.select { |cuenta| !ids_recibidos.include?(cuenta.id.to_s) && cuenta.tiene_detalles_gl? }
        else
          []
        end
        cuentas_legacy_reconfiguradas = if banco.persisted? && params.key?(:cuentas_bancarias)
          cuentas_recibidas.filter_map do |item|
            next unless item.respond_to?(:[]) && item[:id].present?

            cuenta = banco.cuentas_bancarias.find { |actual| actual.id.to_s == item[:id].to_s }
            next unless cuenta

            atributos_vinculo = %i[banco_id divisa_id cuenta_contable_id cuenta_contable_prima_id estado]
            cambios_vinculo = atributos_vinculo.any? do |atributo|
              item.key?(atributo) && item[atributo].to_s != cuenta.public_send(atributo).to_s
            end
            estado_inactivo = item.key?(:estado) && %w[false 0].include?(item[:estado].to_s.downcase)
            cambio_estado_con_movimientos = estado_inactivo && cuenta.tiene_detalles_gl?
            (cambio_estado_con_movimientos || (cambios_vinculo && cuenta.legacy_gl_sin_evidencia?)) ? cuenta : nil
          end
        else
          []
        end

        if cuentas_legacy_omitidas.any? || cuentas_legacy_reconfiguradas.any?
          res.add_msg('No se pueden quitar ni desactivar cuentas bancarias con movimientos GL, ni reconfigurar vínculos con movimientos legacy sin evidencia monetaria.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
        else
          dependencias = [{modelo: CuentaBancaria, key_object: "cuentas_bancarias", padre: banco }]

          res = crear_actualizar_dependencias(dependencias, params) { | key_object, dependencia_data |
            banco.cuentas_bancarias = dependencia_data if key_object == 'cuentas_bancarias'
          }
        end

        if res.status_valid && (!is_save || ( is_save && banco.save! ))
          res.set_data(serialize_parser(banco, { all: true }))

          action = params[:id] ? 'actualizado' : 'creado'
          res.add_msg("Banco #{action} correctamente.")
        end
      end

      unless banco.errors.empty?
        res.add_msgs(banco.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end


      transaction_rollback if !banco.errors.empty? || !res.status_valid
    end

    return res
  end

  # ============================================================================================================================================

  def self.filtrarBancos(params, pagination_params)
    res    = Response.new(pagination_params)
    arg    = params[:arg]

    search_term = "%#{Banco.sanitize_sql_like(arg.to_s.strip)}%"
    bancos = Banco
              .where("lower(bancos.nombre || ' ' || coalesce(bancos.rnc, '')) LIKE lower(?) AND bancos.estado = ?", search_term, true)
              .order('bancos.id ASC')

    if bancos.exists?
      res.set_data(bancos, {all: true})
    else
      res.set_data([])
      cantidad_registros = Banco.where({ estado: true }).count
      res.add_msg(cantidad_registros == 0 ? 'No existen bancos registrados.' : 'No existe banco con las especificaciones introducidas')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

end
