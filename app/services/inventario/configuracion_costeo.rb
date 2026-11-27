module Inventario
  class ConfiguracionCosteo
    SINGLETON_KEY = 'principal'.freeze
    LOCK_KEY = 'inventario-costeo-configuracion-principal'.freeze
    METODO_COSTEO = 'promedio_ponderado_movil'.freeze

    OPCIONES = {
      itbis_recuperable: [
        { value: 'separar_credito_fiscal', label: 'Separar el ITBIS realmente recuperable como crédito fiscal', example: 'El ITBIS que la empresa puede recuperar se registra por separado y no aumenta el costo del artículo.' },
        { value: 'incluir_en_costo', label: 'Tratar el ITBIS de compra como no recuperable e incluirlo en el costo', example: 'Si el ITBIS no se puede recuperar, se suma al costo del inventario y al costo promedio del artículo.' }
      ],
      cargos_indirectos: [
        { value: 'capitalizar_prorrateados', label: 'Capitalizar y prorratear entre artículos', example: 'Los fletes y cargos de una factura se distribuyen entre los artículos comprados.' },
        { value: 'registrar_como_gasto', label: 'Registrar como gasto', example: 'Los fletes y cargos se registran como gasto y no aumentan el costo del inventario.' }
      ],
      base_prorrateo: [
        { value: 'valor_compra', label: 'Valor de compra', example: 'Un artículo que represente 70% del valor de la compra recibe 70% del flete.' },
        { value: 'cantidad_base', label: 'Cantidad en medida base', example: 'El cargo se distribuye según las unidades base que se recibieron.' },
        { value: 'asignacion_manual', label: 'Asignación manual por artículo', example: 'La persona registra cuánto del cargo corresponde a cada artículo.' }
      ],
      devoluciones_compra: [
        { value: 'revertir_costo_origen', label: 'Revertir al costo del movimiento original', example: 'La devolución de una compra reduce el inventario al costo unitario de la recepción devuelta.' },
        { value: 'promedio_vigente', label: 'Usar el promedio vigente', example: 'La devolución reduce el inventario al costo promedio del artículo en la fecha de devolución.' }
      ],
      devoluciones_venta: [
        { value: 'revertir_costo_origen', label: 'Revertir el costo original de la venta', example: 'Si la venta sacó 2 unidades a costo de 100 cada una, la devolución repone esas 2 unidades y revierte 200 de costo de venta.' },
        { value: 'promedio_vigente', label: 'Usar el promedio vigente', example: 'Si al devolver 2 unidades el promedio actual es 120, la devolución repone inventario por 240, aunque la venta original tuviera otro costo.' }
      ],
      compras_retroactivas: [
        { value: 'bloquear_si_hay_movimientos_posteriores', label: 'Bloquear si hay movimientos posteriores', example: 'Una compra con fecha anterior se rechaza si ya hay salidas después de esa fecha.' },
        { value: 'reprocesar_ledger', label: 'Reprocesar el ledger desde la fecha afectada', example: 'El sistema recalcula los costos de movimientos posteriores a la compra retroactiva.' },
        { value: 'ajuste_periodo_abierto', label: 'Registrar ajuste en el período abierto', example: 'No se alteran movimientos históricos; la diferencia se registra en el primer período abierto.' }
      ],
      inventario_negativo: [
        { value: 'bloquear', label: 'Bloquear el movimiento', example: 'Una venta que supere las existencias disponibles no se registra.' },
        { value: 'permitir_con_ultimo_costo', label: 'Permitir con el último costo conocido', example: 'La salida deja existencias negativas temporalmente y usa el último costo registrado.' },
        { value: 'permitir_costo_provisional_cero', label: 'Permitir con costo provisional cero', example: 'La salida se registra con costo cero y queda pendiente de regularización.' }
      ],
      evento_salida_factura_adelantada: [
        { value: 'al_facturar', label: 'Descontar al facturar', example: 'La factura adelanta la salida y el conduce vinculado solo documenta la entrega; no vuelve a descontar existencia.' },
        { value: 'al_conducir', label: 'Descontar al conducir', example: 'La factura adelantada no mueve existencia; el conduce descuenta cuando el artículo sale físicamente.' }
      ]
    }.freeze

    CAMPOS_POLITICA = ConfiguracionInventarioCosteo::CAMPOS_POLITICA
    ETIQUETAS = {
      cargos_indirectos: 'el tratamiento de fletes y cargos indirectos',
      devoluciones_compra: 'el tratamiento de devoluciones de compra',
      devoluciones_venta: 'el tratamiento de devoluciones de venta',
      compras_retroactivas: 'el tratamiento de compras retroactivas',
      inventario_negativo: 'la política de inventario negativo',
      evento_salida_factura_adelantada: 'el momento de descontar existencia en una factura adelantada'
    }.freeze

    class Error < StandardError; end
    class ConflictoRevision < StandardError; end

    def mostrar
      configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: SINGLETON_KEY)
      {
        configuracion: serializar(configuracion),
        configuracion_completa: configuracion&.configurada? || false,
        estado_calculo: 'no_disponible',
        diagnosticos: diagnosticos(configuracion),
        opciones: OPCIONES,
        capacidades: capacidades
      }
    end

    def guardar!(atributos:, actor:)
      raise Error, 'El usuario debe estar autenticado.' unless actor
      revision_esperada = parsear_revision(atributos[:expected_revision])
      desconocidos = atributos.keys.map(&:to_sym) - %i[
        expected_revision itbis_recuperable cargos_indirectos base_prorrateo
        devoluciones_compra devoluciones_venta compras_retroactivas inventario_negativo evento_salida_factura_adelantada
      ]
      raise Error, "Campos de configuración desconocidos: #{desconocidos.join(', ')}." if desconocidos.any?

      ConfiguracionInventarioCosteo.transaction do
        Contabilidad::AdvisoryLock.acquire!(LOCK_KEY)
        configuracion = ConfiguracionInventarioCosteo.lock.find_by(singleton_key: SINGLETON_KEY)
        revision_actual = configuracion&.revision || 0
        unless revision_actual == revision_esperada
          raise ConflictoRevision, 'La configuración cambió desde que se cargó. Recarga y vuelve a guardar.'
        end

        configuracion ||= ConfiguracionInventarioCosteo.new(singleton_key: SINGLETON_KEY, revision: 1)
        CAMPOS_POLITICA.each do |campo|
          next unless atributos.key?(campo)

          valor = atributos[campo]
          unless valor.nil? || OPCIONES.fetch(campo).any? { |opcion| opcion[:value] == valor }
            raise Error, "La política #{campo} no tiene un valor permitido."
          end
          configuracion.public_send("#{campo}=", valor)
        end
        configuracion.user_actualizacion = actor
        configuracion.revision = revision_esperada.zero? ? 1 : revision_esperada + 1
        configuracion.save!
        configuracion
      end
    rescue ActiveRecord::RecordNotUnique
      raise ConflictoRevision, 'La configuración se guardó desde otra sesión. Recarga y vuelve a guardar.'
    end

    def diagnosticos(configuracion)
      faltantes = ETIQUETAS.filter_map do |campo, etiqueta|
        next if campo == :devoluciones_venta

        "Debe escoger #{etiqueta}." if configuracion.nil? || configuracion.public_send(campo).blank?
      end
      if configuracion&.cargos_indirectos == 'capitalizar_prorrateados' && configuracion.base_prorrateo.blank?
        faltantes << 'Debe escoger la base para prorratear fletes y cargos.'
      end
      faltantes << 'Las facturas de compra nuevas pueden actualizar el saldo valorizado cuando la configuración esté completa, exista una apertura aprobada y los cargos indirectos se registren como gasto.'
      faltantes << 'Las compras con cargos indirectos configurados para capitalización se bloquean porque su prorrateo aún no está implementado.'
      faltantes << 'La edición, anulación, reproceso retroactivo y devolución de compras valorizadas aún no están habilitados.'
      if configuracion&.devoluciones_venta.blank?
        faltantes << 'La política de devoluciones de venta aún no está definida; no es necesaria para el costeo actual de compras y no se aplica a movimientos ni asientos.'
      else
        faltantes << 'La política de devoluciones de venta solo se captura para que el contador defina el criterio; aún no se aplica a movimientos ni asientos.'
      end
      faltantes << 'La política de ITBIS se aplica de forma uniforme a cada factura; las facturas que mezclen importes recuperables y no recuperables requieren clasificación por línea.'
      faltantes << 'El tratamiento del ITBIS solo se exige al registrar una compra inventariable con ITBIS positivo. Si todas sus líneas inventariables tienen ITBIS en cero, puede dejar esta opción sin configurar.'
      faltantes << 'La bandera maestra calcular_itbis se guarda en Firebase y Rails no puede verificarla; la aplicación actual usa el ITBIS enviado por línea. La validación contra esa bandera y la clasificación fiscal por línea siguen pendientes.'
      faltantes << 'Debe escoger el momento de descontar existencias para evitar descontar dos veces una factura adelantada y su conduce vinculado.' if configuracion.nil? || configuracion.evento_salida_factura_adelantada.blank?
      faltantes
    end

    def serializar(configuracion)
      {
        id: configuracion&.id,
        singleton_key: SINGLETON_KEY,
        metodo_costeo: METODO_COSTEO,
        itbis_recuperable: configuracion&.itbis_recuperable,
        cargos_indirectos: configuracion&.cargos_indirectos,
        base_prorrateo: configuracion&.base_prorrateo,
        devoluciones_compra: configuracion&.devoluciones_compra,
        devoluciones_venta: configuracion&.devoluciones_venta,
        compras_retroactivas: configuracion&.compras_retroactivas,
        inventario_negativo: configuracion&.inventario_negativo,
        evento_salida_factura_adelantada: configuracion&.evento_salida_factura_adelantada,
        revision: configuracion&.revision || 0,
        actualizado_por_id: configuracion&.user_actualizacion_id,
        updated_at: configuracion&.updated_at
      }
    end

    def capacidades
      {
        costeo_compras_habilitado: false,
        compras_nuevas_valorizadas: true,
        correccion_y_reproceso_compras_habilitados: false,
        cargos_indirectos_prorrateados_habilitados: false,
        itbis_mixto_por_linea_habilitado: false,
        devoluciones_venta: false,
        calcular_itbis_frontend_only: true,
        enforcement_itbis_linea_pendiente: true,
        politicas_capturadas_sin_aplicar: true,
        movimientos_fisicos_centralizados: false,
        flujos_integrados: {
          apertura_inicial: true,
          salida_fisica_factura_adelantada: true,
          ledger_compras: true,
          edicion_y_reversa_compras: false,
          devoluciones_venta: false,
          devoluciones_compra: false,
          salidas_ventas: false,
          devoluciones: false,
          control_stock_negativo: false,
          promedio_ponderado_movil: false
        },
        motivo: 'Las facturas de compra nuevas pueden registrar entradas valorizadas, sin prorratear cargos indirectos y solo con configuración completa y apertura aprobada. No se permiten ediciones, anulaciones ni reprocesos de esas compras. La política de devoluciones de venta solo se captura; no se aplica. Ventas, devoluciones y COGS siguen deshabilitados; por eso el costeo integral y los movimientos físicos centralizados permanecen deshabilitados.'
      }
    end

    private

    def parsear_revision(value)
      revision = Integer(value.to_s, 10)
      raise Error, 'La revisión esperada no es válida.' if revision.negative?
      revision
    rescue ArgumentError, TypeError
      raise Error, 'Debe enviar la revisión actual de la configuración.'
    end
  end
end
