class CatalogoDeCuentas < ApplicationRecord

  def self.create_catalogo_de_cuentas_default
    res                                 = Response.new
    CatalogoDeCuentas.transaction do
      Contabilidad::AdvisoryLock.acquire!('catalogo-cuentas-default')

      all_grupos = GrupoCuenta.where({ estado: true })
      if all_grupos.empty?
        G_CATALOGO_DEFAULT.each do | grupo |
          declaracion_grupo             = grupo[:clasificacion_financiera]
          parametros_grupo               = grupo.except(:clasificacion_financiera).with_indifferent_access
          temp_grupo_cuenta             = GrupoCuenta.create_update_grupo_cuenta(parametros_grupo, true)

          if temp_grupo_cuenta.status_valid
            grupo_cuenta                = temp_grupo_cuenta.get_data.as_json.with_indifferent_access
            grupo_cuenta_db             = GrupoCuenta.find_by_id(grupo_cuenta[:id])

            primera_cuenta_contable     = grupo_cuenta[:cuentas_contables].as_json.first.with_indifferent_access
            primera_cuenta_contable_db  = CuentaContable.find_by_id(primera_cuenta_contable[:id])

            Contabilidad::ClasificacionesFinancierasCuentas.new.guardar_default!(
              cuenta: primera_cuenta_contable_db,
              declaracion: declaracion_grupo
            )

            resultado                   = CatalogoDeCuentas.create_cuentas_default(grupo[:cuentas_contables], grupo_cuenta_db, primera_cuenta_contable_db)

            unless resultado.status_valid
              res.add_msgs(resultado.get_msgs.to_a)
              res.set_status(HTTP_STATUS_CODE[:conflict])
              transaction_rollback
            end

          else
            res.add_msgs(temp_grupo_cuenta.get_msgs.to_a)
            res.set_status(HTTP_STATUS_CODE[:conflict])
            transaction_rollback
          end
        end

      else
        res.add_msg("Solo se puede crear el catalogo por defecto una sola vez.")
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      if res.status_valid
        TipoArticulo.find_each do |tipo_articulo|
          resultado = TipoArticulo.create_update_tipo_articulo(tipo_articulo.attributes.with_indifferent_access, true)
          next if resultado.status_valid

          res.add_msgs(resultado.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          break
        end
      end

      if res.status_valid
        SubTipoArticulo.find_each do |sub_tipo_articulo|
          resultado = SubTipoArticulo.create_update_sub_tipo_articulo(sub_tipo_articulo.attributes.with_indifferent_access, sub_tipo_articulo.tipo_articulo)
          next if resultado.status_valid

          res.add_msgs(resultado.get_msgs.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
          break
        end
      end

      if res.status_valid
        begin
          Contabilidad::PlantillasAsientosAutomaticos.new.preparar_borradores_faltantes!
          res.add_msg('Catálogo creado y borradores de contabilización de compras preparados para configuración.')
        rescue ActiveRecord::RecordInvalid, Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion => error
          res.add_msg(error.message)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
      end

      transaction_rollback unless res.status_valid
    end

    return res
  rescue ActiveRecord::RecordInvalid => error
    res ||= Response.new
    res.add_msgs(error.record.errors.full_messages)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  rescue Contabilidad::ClasificacionesFinancierasCuentas::ErrorOperacion => error
    res ||= Response.new
    res.add_msg(error.message)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  # =========================================================================================================================================================

  def self.create_cuentas_default(cuentas_contables, grupo_cuenta, cuenta_control)
    res = Response.new

    cuentas_contables.each do | cuenta |
      declaracion                  = cuenta[:clasificacion_financiera]
      parametros_cuenta            = cuenta.except(:clasificacion_financiera)
      next_cuenta_contable         = { grupo_cuenta_id: grupo_cuenta.id, cuenta_control_id: cuenta_control.id, **parametros_cuenta, action: 'create' }.with_indifferent_access

      temp_cuenta_contable         = CuentaContable.create_update_cuenta_contable(next_cuenta_contable, grupo_cuenta, true)

      if temp_cuenta_contable.status_valid
        cuenta_contable            = temp_cuenta_contable.get_data.as_json.with_indifferent_access
        cuenta_contable_db         = CuentaContable.find_by_id(cuenta_contable[:id])

        Contabilidad::ClasificacionesFinancierasCuentas.new.guardar_default!(
          cuenta: cuenta_contable_db,
          declaracion: declaracion
        )

        next_config_entidad_cuenta = G_CONFIG_ENTIDAD_CUENTA.find { | config | config[:cuenta_contable_descripcion] == cuenta_contable_db.descripcion }

        if !next_config_entidad_cuenta.nil?
          config                   = { cuenta_contable_id: cuenta_contable_db.id, **next_config_entidad_cuenta }.with_indifferent_access
          config.delete(:id) if config.has_key?(:id)

          resultado                = ConfiguracionEntidadCuenta.create_update_configuracion_entidad_cuenta(config, nil, true)

          CatalogoDeCuentas.renderError(res, resultado) unless resultado.status_valid
        end

        unless cuenta[:cuentas_contables].nil?
          resultado                = CatalogoDeCuentas.create_cuentas_default(cuenta[:cuentas_contables], grupo_cuenta, cuenta_contable_db)
          CatalogoDeCuentas.renderError(res, resultado) unless resultado.status_valid
        end

      else
        CatalogoDeCuentas.renderError(res, temp_cuenta_contable)
      end

    end

    return res
  end

  # =========================================================================================================================================================

  def self.renderError(res, resultado)
    res.add_msgs(resultado.get_msgs.to_a)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    return res
  end

end
