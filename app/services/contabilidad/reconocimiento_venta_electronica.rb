module Contabilidad
  # La política elegida difiere los efectos hasta un resultado fiscal definitivo.
  # Este servicio nunca transmite ni modifica la fecha del documento.
  class ReconocimientoVentaElectronica
    class Error < StandardError; end

    CABECERA = %w[id tipo tipo_factura_id cliente_id user_id numero_comprobante numero_factura condicion serie
      fecha_equivalente fecha_vencimiento total_factura itbis descuento Bruto divisa_id total_divisa_decimal
      total_funcional_decimal itbis_funcional_decimal descuento_funcional_decimal divisa_funcional_id
      is_adelantada is_nota is_viaje is_external pre_factura cotizacion balance pagada devuelta].freeze
    DETALLE = %w[id articulo_id codigo unidad cantidad cantidad_en_unidades total itbis precio costo descuento_valor
      descuento_porciento calcular_saco calcular_itbis_snapshot is_devuelto is_defectuoso
      total_funcional_decimal itbis_funcional_decimal descuento_funcional_decimal].freeze

    def self.habilitada?
      ENV.fetch('NOVAC_VENTA_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true'
    end

    def self.contado_mixto_habilitado?
      ENV.fetch('NOVAC_VENTA_CONTADO_MIXTO_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true'
    end

    def self.contado_tarjeta_habilitado?
      ENV.fetch('NOVAC_VENTA_CONTADO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true'
    end

    def self.contado_efectivo_tarjeta_habilitado?
      ENV.fetch('NOVAC_VENTA_CONTADO_EFECTIVO_TARJETA_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true'
    end

    def self.contado_efectivo_tarjeta_local?(pagos, total: nil)
      filas = Array(pagos)
      return false unless filas.length == 2 && filas.map { |p| MetodoDePago.valor(p, :forma_pago) }.sort == %w[Efectivo Tarjeta]
      return false if filas.any? { |p| %i[divisa_id tasa_cambio_id tasa_aplicada cuenta_bancaria_id].any? { |k| MetodoDePago.valor(p, k).present? } }

      montos = filas.map { |p| BigDecimal(MetodoDePago.valor(p, :monto).to_s) }
      montos.all? { |m| m.finite? && m.positive? && m == m.round(2) } &&
        (total.nil? || montos.sum == BigDecimal(total.to_s).round(2))
    rescue ArgumentError, TypeError, NoMethodError
      false
    end

    def self.contado_tarjeta_local?(pagos, total: nil)
      filas = Array(pagos)
      return false unless filas.one? && MetodoDePago.valor(filas.first, :forma_pago) == 'Tarjeta'
      return false if %i[divisa_id tasa_cambio_id tasa_aplicada cuenta_bancaria_id].any? { |k| MetodoDePago.valor(filas.first, k).present? }

      monto = BigDecimal(MetodoDePago.valor(filas.first, :monto).to_s)
      monto.finite? && monto.positive? && monto == monto.round(2) && (total.nil? || monto == BigDecimal(total.to_s).round(2))
    rescue ArgumentError, TypeError, NoMethodError
      false
    end

    # Local mixed payments must be exact and fully represented by explicit
    # payment mappings. No change, FX, card settlement or cheque lifecycle.
    def self.contado_mixto_local?(pagos, total: nil)
      filas = Array(pagos)
      return false unless filas.length == 2
      return false unless filas.map { |p| MetodoDePago.valor(p, :forma_pago) }.sort == %w[Efectivo Transferencia]
      return false if filas.any? { |p| %i[divisa_id tasa_cambio_id tasa_aplicada cuenta_bancaria_id].any? { |k| MetodoDePago.valor(p, k).present? } }

      montos = filas.map { |p| BigDecimal(MetodoDePago.valor(p, :monto).to_s) }
      montos.all? { |m| m.finite? && m.positive? && m == m.round(2) } &&
        (total.nil? || montos.sum == BigDecimal(total.to_s).round(2))
    rescue ArgumentError, TypeError, NoMethodError
      false
    end

    def self.conduces_diferidos_habilitados?
      ENV.fetch('NOVAC_VENTA_CONDUCES_DIFERIDOS_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true' &&
        ConfiguracionInventarioCosteo.al_facturar_conduce_independiente_habilitado?
    end

    def self.alcance_conduces!(detalles)
      ids = detalles.flat_map { |d| Array(d[:asignaciones_conduces]).map { |a| a[:detalle_conduce_id] } }
      despachos = DetalleConduce.where(id: ids).distinct.to_a
      modos = despachos.map { |d| [d.cogs_conduce_independiente_snapshot, d.contabilidad_habilitada_snapshot] }.uniq
      raise Error, 'Los conduces deben conservar un único modo contable verificable.' unless
        ids.all?(&:present?) && despachos.size == ids.map(&:to_s).uniq.size && modos.one? && modos.first.last == true

      case modos.first.first
      when 'al_conducir' then 'conduces'
      when 'al_facturar' then 'conduces_diferidos'
      else raise Error, 'La política histórica del conduce no es compatible.'
      end
    end

    # Solo para la creación validada o la aplicación de una reserva del mismo alcance.
    def self.conduces_electronicos_autorizados?(factura_id: nil, politica: nil)
      gate = lambda do |alcance|
        case alcance
        when 'conduces_diferidos' then conduces_diferidos_habilitados?
        when 'conduces' then ENV.fetch('NOVAC_VENTA_CONDUCES_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true'
        else false
        end
      end
      if factura_id
        return false unless Thread.current[:novac_aplicando_reconocimiento_electronico] == factura_id

        alcance = ::ReconocimientoVentaElectronica.where(cabecera_factura_id: factura_id, estado: 'pendiente')
          .joins(:configuracion_reconocimiento_electronico).pick('configuraciones_reconocimiento_electronico.alcance')
        gate.call(alcance) && (politica.nil? || politica == (alcance == 'conduces' ? 'al_conducir' : 'al_facturar'))
      else
        Thread.current[:novac_conduces_electronicos] == true &&
          (politica ? gate.call(politica == 'al_facturar' ? 'conduces_diferidos' : politica == 'al_conducir' ? 'conduces' : nil) :
            gate.call('conduces') || gate.call('conduces_diferidos'))
      end
    end

    def self.configurar!(atributos:, actor:, alcance: 'credito')
      raise Error, 'Se requiere un usuario activo para configurar el reconocimiento.' unless actor&.id && User.exists?(id: actor.id, estado: true)

      fecha = Date.iso8601(atributos.fetch(:vigente_desde).to_s)
      raise Error, 'La vigencia debe comenzar el primer día de un mes.' unless fecha.day == 1
      raise Error, 'No se permiten vigencias anteriores al mes actual.' if fecha < Date.current.beginning_of_month

      ConfiguracionReconocimientoElectronico.transaction do
        AdvisoryLock.acquire!('configuracion-reconocimiento-electronico')
        anterior = ConfiguracionReconocimientoElectronico.where(alcance: alcance).order(version: :desc).first
        raise Error, 'La nueva vigencia debe ser posterior a la última registrada.' if anterior && fecha <= anterior.vigente_desde

        version = ConfiguracionReconocimientoElectronico.maximum(:version).to_i + 1
        ConfiguracionReconocimientoElectronico.create!(atributos.merge(vigente_desde: fecha, alcance: alcance,
          version: version, actor: actor))
      end
    rescue KeyError, Date::Error, ArgumentError, ActiveRecord::RecordInvalid => error
      raise Error, error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : 'La configuración de reconocimiento es inválida.'
    end

    def self.validar_solicitud!(params)
      contado = (params[:condicion] || params['condicion']).to_s == 'Contado'
      p = (params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h).with_indifferent_access
      fx = p[:divisa_id].present? && !Divisa.exists?(id: p[:divisa_id], estado: true, is_principal: true)
      conduces = Array(p[:detalle_facturas]).any? { |d| d.respond_to?(:[]) && Array(d[:asignaciones_conduces]).any? }
      habilitada = if fx
        !contado && !conduces && ENV.fetch('NOVAC_VENTA_FX_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true' && FeatureGateMonedaExtranjera::VENTAS_FX_HABILITADAS
      elsif conduces
        alcance = alcance_conduces!(Array(p[:detalle_facturas]))
        !contado && (alcance == 'conduces_diferidos' ? conduces_diferidos_habilitados? :
          ENV.fetch('NOVAC_VENTA_CONDUCES_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true')
      elsif contado
        pagos = p[:metodos_de_pago]
        if contado_efectivo_tarjeta_local?(pagos)
          contado_efectivo_tarjeta_habilitado?
        elsif contado_tarjeta_local?(pagos)
          contado_tarjeta_habilitado?
        elsif contado_mixto_local?(pagos)
          contado_mixto_habilitado?
        else
          ENV.fetch('NOVAC_VENTA_CONTADO_ELECTRONICA_CONTABLE_HABILITADA', 'false') == 'true'
        end
      else
        habilitada?
      end
      raise Error, 'La venta electrónica con contabilidad requiere una política aprobada de reconocimiento.' unless habilitada
      raise Error, 'El servicio de envío electrónico debe estar habilitado para reconocer la venta.' unless
        ActiveModel::Type::Boolean.new.cast(ENV.fetch('USE_DGII_MICROSERVICE', 'true'))
      p = (params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h).with_indifferent_access
      boolean = ActiveModel::Type::Boolean.new
      flags = %i[is_external is_adelantada is_nota is_viaje pagada tiene_nota]
      incompatible = flags.any? { |key| boolean.cast(p[key]) == true } ||
        ((p[:pre_factura].present? || p[:cotizacion].present?) &&
          !(ConversionInformativa.electronica_habilitada? && !fx && !contado && !conduces)) || Array(p[:movimientos_viaje]).any? ||
        (contado ? !(MetodoDePago.todos_en_efectivo?(p[:metodos_de_pago]) || contado_mixto_local?(p[:metodos_de_pago]) || contado_tarjeta_local?(p[:metodos_de_pago]) || contado_efectivo_tarjeta_local?(p[:metodos_de_pago])) || Array(p[:metodos_de_pago]).any? { |m| %i[divisa_id tasa_cambio_id tasa_aplicada cuenta_bancaria_id].any? { |k| MetodoDePago.valor(m, k).present? } } : Array(p[:metodos_de_pago]).any?) ||
        !%w[Crédito Contado].include?(p[:condicion].to_s)
      detalles = Array(p[:detalle_facturas])
      if conduces && detalles.any? { |d| !d.respond_to?(:[]) || Array(d[:asignaciones_conduces]).empty? }
        raise Error, 'Todas las líneas deben estar cubiertas por conduces independientes.'
      end
      incompatible ||= detalles.empty? || detalles.any? do |d|
        next true unless d.respond_to?(:with_indifferent_access)

        d = d.with_indifferent_access
        boolean.cast(d[:vende_sin_inventario]) == true || boolean.cast(d[:is_devuelto]) == true ||
          boolean.cast(d[:is_defectuoso]) == true || d[:recepcion_compra_detalle_id].present? ||
          (!conduces && Array(d[:asignaciones_conduces]).any?)
      end
      raise Error, 'La venta electrónica contiene una combinación de operaciones no compatible.' if incompatible
      tipo = TipoFactura.find_by(id: p[:tipo_factura_id])
      documento = TipoFactura.find_by(id: p[:FACTURA_DE])
      unless tipo && documento && tipo.serie == 'electronica' && documento.serie == 'electronica' &&
          %w[factura_de_credito_fiscal factura_de_consumo].include?(tipo.key) && documento.key == (contado ? 'venta_contado' : 'venta_credito')
        raise Error, 'El tipo de documento no corresponde a una venta electrónica compatible.'
      end
      principales = Divisa.where(estado: true, is_principal: true).limit(2).to_a
      unless principales.one? && (fx ? Divisa.exists?(id: p[:divisa_id], estado: true) : p[:divisa_id].blank? || p[:divisa_id].to_s == principales.first.id.to_s)
        raise Error, 'El reconocimiento electrónico solo admite la moneda funcional activa.'
      end
      true
    end

    def self.registrar_pendiente!(factura:, actor:, job:)
      raise Error, 'Se requiere un autor activo y verificable.' unless actor&.id && actor.id == factura.user_id && User.exists?(id: actor.id, estado: true)
      fecha = factura.fecha_equivalente&.to_date
      raise Error, 'La venta no tiene fecha contable válida.' unless fecha
      PeriodoFiscal.with_open_period_for!(fecha)
      AdvisoryLock.acquire!('configuracion-reconocimiento-electronico')
      contado = factura.condicion == 'Contado'
      fx = MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura)
      conduces = AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas: { cabecera_factura_id: factura.id }).exists?
      alcance = nil
      if conduces
        asignaciones = AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas: { cabecera_factura_id: factura.id }).to_a
        modos = asignaciones.map(&:modo_cogs).uniq
        raise Error, 'Se requieren conduces contables homogéneos de una venta local a crédito.' unless !fx && !contado && modos.one? &&
          %w[al_conducir al_facturar_diferido].include?(modos.first)
        alcance = modos.first == 'al_conducir' ? 'conduces' : 'conduces_diferidos'
        raise Error, 'El reconocimiento de conduces diferidos está bloqueado.' if alcance == 'conduces_diferidos' && !conduces_diferidos_habilitados?
        asignaciones.each { |a| AsignacionConduceFactura.validar_cogs_historico!(a.detalle_conduce) } if alcance == 'conduces'
      end
      if contado
        pagos = factura.metodos_de_pago.order(:id).lock.to_a
        mixto = contado_mixto_local?(pagos, total: factura.total_factura)
        tarjeta = contado_tarjeta_local?(pagos, total: factura.total_factura)
        efectivo_tarjeta = contado_efectivo_tarjeta_local?(pagos, total: factura.total_factura)
        alcance = 'contado_mixto_local' if mixto
        alcance = 'contado_tarjeta_local' if tarjeta
        alcance = 'contado_efectivo_tarjeta_local' if efectivo_tarjeta
      end
      config = ConfiguracionReconocimientoElectronico.vigente(fecha, alcance: alcance || (fx ? 'fx' : contado ? 'contado' : 'credito'))
      raise Error, 'No existe una política de reconocimiento electrónico vigente para la fecha.' unless config
      unless factura.divisa&.estado? && (fx || factura.divisa.is_principal?) && factura.cliente&.estado? && factura.is_external == false
        raise Error, 'Se requiere cliente activo y moneda funcional local para el reconocimiento.'
      end
      raise Error, 'El cliente debe permanecer activo.' unless Cliente.lock.find(factura.cliente_id).estado?
      if contado
        raise Error, 'El contado requiere medios habilitados que coincidan exactamente con el total.' unless
          MetodoDePago.contado_en_efectivo_completo?(pagos, factura.total_factura) || (contado_mixto_habilitado? && mixto) ||
          (contado_tarjeta_habilitado? && tarjeta) || (contado_efectivo_tarjeta_habilitado? && efectivo_tarjeta)
      else
        if fx
          MonedaExtranjera::TasaFacturaVenta.new.validar_snapshot!(factura: factura)
          raise Error, 'El snapshot FX está incompleto.' unless MonedaExtranjera::ImportesFacturaVenta.new.venta_fx_snapshot_completo?(factura)
        end
        raise Error, 'La factura debe conservar el saldo íntegro pendiente.' unless
          factura.balance.to_d == factura.total_factura.to_d && !factura.pagada?
      end
      plantillas = validar_plantillas!(factura)
      reservas = reservas_de(factura)
      reservas.each do |articulo_id, cantidad|
        articulo = Articulo.lock.find(articulo_id)
        disponible = articulo.existencia.to_d - reservado(articulo_id)
        raise Error, "No hay existencia disponible para reservar el artículo ##{articulo_id}." if disponible < cantidad
        saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: articulo_id)
        ultimo = MovimientoInventarioValorizado.where(articulo_id: articulo_id).order(fecha_efectiva: :desc, id: :desc).first
        unless saldo && saldo.cantidad_base.to_d == articulo.existencia.to_d && saldo.cantidad_base.to_d >= cantidad &&
            (!ultimo || ultimo.fecha_efectiva <= fecha)
          raise Error, "El artículo ##{articulo_id} requiere saldo WAC coherente y una fecha sin movimientos posteriores."
        end
      end
      snapshot = snapshot_de(factura, config.id)
      snapshot['plantillas'] = plantillas
      snapshot['payload_dgii_sha256'] = Inventario::Ledger.fingerprint(job.payload)
      ::ReconocimientoVentaElectronica.create!(cabecera_factura: factura, configuracion_reconocimiento_electronico: config,
        actor: actor, fecha_contable: fecha, estado: 'pendiente', snapshot: snapshot,
        huella: Inventario::Ledger.fingerprint(snapshot))
    end

    def self.snapshot_de(factura, config_id)
      snapshot = { 'configuracion_id' => config_id, 'cabecera' => factura.attributes.slice(*CABECERA).as_json,
        'detalles' => factura.detalle_facturas.order(:id).map { |d| d.attributes.slice(*DETALLE).as_json },
        'reservas' => reservas_de(factura).transform_keys(&:to_s).transform_values { |v| v.to_s('F') } }
      if factura.condicion == 'Contado'
        snapshot['pagos'] = factura.metodos_de_pago.order(:id).map { |p| p.attributes.slice('id', 'forma_pago', 'monto').as_json }
      end
      if MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura)
        snapshot['moneda'] = factura.attributes.slice(*%w[tasa_cambio_id tasa_aplicada tasa_fecha_aplicada divisa_codigo_snapshot divisa_funcional_codigo_snapshot fuente_tasa_fx configuracion_moneda_extranjera_id configuracion_moneda_extranjera_version]).as_json
      end
      asignaciones = AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas: { cabecera_factura_id: factura.id }).order(:id)
      if asignaciones.any?
        snapshot['conduces'] = asignaciones.map { |a| a.attributes.slice(*%w[id detalle_factura_id detalle_conduce_id cantidad_base modo_cogs valor_wac_asignado valor_funcional_reclasificacion cuenta_contable_inventario_id cuenta_contable_costo_ventas_id]).as_json }
        if asignaciones.any? { |a| a.modo_cogs == 'al_facturar_diferido' }
          snapshot['conduces'].zip(asignaciones).each do |datos, a|
            datos.merge!(a.attributes.slice('cuenta_contable_transitoria_id', 'cuenta_contable_contrapartida_id').as_json)
          end
        end
      end
      snapshot
    end

    def self.reservas_de(factura)
      factura.detalle_facturas.includes(:articulo).each_with_object(Hash.new { |h, k| h[k] = BigDecimal('0') }) do |detalle, cantidades|
        raise Error, 'Una línea no conserva un artículo válido.' unless detalle.articulo
        next if detalle.asignaciones_despachos_independientes.exists?
        next unless Inventario::MovimientoFisico.inventariable?(detalle.articulo)
        cantidad = detalle.cantidad_en_unidades.to_d
        raise Error, 'La cantidad de inventario debe ser positiva.' unless cantidad.positive?
        cantidades[detalle.articulo_id] += cantidad
      end
    end

    # Se consulta bajo el lock global del inventario, tanto al reservar como al retirar.
    def self.reservado(articulo_id)
      propio = Thread.current[:novac_aplicando_reconocimiento_electronico]
      pendientes = ::ReconocimientoVentaElectronica.where(estado: 'pendiente')
      pendientes = pendientes.where.not(cabecera_factura_id: propio) if propio
      pendientes.where("jsonb_exists(snapshot->'reservas', ?)", articulo_id.to_s).pluck(:snapshot).sum do |snapshot|
        snapshot.fetch('reservas').fetch(articulo_id.to_s).to_d
      end
    end

    def self.validar_fecha_inventario!(articulo_id, fecha)
      propio = Thread.current[:novac_aplicando_reconocimiento_electronico]
      pendientes = ::ReconocimientoVentaElectronica.where(estado: 'pendiente')
        .where("jsonb_exists(snapshot->'reservas', ?)", articulo_id.to_s)
      pendientes = pendientes.where.not(cabecera_factura_id: propio) if propio
      if pendientes.where('fecha_contable < ?', fecha).exists?
        raise Inventario::LedgerValorizado::Error, 'El artículo tiene una venta electrónica pendiente anterior; resuelva su reconocimiento antes de valorizar movimientos posteriores.'
      end
    end

    def self.validar_plantillas!(factura)
      claves = [factura.condicion == 'Contado' ? 'factura_venta_contado' : 'factura_venta_credito']
      claves << 'factura_venta_costo_ventas' if reservas_de(factura).any?
      diferido = AsignacionConduceFactura.joins(:detalle_factura)
        .where(detalle_facturas: { cabecera_factura_id: factura.id }, modo_cogs: 'al_facturar_diferido').exists?
      claves << 'factura_venta_costo_conduce_independiente' if diferido
      claves.to_h do |clave|
        plantillas = PlantillaAsientoAutomatico.vigente(clave, factura.fecha_equivalente.to_date).limit(2).to_a
        raise Error, "Se requiere una plantilla publicada y vigente para #{clave}." unless plantillas.one?
        plantillas.first.validar_completa!
        if %w[factura_venta_credito factura_venta_contado].include?(clave)
          validar_cuentas_contado_mixto!(plantillas.first) if clave == 'factura_venta_contado' &&
            contado_mixto_local?(factura.metodos_de_pago.to_a, total: factura.total_factura)
          validar_cuenta_contado_tarjeta!(plantillas.first) if clave == 'factura_venta_contado' &&
            contado_tarjeta_local?(factura.metodos_de_pago.to_a, total: factura.total_factura)
          validar_contado_efectivo_tarjeta!(plantillas.first) if clave == 'factura_venta_contado' &&
            contado_efectivo_tarjeta_local?(factura.metodos_de_pago.to_a, total: factura.total_factura)
          preview = Contabilidad::AsientosAutomaticos::Previsualizador.new.previsualizar(plantilla: plantillas.first, factura: factura)
          raise Error, preview[:bloqueo] unless preview[:puede_contabilizar]
          resolucion = preview[:lineas].map { |l| l.slice(:orden, :cuenta_contable_id, :rol_contable, :tercero_type, :tercero_id, :entidad_type, :entidad_id) }
        elsif clave == 'factura_venta_costo_conduce_independiente'
          resolucion = nil # Las cuentas históricas se cotejan al reclasificar cada asignación.
        else
          resolver = Contabilidad::AsientosAutomaticos::CuentaResolver.new
          resolucion = factura.detalle_facturas.includes(:articulo).order(:id).flat_map do |detalle|
            next [] unless Inventario::MovimientoFisico.inventariable?(detalle.articulo)

            plantillas.first.lineas_plantillas_asientos_automaticos.map do |linea|
              resultado = resolver.resolver(linea, { entidad: detalle.articulo, tercero: factura.cliente })
              [detalle.id, linea.orden, resultado.fetch(:cuenta).id, resultado[:entidad_cuenta]&.id]
            end
          end
        end
        [clave, { 'id' => plantillas.first.id, 'version' => plantillas.first.version,
          'resolucion' => resolucion && Inventario::Ledger.fingerprint(resolucion) }]
      end
    end

    def self.validar_cuenta_contado_tarjeta!(plantilla)
      AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      lineas = plantilla.lineas_plantillas_asientos_automaticos.select do |l|
        l.ambito == 'pago' && l.selector_tipo == 'cuenta_forma_pago' && l.selector_key == 'Tarjeta'
      end
      unless lineas.one? && lineas.first.lado == 'debito' && lineas.first.importe_key == 'monto_pago' && lineas.first.omitir_si_cero?
        raise Error, 'Configure un débito por monto para la tarjeta.'
      end
      cuenta = CuentaContable.lock.find_by(id: lineas.first.cuenta_contable_id)
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && !cuenta.is_control? && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 1 && control&.estado? && control.is_control? &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
        raise Error, 'La tarjeta requiere una auxiliar transitoria activa de activo sin vínculo bancario para su liquidación.'
      end
    end

    def self.validar_contado_efectivo_tarjeta!(plantilla)
      validar_cuenta_contado_tarjeta!(plantilla)
      validar_cuentas_mapeadas!(plantilla, %w[Efectivo Tarjeta])
    end

    def self.validar_cuentas_contado_mixto!(plantilla)
      validar_cuentas_mapeadas!(plantilla, %w[Efectivo Transferencia])
    end

    def self.validar_cuentas_mapeadas!(plantilla, formas)
      AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      lineas = plantilla.lineas_plantillas_asientos_automaticos.select do |linea|
        linea.ambito == 'pago' && linea.selector_tipo == 'cuenta_forma_pago' &&
          formas.include?(linea.selector_key)
      end
      unless lineas.map(&:selector_key).sort == formas.sort &&
          lineas.all? { |l| l.lado == 'debito' && l.importe_key == 'monto_pago' && l.omitir_si_cero? }
        raise Error, 'Configure un débito por monto para cada medio de contado mixto.'
      end
      ids = lineas.map(&:cuenta_contable_id)
      cuentas = CuentaContable.where(id: ids).order(:id).lock.to_a
      unless ids.uniq.length == 2 && cuentas.length == 2 && cuentas.all? { |c|
          control = c.cuenta_control
          c.estado? && !c.is_control? && c.tipo == 'R' && c.origen == 'D' &&
            c.grupo_cuenta&.estado? && c.grupo_cuenta.grupo.to_i == 1 &&
            control&.estado? && control.is_control? && control.grupo_cuenta_id == c.grupo_cuenta_id
        }
        raise Error, 'Los medios requieren auxiliares distintas y activas de activo con sus controles vigentes.'
      end
    end

    # Solo aplica resultados ya persistidos; un fallo conserva el pendiente y revierte todos los efectos locales.
    def self.reconciliar!(id)
      usuario_anterior = Thread.current[:current_user]
      contabilidad_anterior = Thread.current[:has_contabilidad]
      permiso_anterior = Thread.current[:novac_aplicando_reconocimiento_electronico]
      CabeceraFactura.transaction do
        Inventario::Ledger.lock!
        registro = ::ReconocimientoVentaElectronica.lock.find(id)
        next unless registro.estado == 'pendiente'

        job = DgiiSendJob.lock.find_by(document_type: 'CabeceraFactura', document_id: registro.cabecera_factura_id)
        next unless job
        factura = CabeceraFactura.find(registro.cabecera_factura_id)
        Cliente.lock.find(factura.cliente_id)
        factura.lock!
        next unless job.stage == 'resolved' && job.resolved_at.present? && job.encf.present? &&
          job.encf == factura.numero_comprobante && job.status == job.fiscal_status && Array(job.track_ids).size <= 1 &&
          factura.dgii_fiscal_status == job.fiscal_status
        actual = snapshot_de(factura, registro.configuracion_reconocimiento_electronico_id)
        actual['payload_dgii_sha256'] = Inventario::Ledger.fingerprint(job.payload)
        # Las plantillas y cuentas se vuelven a resolver bajo lock antes de aplicar.
        # La factura debe estar activa para el previsualizador existente.
        actual['plantillas'] = registro.snapshot['plantillas']
        raise Error, 'La factura no coincide con la evidencia original del reconocimiento.' unless
          actual == registro.snapshot && Inventario::Ledger.fingerprint(actual) == registro.huella
        if actual['conduces'].present?
          AsignacionConduceFactura.joins(:detalle_factura).where(detalle_facturas: { cabecera_factura_id: factura.id }).order(:detalle_conduce_id).each do |asignacion|
            asignacion.detalle_conduce.lock!
            AsignacionConduceFactura.validar_cogs_historico!(asignacion.detalle_conduce) if asignacion.modo_cogs == 'al_conducir'
          end
        end

        if job.fiscal_status == 'rejected'
          raise Error, 'La factura rechazada contiene efectos locales inesperados.' if factura.estado? ||
            ContabilizacionAutomatica.exists?(origen_type: 'CabeceraFactura', origen_id: factura.id, estado: 'procesada')
          ConversionInformativa.resolver_reserva!(reconocimiento: registro, factura: factura, actor: registro.actor, rechazado: true)
          registro.update!(estado: 'rechazado', resuelto_at: Time.current, ultimo_error: nil)
          next
        end
        if job.fiscal_status == 'accepted_conditional'
          mensaje = 'DGII aceptó condicionalmente; se requiere una aceptación definitiva antes de contabilizar.'
          registro.update!(ultimo_error: mensaje) unless registro.ultimo_error == mensaje
          next
        end
        next unless job.fiscal_status == 'accepted' && job.sequence_status == 'used'
        raise Error, 'La factura ya está activa sin reconocimiento aplicado.' if factura.estado?
        raise Error, 'El reconocimiento requiere contabilidad activa y un autor activo.' unless
          ConfiguracionSistema.with_firebase_sync_lock { ConfiguracionSistema.current&.has_contabilidad } == true &&
          (actor = User.find_by(id: registro.actor_id, estado: true)) && actor.id == factura.user_id
        PeriodoFiscal.with_open_period_for!(registro.fecha_contable)
        Thread.current[:current_user] = actor
        Thread.current[:has_contabilidad] = true
        Thread.current[:novac_aplicando_reconocimiento_electronico] = factura.id
        ConversionInformativa.resolver_reserva!(reconocimiento: registro, factura: factura, actor: actor)
        factura.update!(estado: true)
        unless validar_plantillas!(factura) == registro.snapshot['plantillas']
          raise Error, 'Las plantillas o cuentas cambiaron desde la reserva fiscal; se requiere revisión.'
        end
        unless factura.condicion == 'Contado'
          total = MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura) ? factura.total_funcional_decimal : factura.total_factura
          balance = Cliente.calculate_balance_cliente(factura.cliente_id, total, '+')
          raise Error, balance.get_msgs.to_a.join(' ') unless balance.status_valid
        end
        factura.detalle_facturas.order(:id).each do |detalle|
          next if actual['conduces'].present? && detalle.asignaciones_despachos_independientes.exists?

          result = detalle.procesos_detalle({ vende_sin_inventario: false }, factura,
            idempotency_key: "reconocimiento-#{registro.id}", origen_factura: factura)
          raise Error, result.get_msgs.to_a.join(' ') unless result.status_valid
        end
        CabeceraFactura.send(:contabilizar_venta_si_aplica!, factura)
        if actual['conduces'].present?
          # La asignación conserva el COGS histórico o reclasifica la cuenta transitoria sin repetir la salida.
          AsientosAutomaticos::ReclasificacionConduceFacturado.procesar_asignaciones_factura!(factura: factura, actor: actor)
        else
          CabeceraFactura.send(:contabilizar_costo_venta_si_aplica!, factura)
        end
        if MonedaExtranjera::ImportesFacturaVenta.new.venta_fx?(factura)
          MonedaExtranjera::PartidaCuentaCobrar.new.registrar_factura!(factura: factura)
        end
        registro.update!(estado: 'aplicado', resuelto_at: Time.current, ultimo_error: nil)
      end
    ensure
      Thread.current[:current_user] = usuario_anterior
      Thread.current[:has_contabilidad] = contabilidad_anterior
      Thread.current[:novac_aplicando_reconocimiento_electronico] = permiso_anterior
    end

    # Encola exclusivamente una consulta del comprobante existente. No crea otro envío ni secuencia.
    def self.reconsultar!(id:, clave:, motivo:, actor:)
      clave = clave.to_s.strip
      motivo = motivo.to_s.strip
      raise Error, 'Debe indicar clave y motivo válidos para la reconsulta.' if
        clave.blank? || clave.length > 128 || motivo.blank? || motivo.length > 1000
      raise Error, 'Se requiere un usuario activo.' unless actor&.id && User.exists?(id: actor.id, estado: true)

      ::ReconocimientoVentaElectronica.transaction do
        AdvisoryLock.acquire!("reconsulta-reconocimiento:#{clave}")
        registro = ::ReconocimientoVentaElectronica.lock.find(id)
        existente = ReconsultaReconocimientoElectronico.find_by(clave: clave)
        if existente
          raise Error, 'La clave de reconsulta ya se utilizó con otros datos.' unless
            existente.reconocimiento_venta_electronica_id == registro.id && existente.actor_id == actor.id && existente.motivo == motivo
          next existente
        end
        job = DgiiSendJob.lock.find_by(document_type: 'CabeceraFactura', document_id: registro.cabecera_factura_id)
        factura = registro.cabecera_factura
        unless registro.estado == 'pendiente' && job&.stage == 'resolved' && job.status == 'accepted_conditional' &&
            job.fiscal_status == 'accepted_conditional' && job.sequence_status == 'used' && job.encf.present? &&
            job.encf == factura.numero_comprobante && Array(job.track_ids).size <= 1
          raise Error, 'Solo se puede reconsultar una venta pendiente con aceptación condicional verificable.'
        end
        evidencia = ReconsultaReconocimientoElectronico.create!(reconocimiento_venta_electronica: registro,
          actor: actor, clave: clave, motivo: motivo, estado_fiscal_previo: job.fiscal_status, encf: job.encf)
        job.update!(status: 'unknown', stage: 'reconcile', resolved_at: nil, next_attempt_at: Time.current,
          last_error_code: 'ACCOUNTING_REQUERY_REQUESTED', last_error_message: 'Reconsulta fiscal solicitada sin retransmisión.')
        evidencia
      end
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.reconciliar_pendientes!
      resueltos = DgiiSendJob.where(document_type: 'CabeceraFactura', stage: 'resolved',
        fiscal_status: %w[accepted accepted_conditional rejected]).select(:document_id)
      ::ReconocimientoVentaElectronica.where(estado: 'pendiente', cabecera_factura_id: resueltos).find_each do |registro|
        reconciliar!(registro.id)
      rescue StandardError => error
        ::ReconocimientoVentaElectronica.where(id: registro.id, estado: 'pendiente').update_all(
          ultimo_error: error.message.to_s.truncate(255), updated_at: Time.current)
        Rails.logger.error({ event: 'venta_electronica_reconocimiento_pendiente', reconocimiento_id: registro.id,
          code: error.class.name }.to_json)
      end
    end
  end
end
