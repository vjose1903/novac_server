module Contabilidad
  class PlantillasAsientosAutomaticos
    class ErrorOperacion < StandardError; end

    BORRADORES_INICIALES = [
      {
        key: 'factura_compra',
        version: 1,
        nombre: 'Factura de compra',
        descripcion: 'Borrador inicial. El contador debe completar y revisar las cuentas antes de publicar.'
      },
      {
        key: 'factura_compra_contado_efectivo',
        version: 1,
        nombre: 'Factura de compra de contado en efectivo',
        descripcion: 'Borrador inicial para compras locales pagadas íntegramente en efectivo. El contador debe completar y revisar las cuentas antes de publicar.'
      },
      {
        key: 'factura_compra_credito_extranjera',
        version: 1,
        nombre: 'Factura de compra a crédito en moneda extranjera',
        descripcion: 'Borrador inicial para compras extranjeras a crédito. El contador debe elegir las cuentas en moneda funcional y revisar la regla antes de publicar.'
      }
    ].freeze

    def preparar_borradores_faltantes!
      PlantillaAsientoAutomatico.transaction do
        resultados = BORRADORES_INICIALES.map do |definicion|
          key = definicion.fetch(:key)
          version = definicion.fetch(:version)
          AdvisoryLock.acquire!("plantilla-asiento-automatico:#{key}")
          existente = PlantillaAsientoAutomatico.lock.find_by(key: key, version: version)
          next { key: key, version: version, estado: 'existente', id: existente.id } if existente

          plantilla = PlantillaAsientoAutomatico.create!(
            key: key,
            nombre: definicion.fetch(:nombre),
            descripcion: definicion.fetch(:descripcion),
            version: version,
            vigente_desde: Date.current,
            estado: false
          )
          { key: key, version: version, estado: 'creado', id: plantilla.id }
        end
        { plantillas: resultados }
      end
    end

    ATRIBUTOS_LINEA = %i[
      orden concepto lado importe_key ambito omitir_si_cero selector_tipo selector_entidad selector_key
      cuenta_contable_id configuracion_entidad_cuenta_id
    ].freeze

    def crear!(atributos:, lineas: nil)
      PlantillaAsientoAutomatico.transaction do
        plantilla = PlantillaAsientoAutomatico.new(atributos)
        plantilla.estado = false
        plantilla.save!
        reemplazar_lineas!(plantilla, lineas) unless lineas.nil?
        plantilla
      end
    end

    def actualizar!(plantilla:, atributos:, lineas: nil)
      PlantillaAsientoAutomatico.transaction do
        plantilla.lock!
        asegurar_borrador!(plantilla)
        plantilla.assign_attributes(atributos)
        plantilla.estado = false
        plantilla.save!
        reemplazar_lineas!(plantilla, lineas) unless lineas.nil?
        plantilla
      end
    end

    def publicar!(plantilla:)
      PlantillaAsientoAutomatico.transaction do
        lock_plantilla_por_clave!(plantilla)
        asegurar_borrador!(plantilla)
        plantilla.validar_completa!

        anteriores = PlantillaAsientoAutomatico.activas
          .where(key: plantilla.key)
          .where.not(id: plantilla.id)
          .where('vigente_hasta IS NULL OR vigente_hasta >= ?', plantilla.vigente_desde)
          .order(:version).lock.to_a

        anteriores.each do |anterior|
          if anterior.vigente_desde >= plantilla.vigente_desde
            raise ErrorOperacion, 'La fecha de vigencia de la nueva versión debe ser posterior al inicio de la versión activa.'
          end

          anterior.update!(vigente_hasta: plantilla.vigente_desde - 1.day)
        end

        plantilla.update!(estado: true)
        plantilla
      end
    end

    def archivar!(plantilla:)
      PlantillaAsientoAutomatico.transaction do
        lock_plantilla_por_clave!(plantilla)
        raise ErrorOperacion, 'Solo se pueden archivar versiones publicadas.' unless plantilla.publicada_at_in_database.present?

        plantilla.update!(estado: false)
        plantilla
      end
    end

    def crear_version!(plantilla:, vigente_desde:)
      PlantillaAsientoAutomatico.transaction do
        key = PlantillaAsientoAutomatico.where(id: plantilla.id).pick(:key)
        raise ActiveRecord::RecordNotFound unless key
        AdvisoryLock.acquire!("plantilla-asiento-automatico:#{key}")
        origen = PlantillaAsientoAutomatico.where(id: plantilla.id).lock.first!
        raise ErrorOperacion, 'La plantilla cambió concurrentemente; vuelva a intentar.' if origen.key != key
        raise ErrorOperacion, 'Solo se puede versionar una plantilla publicada.' unless origen.publicada_at_in_database.present?

        fecha_inicio = parse_fecha!(vigente_desde)
        if fecha_inicio <= origen.vigente_desde
          raise ErrorOperacion, 'La nueva versión debe iniciar después de la versión publicada.'
        end

        versiones = PlantillaAsientoAutomatico.where(key: origen.key).order(:version).lock.to_a
        nueva = PlantillaAsientoAutomatico.new(
          key: origen.key,
          nombre: origen.nombre,
          descripcion: origen.descripcion,
          version: versiones.map(&:version).max.to_i + 1,
          vigente_desde: fecha_inicio,
          estado: false
        )
        nueva.save!

        origen.lineas_plantillas_asientos_automaticos.each do |linea|
          nueva.lineas_plantillas_asientos_automaticos.create!(
            linea.attributes.slice(*ATRIBUTOS_LINEA.map(&:to_s))
          )
        end
        nueva
      end
    end

    private

    def asegurar_borrador!(plantilla)
      return unless plantilla.publicada_at_in_database.present?

      raise ErrorOperacion, 'Una versión publicada es inmutable; cree una nueva versión.'
    end

    def lock_plantilla_por_clave!(plantilla)
      key = PlantillaAsientoAutomatico.where(id: plantilla.id).pick(:key)
      raise ActiveRecord::RecordNotFound unless key
      AdvisoryLock.acquire!("plantilla-asiento-automatico:#{key}")
      plantilla.lock!
      raise ErrorOperacion, 'La plantilla cambió concurrentemente; vuelva a intentar.' if plantilla.key != key
    end

    def reemplazar_lineas!(plantilla, lineas)
      plantilla.lineas_plantillas_asientos_automaticos.each(&:destroy!)
      Array(lineas).each do |linea|
        valores = linea.to_h.symbolize_keys.slice(*ATRIBUTOS_LINEA)
        plantilla.lineas_plantillas_asientos_automaticos.create!(valores)
      end
    end

    def parse_fecha!(fecha)
      Date.parse(fecha.to_s)
    rescue ArgumentError, TypeError
      raise ErrorOperacion, 'La fecha de vigencia no es válida.'
    end
  end
end
