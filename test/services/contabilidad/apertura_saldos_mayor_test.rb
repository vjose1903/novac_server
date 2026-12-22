require 'test_helper'

class AperturaSaldosMayorTest < ActiveSupport::TestCase
  setup do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    c = ActiveRecord::Base.connection
    raise 'Entorno de QA no aislado' unless Rails.env.test? && ENV['ALMACEN'] == 'QA' &&
      c.select_value('select current_database()') == ENV.fetch('NOVAC_QA_DATABASE') &&
      ENV.fetch('NOVAC_QA_DATABASE').start_with?('novac_qa_') &&
      c.select_value('select current_user') == ENV.fetch('NOVAC_QA_DB_USER') &&
      c.select_value('select inet_server_addr()::text') == ENV.fetch('NOVAC_QA_PG_ADDRESS')
    @prev = Thread.current[:has_contabilidad]
    @user = Thread.current[:current_user]
    @token = SecureRandom.hex(5)
    @actor = User.find(ins(User, uid: SecureRandom.uuid, provider: 'email', email: "qa-#{@token}@example.test",
      usuario: "qa-#{@token}", nombre: 'QA', apellido: 'Prueba', sexo: 'i', telefono: '0000000000',
      fecha_nacimiento: Date.new(1990, 1, 1), estado: true))
    Thread.current[:has_contabilidad] = true
    Thread.current[:current_user] = @actor
    @periodo = PeriodoFiscal.find(ins(PeriodoFiscal, fecha_inicio: Date.new(2026, 1, 1),
      fecha_cierre: Date.new(2026, 12, 31), estado: true, is_open: true))
    ins(DetallePeriodoFiscal, Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }
      .merge('periodo_fiscal_id' => @periodo.id))
    @grupo = ins(GrupoCuenta, descripcion: "QA #{@token}", grupo: 1, origen: 'D', tipo: 'R', estado: true)
    @control = cuenta('C', 'D', true, nil)
    @activo = cuenta('A', 'D', false, @control)
    clasificar(@activo, 'activo')
    @linea = DetalleAsientoContable.new(cuenta_contable_auxiliar_id: @activo.id, valor_debito: 100)
    @servicio = Contabilidad::AperturaContable.new
  end

  teardown do
    Thread.current[:has_contabilidad] = @prev
    Thread.current[:current_user] = @user
  end

  test 'acepta solo clasificación explícita vigente de cuenta posteable' do
    evidencia = @servicio.evidencia_mayor!(@linea, @activo, @periodo)
    assert_equal 'saldo_mayor', evidencia['tipo']
    assert_equal 'activo', evidencia['categoria']
    sin_clasificar = cuenta('SIN', 'D', false, @control)
    assert_raises(Contabilidad::AperturaContable::Error) { @servicio.evidencia_mayor!(@linea, sin_clasificar, @periodo) }
    clasificar(sin_clasificar, 'activo', Date.new(2027, 1, 1))
    assert_raises(Contabilidad::AperturaContable::Error) { @servicio.evidencia_mayor!(@linea, sin_clasificar, @periodo) }
    assert_raises(Contabilidad::AperturaContable::Error) { @servicio.evidencia_mayor!(@linea, @control, @periodo) }
  end

  test 'bloquea raíces operativas aunque falte mapeo de entidad' do
    ins(ConfiguracionEntidadCuenta, descripcion: 'CxC', entidad: 'cliente', key: 'cobrar', cuenta_contable_id: @control.id)
    assert_raises(Contabilidad::AperturaContable::Error) { @servicio.evidencia_mayor!(@linea, @activo, @periodo) }
  end

  test 'requiere banco local único y rechaza moneda extranjera sin apertura FX' do
    dop = ins(Divisa, nombre: 'DOP', simbolo: 'RD$', code: 'DOP', estado: true, is_principal: true)
    usd = ins(Divisa, nombre: 'USD', simbolo: 'US$', code: 'USD', estado: true, is_principal: false)
    banco = ins(Banco, nombre: "Banco #{@token}", estado: true)
    tipo = ins(TipoCuentaBancaria, descripcion: 'Corriente', estado: true)
    id = ins(CuentaBancaria, banco_id: banco, tipo_cuenta_bancaria_id: tipo, divisa_id: dop,
      cuenta_contable_id: @activo.id, numero_cuenta: @token, descripcion: 'QA', estado: true)
    assert_equal id, @servicio.evidencia_mayor!(@linea, @activo, @periodo)['banco_id']
    CuentaBancaria.where(id: id).update_all(divisa_id: usd)
    assert_raises(Contabilidad::AperturaContable::Error) { @servicio.evidencia_mayor!(@linea, @activo, @periodo) }
  end

  private

  def ins(klass, attrs)
    t = Time.current
    klass.insert_all!([attrs.merge(created_at: t, updated_at: t)], returning: %w[id]).rows.first.first
  end

  def cuenta(codigo, origen, control, padre)
    CuentaContable.find(ins(CuentaContable, grupo_cuenta_id: @grupo, descripcion: codigo, codigo: "#{codigo}-#{@token}",
      nivel: control ? 1 : 2, origen: origen, tipo: 'R', is_control: control, estado: true, cuenta_control_id: padre&.id))
  end

  def clasificar(cuenta, categoria, fecha = Date.new(2025, 1, 1))
    ClasificacionFinancieraCuenta.create!(cuenta_contable: cuenta, vigente_desde: fecha,
      balance_categoria: categoria, actor: @actor, motivo: 'Prueba sintética')
  end
end
