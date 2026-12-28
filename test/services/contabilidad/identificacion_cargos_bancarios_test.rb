require 'test_helper'

class IdentificacionCargosBancariosTest < ActiveSupport::TestCase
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
  end
  teardown { Thread.current[:has_contabilidad]=@prev; Thread.current[:current_user]=@user }

  def ins(klass, attrs)
    t=Time.current
    klass.insert_all!([attrs.merge(created_at:t,updated_at:t)],returning:%w[id]).rows.first.first
  end

  def test_identificacion_cargos_qa
    t=SecureRandom.hex(4)
    g=ins(GrupoCuenta,descripcion:"Gasto #{t}",grupo:6,origen:'D',tipo:'N',estado:true)
    ctrl=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Control nominal',codigo:"NC-#{t}",nivel:1,origen:'D',tipo:'N',is_control:true,estado:true)
    gasto=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Gasto',codigo:"NG-#{t}",nivel:2,origen:'D',tipo:'N',is_control:false,estado:true,cuenta_control_id:ctrl)
    clas=Contabilidad::ClasificacionesFinancierasCuentas.new
    clas.guardar!(atributos:{cuenta_contable_id:gasto.to_s,vigente_desde:'2026-01-01',estado_resultados_categoria:'gasto_financiero',motivo:'QA'},actor:@actor)
    g_activo=ins(GrupoCuenta,descripcion:"Activo #{t}",grupo:1,origen:'D',tipo:'R',estado:true)
    control=ins(CuentaContable,grupo_cuenta_id:g_activo,descripcion:'Control banco',codigo:"BC-#{t}",nivel:1,origen:'D',tipo:'R',is_control:true,estado:true)
    asset=CuentaContable.find(ins(CuentaContable,grupo_cuenta_id:g_activo,descripcion:'Banco auxiliar',codigo:"BA-#{t}",nivel:2,origen:'D',tipo:'R',is_control:false,estado:true,cuenta_control_id:control))
    bank=ins(CuentaBancaria,banco_id:ins(Banco,nombre:"Banco #{t}",estado:true),
      tipo_cuenta_bancaria_id:ins(TipoCuentaBancaria,descripcion:'Corriente',estado:true),divisa_id:@dop,
      cuenta_contable_id:asset.id,numero_cuenta:"123#{t}",descripcion:'Banco QA',estado:true)
    head=ins(CabezaAsientoContable,usuario_creador_id:@actor.id,periodo_fiscal_id:@period,tipo:AsientoContable.manual,
      fecha_equivalente:Date.new(2026,1,5),estado:true,is_validated:true,codigo:"B-#{t}",comentario:'QA banco')
    linea=ins(DetalleAsientoContable,cabeza_asiento_contable_id:head,cuenta_contable_auxiliar_id:asset.id,
      cuenta_contable_control_id:asset.cuenta_control_id,valor_credito_decimal:100)
    otra=ins(DetalleAsientoContable,cabeza_asiento_contable_id:head,cuenta_contable_auxiliar_id:gasto,
      cuenta_contable_control_id:ctrl,valor_debito_decimal:100)
    svc=Contabilidad::ConciliacionBancaria.new
    con=svc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-01-01',fecha_hasta:'2026-01-31',
      saldo_inicial_extracto:0,saldo_final_extracto:-100},actor:@actor)
    part=svc.agregar_partida!(conciliacion_id:con[:id],atributos:{fecha:'2026-01-05',referencia:'QA',descripcion:'Cargo',monto:-100},actor:@actor)[:partida][:id]
    id=Contabilidad::IdentificadorCargosBancarios.new
    assert_equal 'interes', id.candidatos(id:con[:id],partida_id:part).first[:tipo]
    args={id:con[:id],partida_id:part,actor:@actor,atributos:{tipo:'interes',motivo:'QA',request_key:SecureRandom.uuid,detalle_asiento_contable_id:linea.to_s}}
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) { id.registrar!(**args.merge(atributos:args[:atributos].merge(tipo:'comision'))) }
    res=id.registrar!(**args)
    assert_equal 'gasto_financiero', res[:identificacion][:clasificacion]['categoria']
    assert_equal res[:identificacion][:id], id.registrar!(**args)[:identificacion][:id]
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) { id.registrar!(**args.merge(atributos:args[:atributos].merge(motivo:'otro'))) }
    refute DetalleAsientoContable.find(otra).update(valor_debito_decimal:99)
    refute CabezaAsientoContable.find(head).update(comentario:'cambio')
    svc.cancelar!(id:con[:id],actor:@actor,motivo:'QA')
    assert_equal res[:identificacion][:id], id.registrar!(**args)[:identificacion][:id]
  end
end
