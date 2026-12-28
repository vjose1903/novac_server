module Inventario
  class ConfiguracionCosteo
    SINGLETON_KEY = 'principal'.freeze
    LOCK_KEY = 'inventario-costeo-configuracion-principal'.freeze
    METODO_COSTEO = 'promedio_ponderado_movil'.freeze

    OPCIONES = {
      itbis_recuperable: [
        { value: 'separar_credito_fiscal', label: 'Separar el ITBIS realmente recuperable como crédito fiscal', example: 'El ITBIS que la empresa puede recuperar se registra por separado y no aumenta el costo del artículo.' },
        { value: 'incluir_en_costo', label: 'Tratar el ITBIS de compra como no recuperable e incluirlo en el costo', example: 'Si el ITBIS no se puede recuperar, se suma al costo del inventario y al costo promedio del artículo.' },
        { value: 'por_linea_explicita', label: 'Seleccionar el tratamiento por línea de compra', example: 'Una línea puede separar el ITBIS recuperable y otra incluirlo en su costo. El responsable elige el tratamiento de cada línea gravada.' }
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
      { value: 'bloquear_si_hay_movimientos_posteriores', label: 'Bloquear si hay movimientos posteriores', example: 'Una compra con fecha anterior se rechaza si ya hay movimientos valorizados posteriores. El mensaje identifica el último movimiento.' },
        { value: 'reprocesar_ledger', label: 'Reprocesar el ledger desde la fecha afectada · pendiente', example: 'Requiere recalcular los costos posteriores y emitir correcciones compensatorias; todavía no está habilitado.', disabled: true },
        { value: 'ajuste_periodo_abierto', label: 'Registrar ajuste en el período abierto · pendiente', example: 'Requiere calcular y aprobar la diferencia en el primer período abierto; todavía no está habilitado.', disabled: true }
      ],
      inventario_negativo: [
        { value: 'bloquear', label: 'Bloquear el movimiento', example: 'Una venta que supere las existencias disponibles no se registra.' },
        { value: 'permitir_con_ultimo_costo', label: 'Permitir con el último costo conocido', example: 'La salida reconoce COGS y un pasivo transitorio al último costo verificable. La compra compensa el pasivo y ajusta la diferencia real.', disabled: !UltimoCosto.habilitado? },
        { value: 'permitir_costo_provisional_cero', label: 'Permitir con costo provisional cero', example: 'La venta a crédito registra las unidades disponibles y deja el resto pendiente. Una compra posterior regulariza el costo con el promedio móvil.', disabled: !PoliticaFaltantes::HABILITADA }
      ],
      orden_regularizacion_faltantes: [
        { value: 'mas_antiguo_primero', label: 'Regularizar el faltante más antiguo primero', example: 'La próxima recepción cubre primero la venta que lleva más tiempo pendiente (FIFO).' },
        { value: 'mas_reciente_primero', label: 'Regularizar el faltante más reciente primero', example: 'La próxima recepción cubre primero la venta más reciente que quedó pendiente (LIFO).' }
      ],
      tratamiento_faltantes_cierre: [
        { value: 'bloquear_cierre_con_faltantes', label: 'Bloquear el cierre mientras queden faltantes', example: 'El mes o ejercicio no puede cerrarse hasta regularizar todas las cantidades pendientes.' },
        { value: 'arrastrar_faltantes_abiertos', label: 'Arrastrar faltantes pendientes al siguiente período', example: 'El período puede cerrarse y los faltantes siguen abiertos para asignarse a futuras recepciones, conservando la fecha y el origen.' }
      ],
      evento_salida_factura_adelantada: [
        { value: 'al_facturar', label: 'Descontar al facturar', example: 'La factura adelanta la salida y el conduce vinculado solo documenta la entrega; no vuelve a descontar existencia. Con contabilidad activa, el sistema también registra WAC y costo de ventas.' },
        { value: 'al_conducir', label: 'Descontar al conducir', example: 'La factura adelantada no mueve existencia; cada conduce vinculado descuenta y valoriza la cantidad despachada. Las notas de crédito asignan lo devuelto a despachos concretos para conservar la trazabilidad del costo.' }
      ],
      existencia_inicial_articulo: [
        { value: 'ajuste_aprobado_con_costo', label: 'Ajuste aprobado con costo explícito', example: 'Un responsable registra cantidad física, costo unitario en moneda funcional y cuenta de contrapartida; al aprobar, el sistema incorpora esa existencia al promedio ponderado y genera su asiento.' },
        { value: 'compra_inicial', label: 'Registrar la existencia mediante una compra', example: 'El artículo se crea con existencia cero y el saldo entra al inventario al recibir y contabilizar la primera factura de compra del suplidor.' }
      ],
      cogs_conduce_independiente: [
        { value: 'al_conducir', label: 'Reconocer costo de venta al despachar', example: 'Al despachar, debita Costo de ventas (grupo 5) y acredita Inventario (grupo 1) por el costo WAC. La factura posterior reconoce la venta y la cuenta por cobrar sin repetir COGS. El despacho y el ingreso pueden quedar en períodos distintos.' },
        { value: 'al_facturar', label: 'Reconocer el costo al facturar', example: 'Si despachas el 30 de noviembre y facturas el 2 de diciembre, el despacho reduce WAC y registra débito a Mercancía entregada no facturada (activo del grupo 1) y crédito a Inventario (grupo 1). Al facturar en diciembre, reclasifica con débito a Costo de ventas (grupo 5) y crédito a esa cuenta transitoria. La factura no vuelve a sacar unidades ni a reducir WAC/COGS por el despacho: la salida de inventario ocurre una sola vez. Las cuentas se configuran dentro de los grupos normales 1–6; no se crea grupo 7 ni se fija una cuenta por defecto.' }
      ]
    }.freeze

    CAMPOS_POLITICA = ConfiguracionInventarioCosteo::CAMPOS_POLITICA
    ETIQUETAS = {
      cargos_indirectos: 'el tratamiento de fletes y cargos indirectos',
      devoluciones_compra: 'el tratamiento de devoluciones de compra',
      devoluciones_venta: 'el tratamiento de devoluciones de venta',
      compras_retroactivas: 'el tratamiento de compras retroactivas',
      inventario_negativo: 'la política de inventario negativo',
      evento_salida_factura_adelantada: 'el momento de descontar existencia en una factura adelantada',
      existencia_inicial_articulo: 'la forma de incorporar existencias de artículos nuevos después de aprobar la apertura',
      orden_regularizacion_faltantes: 'el orden para asignar futuras recepciones a los faltantes',
      tratamiento_faltantes_cierre: 'el tratamiento de faltantes pendientes al cerrar un período'
    }.freeze

    class Error < StandardError; end
    class ConflictoRevision < StandardError; end

    def self.mensaje_bloqueo_salida_negativa
      politica = ConfiguracionInventarioCosteo.find_by(singleton_key: SINGLETON_KEY)&.inventario_negativo
      case politica
      when nil, ''
        'Configure una política de inventario negativo antes de permitir una salida que supere las existencias disponibles.'
      when 'bloquear'
        'La política de inventario negativo está configurada para bloquear la salida que supere las existencias disponibles.'
      when 'permitir_con_ultimo_costo', 'permitir_costo_provisional_cero'
        'La política de inventario negativo seleccionada todavía no está disponible. La salida se bloqueó y no se registraron cambios.'
      else
        'La política de inventario negativo no es reconocida. La salida se bloqueó y no se registraron cambios.'
      end
    end

    def self.costo_ventas_factura_adelantada_al_conducir_habilitado?
      true
    end

    def mostrar
      configuracion = ConfiguracionInventarioCosteo.find_by(singleton_key: SINGLETON_KEY)
      {
        configuracion: serializar(configuracion),
        configuracion_completa: configuracion_operativamente_completa?(configuracion),
        estado_calculo: 'no_disponible',
        diagnosticos: diagnosticos(configuracion),
        opciones: OPCIONES,
        capacidades: capacidades(configuracion)
      }
    end

    def guardar!(atributos:, actor:)
      raise Error, 'El usuario debe estar autenticado.' unless actor
      revision_esperada = parsear_revision(atributos[:expected_revision])
      desconocidos = atributos.keys.map(&:to_sym) - %i[
        expected_revision itbis_recuperable cargos_indirectos base_prorrateo
        devoluciones_compra devoluciones_venta compras_retroactivas inventario_negativo evento_salida_factura_adelantada
        existencia_inicial_articulo cogs_conduce_independiente orden_regularizacion_faltantes tratamiento_faltantes_cierre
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
          if campo == :compras_retroactivas && %w[reprocesar_ledger ajuste_periodo_abierto].include?(valor) &&
              configuracion.public_send(campo) != valor
            raise Error, 'El reproceso de costos retroactivos y el ajuste de período abierto todavía no están disponibles.'
          end
          if campo == :inventario_negativo &&
              ((valor == 'permitir_con_ultimo_costo' && !UltimoCosto.habilitado?) ||
               (valor == 'permitir_costo_provisional_cero' && !PoliticaFaltantes::HABILITADA)) &&
              configuracion.public_send(campo) != valor
            raise Error, 'Esta política de inventario negativo todavía no está disponible para uso operativo.'
          end
          if campo == :cogs_conduce_independiente && valor == 'al_facturar' &&
              !ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
            raise Error, 'La política al_facturar para conduces independientes no está habilitada para uso operativo.'
          end
          unless valor.nil? || OPCIONES.fetch(campo).any? { |opcion| opcion[:value] == valor }
            raise Error, "La política #{campo} no tiene un valor permitido."
          end
          configuracion.public_send("#{campo}=", valor)
        end
        if %w[permitir_costo_provisional_cero permitir_con_ultimo_costo].include?(configuracion.inventario_negativo) &&
            (configuracion.orden_regularizacion_faltantes.blank? || configuracion.tratamiento_faltantes_cierre.blank?)
          raise Error, 'Seleccione el orden de regularización y el tratamiento de cierre para los faltantes.'
        end
        if configuracion.inventario_negativo == 'permitir_con_ultimo_costo'
          raise Error, 'El último costo requiere bloquear el cierre con faltantes pendientes.' unless
            configuracion.tratamiento_faltantes_cierre == 'bloquear_cierre_con_faltantes'
          UltimoCosto.politica!(fecha: Date.current)
          raise Error, 'El motor de último costo continúa cerrado.' unless UltimoCosto.habilitado?
        end
        configuracion.user_actualizacion = actor
        configuracion.revision = revision_esperada.zero? ? 1 : revision_esperada + 1
        configuracion.save!
        configuracion
      end
    rescue UltimoCosto::Error => error
      raise Error, error.message
    rescue ActiveRecord::RecordNotUnique
      raise ConflictoRevision, 'La configuración se guardó desde otra sesión. Recarga y vuelve a guardar.'
    end

    def diagnosticos(configuracion)
      faltantes = ETIQUETAS.filter_map do |campo, etiqueta|
        next if %i[devoluciones_venta existencia_inicial_articulo orden_regularizacion_faltantes tratamiento_faltantes_cierre].include?(campo)

        "Debe escoger #{etiqueta}." if configuracion.nil? || configuracion.public_send(campo).blank?
      end
      if configuracion&.cargos_indirectos == 'capitalizar_prorrateados' && configuracion.base_prorrateo.blank?
        faltantes << 'Debe escoger la base para prorratear fletes y cargos.'
      end
      if %w[permitir_costo_provisional_cero permitir_con_ultimo_costo].include?(configuracion&.inventario_negativo)
        faltantes << 'Debe escoger el orden para asignar futuras recepciones a los faltantes.' if configuracion.orden_regularizacion_faltantes.blank?
        faltantes << 'Debe escoger qué hacer con faltantes pendientes al cerrar un período.' if configuracion.tratamiento_faltantes_cierre.blank?
      end
      faltantes << 'Las compras nuevas valorizan bienes y distribuyen cargos de servicios marcados por valor, cantidad base o asignación manual según la política histórica. Requieren apertura aprobada y cuentas de compra configuradas.'
      if %w[reprocesar_ledger ajuste_periodo_abierto].include?(configuracion&.compras_retroactivas)
        faltantes << 'La política retroactiva guardada todavía no está disponible. Los movimientos anteriores a la última valoración se bloquean.'
      end
      faltantes << 'La edición y el reproceso retroactivo de compras valorizadas siguen bloqueados. Las notas y reversas admiten solo los casos con evidencia histórica verificable.'
      faltantes << (PoliticaFaltantes::HABILITADA ?
        'El costo provisional cero solo aplica a ventas normales a crédito, sin pagos, conduces ni emisión electrónica, con saldos físico y WAC conciliados.' :
        'Las facturas normales bloquean la venta si la salida física no cubre toda la cantidad facturada.')
      faltantes << 'Las ventas con artículos inventariables requieren una plantilla factura_venta_costo_ventas publicada y las cuentas de costo de ventas e inventario configuradas.'
      if configuracion&.devoluciones_venta.blank?
        faltantes << 'Debe definir la política de devolución de venta antes de aceptar una devolución inventariable con salida WAC. Esta opción no es necesaria para el costeo de compras.'
      else
        faltantes << 'La política de devolución de venta se aplica a notas de crédito vinculadas a una salida WAC; se requiere asiento COGS histórico y la plantilla de nota debe incluir los roles costo_ventas e inventario.'
      end
      faltantes << 'La política de ITBIS se aplica de forma uniforme a cada factura; las facturas que mezclen importes recuperables y no recuperables requieren clasificación por línea.'
      faltantes << 'El tratamiento del ITBIS solo se exige al registrar una compra inventariable con ITBIS positivo. Si todas sus líneas inventariables tienen ITBIS en cero, puede dejar esta opción sin configurar.'
      faltantes << 'Con contabilidad activa, el ITBIS positivo de una factura requiere un régimen fiscal vigente que indique Usa ITBIS. La clasificación de recuperabilidad por línea sigue pendiente.'
      faltantes << 'Debe escoger el momento de descontar existencias para evitar descontar dos veces una factura adelantada y su conduce vinculado.' if configuracion.nil? || configuracion.evento_salida_factura_adelantada.blank?
      if configuracion&.existencia_inicial_articulo == 'compra_inicial'
        faltantes << 'La política Compra inicial permite que la primera factura de compra cree el saldo WAC cero del artículo posterior a la apertura cuando el historial y la existencia física coinciden.'
      elsif configuracion&.existencia_inicial_articulo == 'ajuste_aprobado_con_costo'
        faltantes << 'La política elegida requiere un ajuste inicial aprobado. Para aprobarlo debe existir una plantilla vigente de ajuste inicial con débito de inventario por artículo y una cuenta fija de contrapartida.'
      else
        faltantes << 'Debe definir cómo registrar la existencia inicial positiva de artículos posteriores a la apertura.'
      end
      faltantes << 'Si una compra inicial se revierte y el saldo queda en cero, reiniciarlo requiere seleccionar la política Compra inicial. Registre los artículos con existencia cero.'
      faltantes << 'Las ventas y devoluciones valorizan el costo con promedio móvil dentro de los límites de cada flujo. La política al_facturar de conduces independientes requiere habilitación operativa del circuito.'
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
        orden_regularizacion_faltantes: configuracion&.orden_regularizacion_faltantes,
        tratamiento_faltantes_cierre: configuracion&.tratamiento_faltantes_cierre,
        evento_salida_factura_adelantada: configuracion&.evento_salida_factura_adelantada,
        existencia_inicial_articulo: configuracion&.existencia_inicial_articulo,
        cogs_conduce_independiente: configuracion&.cogs_conduce_independiente,
        revision: configuracion&.revision || 0,
        actualizado_por_id: configuracion&.user_actualizacion_id,
        updated_at: configuracion&.updated_at
      }
    end

    def capacidades(configuracion)
      compra_inicial_habilitada = configuracion&.existencia_inicial_articulo == 'compra_inicial'
      {
        costeo_compras_habilitado: false,
        compras_retroactivas_bloqueadas: configuracion&.compras_retroactivas == 'bloquear_si_hay_movimientos_posteriores',
        ajuste_periodo_abierto_habilitado: false,
        reproceso_ledger_habilitado: false,
        costo_ventas_factura_normal_habilitado: true,
        costo_ventas_factura_adelantada_al_facturar_habilitado: true,
        costo_ventas_factura_adelantada_al_conducir_habilitado: self.class.costo_ventas_factura_adelantada_al_conducir_habilitado?,
        salida_valorizada_conduce_independiente_habilitada: true,
        salida_valorizada_conduce_independiente_al_conducir_habilitada: true,
        salida_valorizada_conduce_independiente_al_facturar_habilitada: ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?,
        cogs_conduce_independiente_habilitado: true,
        cogs_conduce_independiente_estado: ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado? ? 'habilitado' : 'parcial',
        cogs_conduce_independiente_al_conducir_habilitado: true,
        cogs_conduce_independiente_al_facturar_habilitado: ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?,
        compras_nuevas_valorizadas: true,
        correccion_y_reproceso_compras_habilitados: false,
        cargos_indirectos_prorrateados_habilitados: true,
        itbis_mixto_por_linea_habilitado: true,
        devoluciones_venta: true,
        existencia_inicial_articulo: true,
        compra_inicial_articulo_habilitada: compra_inicial_habilitada,
        ajuste_inicial_aprobado_habilitado: true,
        calcular_itbis_frontend_only: false,
        enforcement_itbis_linea_pendiente: true,
        politicas_capturadas_sin_aplicar: true,
        movimientos_fisicos_centralizados: false,
        flujos_integrados: {
          apertura_inicial: true,
          salida_fisica_factura_adelantada: true,
          salida_wac_factura_adelantada_al_facturar: true,
          salida_wac_factura_adelantada_al_conducir: self.class.costo_ventas_factura_adelantada_al_conducir_habilitado?,
          costo_ventas_factura_adelantada_al_facturar: true,
          costo_ventas_factura_adelantada_al_conducir: self.class.costo_ventas_factura_adelantada_al_conducir_habilitado?,
          cogs_factura_adelantada_al_facturar: true,
          cogs_conduce_independiente: true,
          cogs_conduce_independiente_al_conducir: true,
          cogs_conduce_independiente_al_facturar: ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?,
          ledger_compras: true,
          edicion_y_reversa_compras: false,
          devoluciones_venta: true,
          devoluciones_compra: false,
          salidas_ventas: true,
          costo_ventas_factura_normal: true,
          existencia_inicial_articulo: true,
          compra_inicial_articulo: compra_inicial_habilitada,
          ajuste_inicial_aprobado_articulo: true,
          devoluciones: false,
          control_stock_negativo: PoliticaFaltantes::HABILITADA,
          regularizacion_faltantes_compra: PoliticaFaltantes::HABILITADA,
          reversa_compra_con_faltantes: PoliticaFaltantes::HABILITADA,
          promedio_ponderado_movil: false
        },
        motivo: 'Los conduces independientes y las asignaciones a facturas a crédito conservan la evidencia histórica y evitan duplicar costo. Las compras nuevas admiten bienes, servicios y cargos indirectos; las notas físicas con cargos capitalizados requieren evidencia y compensación explícita. El reproceso retroactivo sigue bloqueado. La política independiente al_facturar depende de la habilitación operativa.'
      }
    end

    def configuracion_operativamente_completa?(configuracion)
      configuracion&.configurada? || false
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
