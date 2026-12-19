module Contabilidad
  class PlantillasAsientosAutomaticos
    class ErrorOperacion < StandardError; end

    BORRADORES_INICIALES = [
      { key: 'descuento_cobro_cliente', version: 1, nombre: 'Descuento financiero concedido al cobrar',
        descripcion: 'Configure la cuenta nominal de descuento aprobada y la CxC histórica. Este ajuste no modifica impuestos ni la factura fiscal.' },
      *%w[retencion_cliente retencion_suplidor].map do |key|
        { key: key, version: 1, nombre: key.humanize,
          descripcion: 'Configure los roles de la retención fiscal y de la cuenta histórica del documento. Las cuentas se resuelven al registrar la retención.' }
      end,
      *%w[anticipo_cliente anticipo_suplidor aplicacion_anticipo_cliente aplicacion_anticipo_suplidor devolucion_anticipo_cliente devolucion_anticipo_suplidor].map do |key|
        { key: key, version: 1, nombre: key.humanize,
          descripcion: 'Configure las cuentas de efectivo, anticipo y documentos históricos según los roles del evento. Sin cuentas predeterminadas.' }
      end,
      {
        key: 'liquidacion_tarjeta', version: 1, nombre: 'Liquidación local de tarjeta',
        descripcion: 'Configure el banco receptor, la comisión como gasto y el crédito a la cuenta histórica de fondos pendientes de tarjeta.'
      },
      {
        key: 'cuadre_caja_diferencia',
        version: 1,
        nombre: 'Diferencia aprobada de caja',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure la misma cuenta auxiliar de efectivo en ambos lados y las contrapartidas de sobrante y faltante. Las líneas de importe cero se omiten.'
      },
      {
        key: 'factura_venta_credito',
        version: 1,
        nombre: 'Factura de venta a crédito',
        descripcion: 'Borrador inicial. Configure CxC por cliente, ventas, descuentos e ITBIS según la política de la empresa antes de publicar.'
      },
      {
        key: 'factura_venta_contado',
        version: 1,
        nombre: 'Factura de venta de contado',
        descripcion: 'Borrador inicial. Configure las cuentas receptoras de cada forma de pago, ventas, descuentos e ITBIS antes de publicar.'
      },
      {
        key: 'recibo_ingreso',
        version: 1,
        nombre: 'Recibo de ingreso',
        descripcion: 'Borrador inicial. Configure los medios recibidos, la liquidación de la CxC histórica y la cuenta de mora antes de publicar.'
      },
      {
        key: 'pago_suplidor_local_mixto', version: 1,
        nombre: 'Pago local mixto a suplidor',
        descripcion: 'Configure el débito de CxP histórica, el crédito de efectivo en una cuenta fija y el crédito al banco de la transferencia. Sin cuentas predeterminadas.'
      },
      {
        key: 'pago_suplidor_cheque',
        version: 1,
        nombre: 'Pago local a suplidor con cheque',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito a la CxP histórica por factura y el crédito explícito al banco al emitir o a una cuenta auxiliar de cheques pendientes.'
      },
      {
        key: 'pago_suplidor_fx',
        version: 1,
        nombre: 'Pago a suplidor en moneda extranjera',
        descripcion: 'Borrador de preparación, sin cuentas predeterminadas. Configure el débito a CxP histórica, el crédito al banco FX y las líneas de ganancia y pérdida realizadas; ambas se omiten del asiento cuando su importe es cero. No se puede publicar ni ejecutar hasta completar writer, snapshots, reversa y gate.'
      },
      {
        key: 'revaluacion_bancaria_fx',
        version: 1,
        nombre: 'Revaluación por conciliación bancaria FX',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure los cuatro roles de banco y diferencias cambiarias no realizadas; el cierre FX permanece bloqueado hasta que la plantilla y la política versionada estén completas.'
      },
      {
        key: 'liquidacion_suplidor_cheque',
        version: 1,
        nombre: 'Liquidación de cheque pendiente a suplidor',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito a la cuenta histórica de cheques pendientes y crédito al banco del cheque.'
      },
      {
        key: 'factura_venta_costo_ventas',
        version: 1,
        nombre: 'Costo de ventas por salida de venta',
        descripcion: 'Borrador inicial para ventas normales y facturas adelantadas con política al_facturar. Registra por línea débito a costo de ventas y crédito a inventario usando el costo promedio móvil en moneda funcional.'
      },
      {
        key: 'regularizacion_faltante_compra',
        version: 1,
        nombre: 'Regularización de faltantes por compra',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito a COGS histórico del faltante y crédito a inventario histórico de la recepción; no se usa para CxP.'
      },
      {
        key: 'nota_credito_venta',
        version: 1,
        nombre: 'Nota de crédito de venta',
        descripcion: 'Borrador inicial para revertir roles y cuentas históricas de una factura de venta a crédito. No configura reembolsos ni devoluciones valorizadas; publique solo después de revisar el alcance admitido.'
      },
      {
        key: 'nota_credito_venta_contado',
        version: 1,
        nombre: 'Nota de crédito de venta de contado',
        descripcion: 'Configure las cuentas históricas de venta y el pasivo de saldo a favor del cliente. Publicar habilita este tratamiento; no devuelve efectivo automáticamente.'
      },
      {
        key: 'nota_debito_venta',
        version: 1,
        nombre: 'Nota de débito de venta',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure los roles históricos de ingreso, CxC y, cuando correspondan, descuento e ITBIS para ajustes monetarios.'
      },
      {
        key: 'nota_credito_compra_local',
        version: 1,
        nombre: 'Nota de crédito de compra local',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure CxP y componentes históricos de la factura, y las diferencias WAC aplicables.'
      },
      {
        key: 'nota_credito_compra_fx',
        version: 1,
        nombre: 'Nota de crédito de compra en moneda extranjera',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure los roles históricos de la factura y la CxP FX antes de publicar; las devoluciones físicas requieren snapshots WAC verificables.'
      },
      {
        key: 'factura_venta_costo_conduce_independiente_directo',
        version: 1,
        nombre: 'Costo de conduce independiente reconocido al facturar',
        descripcion: 'Borrador inicial para despachos al_facturar cuyo snapshot no tenía contabilidad activa. Configure débito a costo de ventas y crédito a inventario por artículo antes de publicar.'
      },
      {
        key: 'conduce_independiente_costo_diferido', version: 1,
        nombre: 'Costo de conduce independiente al despachar',
        descripcion: 'Configure el débito a mercancía entregada no facturada (activo) y el crédito al inventario del artículo. Sin cuentas predeterminadas.'
      },
      {
        key: 'factura_venta_costo_conduce_independiente', version: 1,
        nombre: 'Reclasificación del conduce independiente al facturar',
        descripcion: 'Configure débito a costo de ventas del artículo y crédito a la cuenta transitoria histórica del despacho. Sin cuentas predeterminadas.'
      },
      {
        key: 'recepcion_compra', version: 1, nombre: 'Recepción de compra',
        descripcion: 'Configure el débito al inventario por artículo y el crédito a mercancía recibida no facturada. Sin cuentas predeterminadas.'
      },
      {
        key: 'factura_compra_desde_recepcion', version: 1, nombre: 'Factura de compra desde recepción',
        descripcion: 'Configure el débito a la cuenta transitoria histórica de la recepción y el crédito a CxP del suplidor.'
      },
      {
        key: 'factura_compra',
        version: 1,
        nombre: 'Factura de compra',
        descripcion: 'Borrador inicial. El contador debe completar y revisar las cuentas antes de publicar.'
      },
      {
        key: 'factura_compra_contado',
        version: 1,
        nombre: 'Factura de compra de contado',
        descripcion: 'Configure las cuentas receptoras de cada forma de pago, compras e ITBIS. Los pagos locales deben sumar el total exacto.'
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
      },
      {
        key: 'inventario_ajuste_inicial',
        version: 1,
        nombre: 'Ajuste inicial de inventario',
        descripcion: 'Borrador inicial para reconocer la existencia física posterior a la apertura. Configure débito de inventario por artículo y crédito a la cuenta de contrapartida antes de publicar.'
      },
      {
        key: 'inventario_ajuste_entrada', version: 1, nombre: 'Ajuste de inventario por entrada',
        descripcion: 'Configure débito al inventario por artículo y crédito a la contrapartida aprobada para sobrantes.'
      },
      {
        key: 'inventario_ajuste_salida', version: 1, nombre: 'Ajuste de inventario por salida',
        descripcion: 'Configure débito a la contrapartida aprobada para mermas o faltantes y crédito al inventario por artículo.'
      },
      {
        key: 'produccion_conversion', version: 1, nombre: 'Costo de conversión de producción',
        descripcion: 'Configure débito al inventario terminado y crédito a la cuenta de absorción de costos de conversión.'
      },
      {
        key: 'produccion_desperdicio', version: 1, nombre: 'Desperdicio de producción a gasto',
        descripcion: 'Configure débito a la cuenta de gasto de desperdicio y crédito al inventario terminado.'
      },
      {
        key: 'transferencia_inventario_produccion',
        version: 1,
        nombre: 'Transferencia de inventario por producción',
        descripcion: 'Borrador inicial. Configure el débito al inventario del producto terminado y el crédito al inventario de cada ingrediente usando valor WAC. No incluye mano de obra, costos indirectos ni mermas.'
      },
      {
        key: 'transferencia_salida',
        version: 1,
        nombre: 'Liquidación de salida de transferencia bancaria',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito a la cuenta de tránsito publicada y crédito al banco origen.'
      },
      {
        key: 'transferencia_entrada',
        version: 1,
        nombre: 'Liquidación de entrada de transferencia bancaria',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito al banco destino y crédito a la cuenta de tránsito publicada.'
      },
      {
        key: 'deposito_traslado_caja',
        version: 1,
        nombre: 'Liquidación de depósito por traslado de caja',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito al banco del depósito y crédito a la cuenta de caja publicada.'
      },
      {
        key: 'deposito_cobro_vinculado',
        version: 1,
        nombre: 'Liquidación de depósito por cobro vinculado',
        descripcion: 'Borrador sin cuentas predeterminadas. No será operativo hasta que exista una relación verificable con la cuenta histórica del recibo.'
      },
      {
        key: 'deposito_otro',
        version: 1,
        nombre: 'Liquidación de depósito por otro origen',
        descripcion: 'Borrador sin cuentas predeterminadas. Configure débito al banco del depósito y crédito a la cuenta auxiliar seleccionada en el depósito.'
      },
      {
        key: 'deposito_fx_traslado_caja', version: 1,
        nombre: 'Liquidación FX de depósito por traslado de caja',
        descripcion: 'Borrador FX sin cuentas predeterminadas. Configure banco, valor de origen y líneas opcionales de diferencia realizada.'
      },
      {
        key: 'deposito_fx_cobro_vinculado', version: 1,
        nombre: 'Liquidación FX de depósito por cobro vinculado',
        descripcion: 'Borrador FX bloqueado hasta enlazar recibo procesado con cuenta/snapshot histórico de fondos.'
      },
      {
        key: 'deposito_fx_otro', version: 1,
        nombre: 'Liquidación FX de depósito por otro origen',
        descripcion: 'Borrador FX sin cuentas predeterminadas. Configure banco, origen y líneas opcionales de diferencia realizada.'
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
        if plantilla.key == 'pago_suplidor_fx'
          raise ErrorOperacion, 'La plantilla de pago FX permanece en preparación hasta implementar writer, snapshots, reversa y gate.'
        end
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
