# Datos sintéticos compartidos. Solo se ejecutan con una base QA identificada explícitamente.
module ContabilidadQaCircuitos
  def qa_insert(model, attrs)
    now = Time.current
    model.insert_all!([attrs.merge(created_at: now, updated_at: now)], returning: %w[id]).rows.first.first
  end

  def qa_account(group, origin, type, key)
    control = qa_insert(CuentaContable, grupo_cuenta_id: group, descripcion: "Control #{key}", codigo: "C#{key}-#{@token}",
      nivel: 1, origen: origin, tipo: type, is_control: true, estado: true)
    qa_insert(CuentaContable, grupo_cuenta_id: group, descripcion: "Aux #{key}", codigo: "A#{key}-#{@token}",
      nivel: 2, origen: origin, tipo: type, is_control: false, estado: true, cuenta_control_id: control)
  end

  def qa_template(key, lines)
    id = qa_insert(PlantillaAsientoAutomatico, key: key, nombre: key, version: 1,
      vigente_desde: Date.new(2026, 1, 1), estado: true, publicada_at: Time.current)
    lines.each_with_index do |line, i|
      qa_insert(LineaPlantillaAsientoAutomatico, { plantilla_asiento_automatico_id: id, orden: i + 1,
        concepto: line[:selector_key], omitir_si_cero: false }.merge(line))
    end
    PlantillaAsientoAutomatico.find(id).tap(&:validar_completa!)
  end

  def qa_setup
    skip 'Requiere una base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    c = ActiveRecord::Base.connection
    db = c.select_value('select current_database()')
    address = c.select_value('select inet_server_addr()::text')
    user = c.select_value('select current_user')
    qa_identity = (db.start_with?('novac_qa_') && user == 'qa_opening_runner') ||
      (db.match?(/\Anovac_qa_pilot_[a-zA-Z0-9_]+\z/) && user == 'qa_pilot')
    raise 'Base QA no identificada' unless qa_identity &&
      ENV['NOVAC_QA_PG_ADDRESS'].present? && address == ENV['NOVAC_QA_PG_ADDRESS']
    @previous_actor, @previous_accounting = Thread.current[:current_user], Thread.current[:has_contabilidad]
    @token = SecureRandom.hex(5)
    @actor = User.find(qa_insert(User, uid: SecureRandom.uuid, provider: 'email', email: "qa-#{@token}@example.test",
      usuario: "qa-#{@token}", nombre: 'QA', apellido: 'Test', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true))
    @local = Divisa.find(qa_insert(Divisa, nombre: 'Peso QA', simbolo: 'RD$', code: 'DOP', estado: true, is_principal: true))
    @period = qa_insert(PeriodoFiscal, fecha_inicio: Date.new(2026, 1, 1), fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true)
    qa_insert(DetallePeriodoFiscal, Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }.merge('periodo_fiscal_id' => @period))
    @asset = qa_insert(GrupoCuenta, descripcion: 'Activo QA', grupo: 1, origen: 'D', tipo: 'R', estado: true)
    @nominal = qa_insert(GrupoCuenta, descripcion: 'Ingresos QA', grupo: 4, origen: 'C', tipo: 'N', estado: true)
    @liability = qa_insert(GrupoCuenta, descripcion: 'Pasivo QA', grupo: 2, origen: 'C', tipo: 'R', estado: true)
    @cxc = qa_account(@asset, 'D', 'R', 'CXC')
    @ventas = qa_account(@nominal, 'C', 'N', 'VTA')
    @cliente = Cliente.find(qa_insert(Cliente, nombre: 'Cliente', apellido: @token, telefono: '123', direccion: 'QA',
      sexo: 'i', limite_credito: 30, maximo_credito: 100_000, vendedor_id: @actor.id, estado: true, balance: 0))
    cfg = qa_insert(ConfiguracionEntidadCuenta, entidad: 'cliente', key: 'cobrar', descripcion: 'CxC',
      cuenta_contable_id: CuentaContable.find(@cxc).cuenta_control_id, has_individual: true, has_comun: false)
    qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: 'Cliente',
      origen_entidad_id: @cliente.id, tipo_agrupacion_contable: 'individual', cuenta_contable_id: @cxc, key: 'cobrar', is_comun: false)
    tipo = qa_insert(TipoFactura, key: 'venta_credito', descripcion: 'Venta crédito QA', referencia: '02', serie: 'normal')
    qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
    qa_insert(SecuenciaComprobante, tipo_factura_id: tipo, secuencia: 90_000_000, referencia: '02',
      desde: 90_000_000, hasta: 90_000_010, fecha_compra: Date.new(2026, 1, 1), fecha_valida: Date.new(2027, 12, 31), estado: true, usado: false)
    @tipo = tipo
    @article_type = qa_insert(TipoArticulo, descripcion: 'Servicio QA', tipo: TipoArticuloType.servicio)
    @article = Articulo.find(qa_insert(Articulo, tipo_articulo_id: @article_type, nombre: "Servicio #{@token}",
      estado: true, existencia: 0, costo_principal: 0, precio_principal: 100, medida: 'Unidad', vendido_en: 'Unidad'))
    qa_template('factura_venta_credito', [
      { lado: 'debito', importe_key: 'total', ambito: 'documento', selector_tipo: 'entidad_configurada', selector_entidad: 'cliente',
        selector_key: 'cobrar', configuracion_entidad_cuenta_id: cfg },
      { lado: 'credito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija',
        selector_key: 'ventas', cuenta_contable_id: @ventas }
    ])
    Thread.current[:current_user] = @actor
    Thread.current[:has_contabilidad] = true
  end

  def qa_teardown
    Thread.current[:current_user] = @previous_actor
    Thread.current[:has_contabilidad] = @previous_accounting
  end

  def qa_venta
    p = ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @tipo, tipo_factura_id: @tipo,
      tipo: 'venta', condicion: 'Crédito', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id, divisa_id: @local.id,
      total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0 }])
    r = CabeceraFactura.create_factura(p, true)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    CabeceraFactura.find(Inventario::IdempotencyRequest.find_by!(entity_type: 'cabecera_factura', action: 'create',
      idempotency_key: p[:idempotency_key]).record_id)
  end

  def qa_gl(evento, source)
    ContabilizacionAutomatica.find_by!(evento_key: evento, origen_type: source.class.name, origen_id: source.id)
      .cabeza_asiento_contable.detalles_asientos_contables
  end
end
