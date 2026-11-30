module Inventario
  class SnapshotCuentaCostoVentasFaltante
    class Error < StandardError; end

    AGRUPACIONES = %w[individual categoria sub_categoria].freeze

    def self.resolver!(fecha_efectiva:, articulo:)
      contabilidad = system_has_contabilidad
      return snapshot_vacio if contabilidad == false
      raise Error, 'No se pudo determinar si la contabilidad está activa; la venta con faltante se bloqueó.' unless contabilidad == true

      fecha = fecha_efectiva&.to_date
      raise Error, 'La venta con faltante no tiene fecha efectiva para resolver su cuenta histórica de COGS.' unless fecha
      raise Error, 'No se encontró un artículo persistido para resolver su cuenta histórica de COGS.' unless articulo&.persisted?
      articulo = Articulo.lock.find_by(id: articulo.id)
      raise Error, 'El artículo dejó de estar disponible al congelar su cuenta histórica de COGS.' unless articulo

      plantillas = PlantillaAsientoAutomatico.vigente('factura_venta_costo_ventas', fecha).limit(2).to_a
      raise Error, 'Debe existir una sola plantilla factura_venta_costo_ventas vigente para resolver el COGS del faltante.' unless plantillas.one?

      plantilla = PlantillaAsientoAutomatico.lock.find_by(id: plantillas.first.id)
      unless plantilla&.estado && plantilla.publicada_at.present? && plantilla.vigente_desde <= fecha &&
          (plantilla.vigente_hasta.nil? || plantilla.vigente_hasta >= fecha)
        raise Error, 'La plantilla de COGS no está publicada y vigente en la fecha de la venta.'
      end
      plantilla.validar_completa!

      lineas = LineaPlantillaAsientoAutomatico.lock.where(plantilla_asiento_automatico_id: plantilla.id).order(:orden).to_a.select do |linea|
        linea.rol_contable_semantico == 'costo_ventas'
      end
      raise Error, 'La plantilla debe definir una única línea de débito COGS configurable por artículo.' unless lineas.one?

      linea = lineas.first
      unless linea.ambito == 'detalle' && linea.lado == 'debito' && linea.importe_key == 'valor_funcional' &&
          linea.selector_tipo == 'entidad_configurada' && linea.selector_entidad == 'articulo' &&
          linea.selector_key == 'costo_ventas' && linea.configuracion_entidad_cuenta_id.present?
        raise Error, 'La línea COGS de la plantilla no usa el selector histórico articulo/costo_ventas esperado.'
      end

      configuracion = ConfiguracionEntidadCuenta.lock.find_by(id: linea.configuracion_entidad_cuenta_id)
      unless configuracion&.entidad == 'articulo' && configuracion.key == 'costo_ventas'
        raise Error, 'La configuración COGS de la plantilla debe corresponder a articulo/costo_ventas.'
      end

      mappings = EntidadCuentaContable.lock.where(
        configuracion_entidad_cuenta_id: configuracion.id,
        origen_entidad_type: articulo.class.base_class.name,
        origen_entidad_id: articulo.id
      ).order(:id).to_a
      raise Error, 'El artículo tiene más de un mapping para la configuración COGS; no se puede elegir una cuenta inequívoca.' unless mappings.one?

      mapping = mappings.first
      unless mapping.cuenta_contable_id.present?
        raise Error, 'El artículo no tiene una cuenta COGS resuelta en la configuración contable seleccionada.'
      end
      unless AGRUPACIONES.include?(mapping.tipo_agrupacion_contable) && [true, false].include?(mapping.is_comun)
        raise Error, 'La agrupación contable COGS del artículo está ausente o no es válida.'
      end
      categoria = mapping.origen_categoria
      if mapping.tipo_agrupacion_contable == 'individual'
        raise Error, 'La cuenta COGS individual no debe apuntar a una categoría.' if categoria
      elsif mapping.tipo_agrupacion_contable == 'categoria'
        categoria_bloqueada = TipoArticulo.lock.find_by(id: articulo.tipo_articulo_id)
        unless categoria.is_a?(TipoArticulo) && categoria.id == categoria_bloqueada&.id
          raise Error, 'La categoría de la cuenta COGS no coincide con el tipo actual del artículo.'
        end
      elsif mapping.tipo_agrupacion_contable == 'sub_categoria'
        categoria_bloqueada = SubTipoArticulo.lock.find_by(id: articulo.sub_tipo_articulo_id)
        unless categoria.is_a?(SubTipoArticulo) && categoria.id == categoria_bloqueada&.id &&
            categoria_bloqueada&.tipo_articulo_id == articulo.tipo_articulo_id
          raise Error, 'La subcategoría de la cuenta COGS no coincide con el subtipo actual del artículo.'
        end
      end

      resolved = Contabilidad::AsientosAutomaticos::CuentaResolver.new.resolver(
        linea,
        { entidad: articulo }
      )
      cuenta = CuentaContable.lock.find_by(id: resolved[:cuenta]&.id)
      control = CuentaContable.lock.find_by(id: cuenta&.cuenta_control_id)
      grupo_cuenta = GrupoCuenta.lock.find_by(id: cuenta&.grupo_cuenta_id)
      grupo_control = GrupoCuenta.lock.find_by(id: control&.grupo_cuenta_id)
      unless cuenta&.estado && cuenta.is_control == false && control&.estado && control.is_control == true &&
          cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta_id == control.grupo_cuenta_id &&
          grupo_cuenta&.grupo == 5 && grupo_control&.grupo == 5
        raise Error, 'La cuenta COGS resuelta debe ser una auxiliar activa dentro de una cuenta control activa del grupo 5.'
      end
      unless resolved[:entidad_cuenta]&.id == mapping.id && mapping.cuenta_contable_id == cuenta.id &&
          mapping.configuracion_entidad_cuenta_id == configuracion.id && resolved[:cuenta_comun] == mapping.is_comun
        raise Error, 'La cuenta COGS resuelta no coincide con el vínculo entidad/configuración bloqueado.'
      end

      {
        contabilidad_habilitada_snapshot: true,
        cuenta_contable_costo_ventas_id: cuenta.id,
        cuenta_contable_costo_ventas_control_id: control.id,
        entidad_cuenta_contable_costo_ventas_id: mapping.id,
        configuracion_entidad_cuenta_costo_ventas_id: configuracion.id,
        configuracion_entidad_cuenta_key_snapshot: configuracion.key,
        agrupacion_costo_ventas_snapshot: mapping.tipo_agrupacion_contable,
        cuenta_comun_costo_ventas_snapshot: mapping.is_comun,
        cuenta_costo_ventas_origen_type_snapshot: mapping.origen_entidad_type,
        cuenta_costo_ventas_origen_id_snapshot: mapping.origen_entidad_id,
        cuenta_costo_ventas_categoria_type_snapshot: mapping.origen_categoria_type,
        cuenta_costo_ventas_categoria_id_snapshot: mapping.origen_categoria_id,
        plantilla_costo_ventas_id: plantilla.id,
        plantilla_costo_ventas_key_snapshot: plantilla.key,
        plantilla_costo_ventas_version_snapshot: plantilla.version,
        linea_plantilla_costo_ventas_id: linea.id
      }
    rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      ActiveRecord::RecordInvalid => error
      raise Error, "No se pudo congelar la cuenta histórica de COGS del faltante: #{error.message}"
    end

    def self.snapshot_vacio
      {
        contabilidad_habilitada_snapshot: false,
        cuenta_contable_costo_ventas_id: nil,
        cuenta_contable_costo_ventas_control_id: nil,
        entidad_cuenta_contable_costo_ventas_id: nil,
        configuracion_entidad_cuenta_costo_ventas_id: nil,
        configuracion_entidad_cuenta_key_snapshot: nil,
        agrupacion_costo_ventas_snapshot: nil,
        cuenta_comun_costo_ventas_snapshot: nil,
        cuenta_costo_ventas_origen_type_snapshot: nil,
        cuenta_costo_ventas_origen_id_snapshot: nil,
        cuenta_costo_ventas_categoria_type_snapshot: nil,
        cuenta_costo_ventas_categoria_id_snapshot: nil,
        plantilla_costo_ventas_id: nil,
        plantilla_costo_ventas_key_snapshot: nil,
        plantilla_costo_ventas_version_snapshot: nil,
        linea_plantilla_costo_ventas_id: nil
      }
    end
    private_class_method :snapshot_vacio
  end
end
