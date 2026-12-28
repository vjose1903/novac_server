require 'test_helper'

class TransitosBancariosFxTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  setup do
    c=ActiveRecord::Base.connection
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    raise 'Entorno de QA no aislado' unless Rails.env.test? && ENV['ALMACEN'] == 'QA' &&
      c.select_value('select current_database()') == ENV.fetch('NOVAC_QA_DATABASE') &&
      ENV.fetch('NOVAC_QA_DATABASE').start_with?('novac_qa_') &&
      c.select_value('select current_user') == ENV.fetch('NOVAC_QA_DB_USER') &&
      c.select_value('select inet_server_addr()::text') == ENV.fetch('NOVAC_QA_PG_ADDRESS')
    @prev=Thread.current[:has_contabilidad]; @user=Thread.current[:current_user]
    t=SecureRandom.hex(4)
    @actor=User.find(ins(User,uid:SecureRandom.uuid,provider:'email',email:"qa-#{t}@example.test",usuario:"qa-#{t}",nombre:'QA',apellido:'Test',sexo:'i',telefono:'0000000000',fecha_nacimiento:Date.new(1990,1,1),estado:true))
    Thread.current[:current_user]=@actor; Thread.current[:has_contabilidad]=true
    @period=ins(PeriodoFiscal,fecha_inicio:Date.new(2026,1,1),fecha_cierre:Date.new(2026,12,31),estado:true,is_open:true)
    ins(DetallePeriodoFiscal,Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }.merge('periodo_fiscal_id'=>@period))
    @dop=ins(Divisa,nombre:'Peso QA',simbolo:'RD$',code:'DOP',estado:true,is_principal:true)
    @usd=ins(Divisa,nombre:'USD QA',simbolo:'US$',code:'USD',estado:true,is_principal:false)
  end
  teardown { Thread.current[:has_contabilidad]=@prev; Thread.current[:current_user]=@user }

  def ins(klass, attrs)
    t=Time.current
    klass.insert_all!([attrs.merge(created_at:t,updated_at:t)],returning:%w[id]).rows.first.first
  end

  def test_fx_transito_qa
    t=SecureRandom.hex(4)
    g=ins(GrupoCuenta,descripcion:"Activo #{t}",grupo:1,origen:'D',tipo:'R',estado:true)
    ctrl=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Banco control',codigo:"BC-#{t}",nivel:1,origen:'D',tipo:'R',is_control:true,estado:true)
    acct=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Banco auxiliar',codigo:"BA-#{t}",nivel:2,origen:'D',tipo:'R',is_control:false,estado:true,cuenta_control_id:ctrl)
    bank=ins(CuentaBancaria,banco_id:ins(Banco,nombre:"Banco #{t}",estado:true),
      tipo_cuenta_bancaria_id:ins(TipoCuentaBancaria,descripcion:'Corriente',estado:true),divisa_id:@usd,
      cuenta_contable_id:acct,numero_cuenta:"123#{t}",descripcion:'Banco FX',estado:true)
    ng=ins(GrupoCuenta,descripcion:"Nominal #{t}",grupo:4,origen:'C',tipo:'N',estado:true)
    nc=ins(CuentaContable,grupo_cuenta_id:ng,descripcion:'Control nominal',codigo:"NC-#{t}",nivel:1,origen:'C',tipo:'N',is_control:true,estado:true)
    gain=ins(CuentaContable,grupo_cuenta_id:ng,descripcion:'Ganancia',codigo:"GN-#{t}",nivel:2,origen:'C',tipo:'N',is_control:false,estado:true,cuenta_control_id:nc)
    ng2=ins(GrupoCuenta,descripcion:"Gasto #{t}",grupo:6,origen:'D',tipo:'N',estado:true)
    nc2=ins(CuentaContable,grupo_cuenta_id:ng2,descripcion:'Control gasto',codigo:"GC-#{t}",nivel:1,origen:'D',tipo:'N',is_control:true,estado:true)
    loss=ins(CuentaContable,grupo_cuenta_id:ng2,descripcion:'Pérdida',codigo:"PS-#{t}",nivel:2,origen:'D',tipo:'N',is_control:false,estado:true,cuenta_control_id:nc2)
    cfg=ins(ConfiguracionMonedaExtranjera,version:1,vigente_desde:Date.new(2026,1,1),motivo:'QA',user_creacion_id:@actor.id,publicada_at:Time.current)
    ins(PoliticaMonedaExtranjera,configuracion_moneda_extranjera_id:cfg,evento_key:'conciliacion_bancaria_fx',
      fuente_tasa:'captura_manual',tratamiento_apertura:'conservar_libro',tratamiento_cierre:'bloquear_diferencia',
      politica_reversa:'sin_reversa',cuenta_ganancia_realizada_id:gain,cuenta_perdida_realizada_id:loss)
    head=ins(CabezaAsientoContable,usuario_creador_id:@actor.id,periodo_fiscal_id:@period,tipo:AsientoContable.manual,
      fecha_equivalente:Date.new(2026,1,5),estado:true,is_validated:true,codigo:"FX-#{t}",comentario:'QA')
    linea=ins(DetalleAsientoContable,cabeza_asiento_contable_id:head,cuenta_contable_auxiliar_id:acct,
      cuenta_contable_control_id:ctrl,valor_debito_decimal:6000)
    ins(EvidenciaMonedaDetalleAsiento,detalle_asiento_contable_id:linea,divisa_id:@usd,divisa_codigo_snapshot:'USD',
      importe_divisa:100,tasa_aplicada:60,fecha_tasa:Date.new(2026,1,5),es_moneda_funcional_snapshot:false,fuente_tasa:'manual')
    svc=Contabilidad::ConciliacionBancaria.new
    con=svc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-01-01',fecha_hasta:'2026-01-31',
      saldo_inicial_extracto:0,saldo_final_extracto:0,tasa_apertura:60},actor:@actor)
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) { svc.cerrar!(id:con[:id],actor:@actor,tasa_cierre:60) }
    tr=Contabilidad::TransitosBancarios.new
    tr.registrar!(id:con[:id],atributos:{detalle_asiento_contable_id:linea,tipo:'deposito_transito',motivo:'QA',request_key:SecureRandom.uuid},actor:@actor)
    cerrado=svc.cerrar!(id:con[:id],actor:@actor,tasa_cierre:60)
    assert_equal 'cerrada',cerrado[:estado]
    assert_equal 2,ConciliacionBancaria.find(con[:id]).cobertura_transitos_snapshot['version']
    siguiente=svc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-02-01',fecha_hasta:'2026-02-28',
      saldo_inicial_extracto:0,saldo_final_extracto:100,tasa_apertura:60},actor:@actor)
    partida=svc.agregar_partida!(conciliacion_id:siguiente[:id],atributos:{fecha:'2026-02-05',referencia:'QA',descripcion:'Depósito',monto:100},actor:@actor)[:partida][:id]
    svc.emparejar!(conciliacion_id:siguiente[:id],partida_id:partida,detalle_id:linea,actor:@actor)
    assert_equal 'cerrada',svc.cerrar!(id:siguiente[:id],actor:@actor,tasa_cierre:60)[:estado]
    assert_equal 0,ConciliacionBancaria.find(siguiente[:id]).movimientos_gl_transito.to_d
  end
end
