# Datos mínimos (sin fixtures) para probar el flujo de cobros. Se crean con save(validate: false) y se limpian en teardown.
module CobrosHelper
  EMPRESA_PRUEBA = 'empresa-prueba'.freeze

  def crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [1000.0])
    @cobros_ids = Hash.new { |h, k| h[k] = [] }
    unless ConfiguracionSistema.current
      @configuracion_cobros_prueba = ConfiguracionSistema.create!(
        singleton_key: ConfiguracionSistema::SINGLETON_KEY,
        firebase_empresa_id: EMPRESA_PRUEBA, has_contabilidad: false
      )
    end
    @user = registrar(User.new(id: next_id(User), email: "cobro#{SecureRandom.hex(4)}@test.local", usuario: "u#{SecureRandom.hex(4)}", nombre: 'Test', apellido: 'Cobro',
                               telefono: '8090000000', sexo: 'M', fecha_nacimiento: Date.new(1990, 1, 1), provider: 'email', uid: SecureRandom.hex(6), encrypted_password: 'x'))
    @tipo_recibo = TipoFactura.find_by(key: TiposFacturasKey.recibo_ingreso) ||
      TipoFactura.find_by(id: 17, key: nil) ||
      registrar(TipoFactura.new(id: TipoFactura.exists?(17) ? next_id(TipoFactura) : 17, key: TiposFacturasKey.recibo_ingreso))
    if @tipo_recibo.key.nil?
      @tipo_recibo_sin_key = @tipo_recibo
      @tipo_recibo.update_column(:key, TiposFacturasKey.recibo_ingreso)
    end
    @tipo_factura = TipoFactura.where.not(id: @tipo_recibo.id).first || registrar(TipoFactura.new(id: next_id(TipoFactura)))
    SecuenciaFactura.where(tipo_factura_id: @tipo_recibo.id).delete_all # BD de pruebas aislada: la secuencia parte de 0
    @secuencia = registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + 100_000, tipo_factura_id: @tipo_recibo.id, secuencia: 0))
    @cliente = registrar(Cliente.new(nombre: 'Cliente', apellido: 'Prueba', telefono: '8090000001', sexo: 'M', direccion: 'x', balance: balance_cliente, limite_credito: 30, maximo_credito: 100_000, vendedor_id: @user.id))
    @facturas = balances_facturas.map do |balance|
      registrar(CabeceraFactura.new(tipo_factura_id: @tipo_factura.id, user_id: @user.id, cliente_id: @cliente.id, balance: balance, total_factura: balance, estado: true, pagada: false, tipo: 'venta'))
    end
    Thread.current[:current_user] = { id: @user.id }
    configurar_mora(true)
  end

  # Proveedor de configuracion simulado (nunca Firebase real): true/false o una excepcion/nil para simular fallos.
  def configurar_mora(valor)
    MoraConfiguracion.reiniciar!
    ENV['FIREBASE_EMPRESA_ID'] = EMPRESA_PRUEBA
    MoraConfiguracion.proveedor = ->(_empresa) { valor.respond_to?(:call) ? valor.call : valor }
  end

  def limpiar_cobros
    MoraConfiguracion.reiniciar!
    ENV.delete('FIREBASE_EMPRESA_ID')
    @configuracion_cobros_prueba&.destroy!
    @configuracion_cobros_prueba = nil
    @tipo_recibo_sin_key&.update_column(:key, nil)
    @tipo_recibo_sin_key = nil
    return unless @cobros_ids

    DetalleRecibo.where(cabecera_factura_id: @facturas.map(&:id)).delete_all
    MetodoDePago.where(metodo_de_pago_able_type: 'RecibosIngreso', metodo_de_pago_able_id: RecibosIngreso.where(cliente_id: @cliente.id).select(:id)).delete_all
    RecibosIngreso.where(cliente_id: @cliente.id).delete_all
    CabeceraFactura.where(id: @facturas.map(&:id)).delete_all
    Cliente.where(id: @cliente.id).delete_all
    User.where(id: @user.id).delete_all
    # Hijos antes que padres: SecuenciaFactura referencia a TipoFactura (el orden de registro dependia del orden de ejecucion).
    @cobros_ids.sort_by { |modelo, _| modelo == 'SecuenciaFactura' ? 0 : 1 }.each { |modelo, ids| modelo.constantize.where(id: ids).delete_all }
  end

  # Arma el recibo con el contrato completo. Por defecto cada detalle viaja como mora personalizada con la mora enviada
  # como aplicable y el balance actual de la factura como esperado; los tests pueden sobreescribir cualquier campo.
  def payload_recibo(detalles, total: nil, fecha_calculo: Date.current.iso8601, completar: true)
    detalles = detalles.map do |d|
      next d unless completar

      balance = CabeceraFactura.find_by(id: d[:cabecera_factura_id])&.balance
      { modo_mora: 'personalizada', mora_aplicable: d[:mora], balance_esperado: balance }.merge(d)
    end
    bruto = detalles.sum { |d| DetalleRecibo.monto_decimal(d[:deposito]) || 0 }
    mora  = detalles.sum { |d| DetalleRecibo.monto_decimal(d[:mora]) || 0 }
    total ||= (bruto + mora).to_f
    { cliente_id: @cliente.id, bruto: bruto.to_f, mora: mora.to_f, total: total, forma_pago: 'Efectivo', tipo_factura_id: @tipo_recibo.id,
      metodos_de_pago: [{ forma_pago: 'Efectivo', monto: total }], devuelta: 0, estado: true, fecha_calculo: fecha_calculo, empresa_id: EMPRESA_PRUEBA, usa_mora: true,
      detalle_recibos: detalles, balance_cliente: 0 }.with_indifferent_access
  end

  private

  def registrar(record)
    record.save!(validate: false)
    @cobros_ids[record.class.name] << record.id if %w[User TipoFactura SecuenciaFactura].include?(record.class.name)
    record
  end

  # Id disponible tomado de la secuencia de PostgreSQL de la tabla, saltando los ya ocupados (las filas insertadas con id
  # explicito no avanzan la secuencia). maximum+1 colisionaba cuando dos corridas compartian la base.
  def next_id(modelo)
    loop do
      id = modelo.connection.select_value("SELECT nextval(pg_get_serial_sequence('#{modelo.table_name}', 'id'))").to_i
      return id unless modelo.exists?(id: id)
    end
  end
end
