require 'test_helper'
require 'csv'
require 'base64'
require 'digest'
class TransitosQaTest < ActiveSupport::TestCase
  self.fixture_table_names=[]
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
    @cliente=ins(Cliente,nombre:'Cliente',apellido:t,telefono:'123',direccion:'QA',sexo:'i',limite_credito:30,maximo_credito:100000,estado:true,balance:0,vendedor_id:@actor.id)
    @suplidor=ins(Suplidor,nombre:"Suplidor #{t}",direccion:'QA',estado:true,divisa_id:@dop)
    g=ins(GrupoCuenta,descripcion:"QA #{t}",grupo:1,origen:'D',tipo:'R',estado:true)
    c1=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Control CxC',codigo:"C1-#{t}",nivel:1,origen:'D',tipo:'R',is_control:true,estado:true)
    c2=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Control CxP',codigo:"C2-#{t}",nivel:1,origen:'C',tipo:'R',is_control:true,estado:true)
    a1=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Aux CxC',codigo:"A1-#{t}",nivel:2,origen:'D',tipo:'R',is_control:false,estado:true,cuenta_control_id:c1)
    a2=ins(CuentaContable,grupo_cuenta_id:g,descripcion:'Aux CxP',codigo:"A2-#{t}",nivel:2,origen:'C',tipo:'R',is_control:false,estado:true,cuenta_control_id:c2)
    cfg1=ins(ConfiguracionEntidadCuenta,descripcion:'CxC QA',entidad:'cliente',key:'cobrar',cuenta_contable_id:c1)
    cfg2=ins(ConfiguracionEntidadCuenta,descripcion:'CxP QA',entidad:'suplidor',key:'pagar',cuenta_contable_id:c2,is_nacional:true)
    ins(EntidadCuentaContable,origen_entidad_type:'Cliente',origen_entidad_id:@cliente,key:'cobrar',tipo_agrupacion_contable:'categoria',cuenta_contable_id:a1,configuracion_entidad_cuenta_id:cfg1,is_comun:true)
    ins(EntidadCuentaContable,origen_entidad_type:'Suplidor',origen_entidad_id:@suplidor,key:'pagar',tipo_agrupacion_contable:'categoria',cuenta_contable_id:a2,configuracion_entidad_cuenta_id:cfg2,is_comun:true)
    old=ins(PeriodoFiscal,fecha_inicio:Date.new(2025,1,1),fecha_cierre:Date.new(2025,12,31),estado:true,is_open:true)
    ins(DetallePeriodoFiscal,Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }.merge('periodo_fiscal_id'=>old))
    %w[venta_credito compra].each { |k| ins(TipoFactura,key:k,descripcion:k,referencia:k,serie:"N") }
    @a1=a1; @a2=a2
  end
  teardown { Thread.current[:has_contabilidad]=@prev; Thread.current[:current_user]=@user }
  def ins(klass,attrs)
    t=Time.current
    klass.insert_all!([attrs.merge(created_at:t,updated_at:t)],returning:%w[id]).rows.first.first
  end
  def encode(rows)
    campos=Contabilidad::ImportacionAperturaContable::CAMPOS
    Base64.strict_encode64(CSV.generate { |c| c << campos; rows.each { |r| c << campos.map { |k| r[k.to_sym] } } })
  end
  def rows
    [{tipo:'linea',asiento:'A',linea:'1',cuenta_id:@a1,entidad_type:'Cliente',entidad_id:@cliente,cuenta_comun:'true',debito:'100'},
     {tipo:'linea',asiento:'A',linea:'2',cuenta_id:@a2,entidad_type:'Suplidor',entidad_id:@suplidor,cuenta_comun:'true',credito:'100'},
     {tipo:'cxc',asiento:'A',linea:'1',entidad_id:@cliente,numero_documento:'QA-C',fecha_documento:'2025-12-01',fecha_vencimiento:'2026-02-01',divisa_id:@dop,divisa_funcional_id:@dop,fecha_tasa:'2026-01-01',importe_divisa:'100',tasa_aplicada:'1',importe_funcional:'100'},
     {tipo:'cxp',asiento:'A',linea:'2',entidad_id:@suplidor,numero_documento:'QA-P',fecha_documento:'2025-12-01',fecha_vencimiento:'2026-02-01',divisa_id:@dop,divisa_funcional_id:@dop,fecha_tasa:'2026-01-01',importe_divisa:'100',tasa_aplicada:'1',importe_funcional:'100'}]
  end
  def test_conciliacion_grupo
    t=SecureRandom.hex(4)
    ctrl=ins(CuentaContable,grupo_cuenta_id:CuentaContable.find(@a1).grupo_cuenta_id,descripcion:'Banco control',codigo:"BC-#{t}",nivel:1,origen:'D',tipo:'R',is_control:true,estado:true)
    acct=ins(CuentaContable,grupo_cuenta_id:CuentaContable.find(@a1).grupo_cuenta_id,descripcion:'Banco auxiliar',codigo:"BA-#{t}",nivel:2,origen:'D',tipo:'R',is_control:false,estado:true,cuenta_control_id:ctrl)
    banco=ins(Banco,nombre:"Banco #{t}",estado:true)
    tipo=ins(TipoCuentaBancaria,descripcion:'Corriente',estado:true)
    bank=ins(CuentaBancaria,banco_id:banco,tipo_cuenta_bancaria_id:tipo,divisa_id:@dop,cuenta_contable_id:acct,numero_cuenta:"123#{t}",descripcion:'Banco QA',estado:true)
    head=ins(CabezaAsientoContable,usuario_creador_id:@actor.id,periodo_fiscal_id:@period,tipo:AsientoContable.manual,fecha_equivalente:Date.new(2026,1,5),estado:true,is_validated:true,codigo:"B-#{t}",comentario:'QA banco')
    l1=ins(DetalleAsientoContable,cabeza_asiento_contable_id:head,cuenta_contable_auxiliar_id:acct,cuenta_contable_control_id:ctrl,valor_debito_decimal:40)
    l2=ins(DetalleAsientoContable,cabeza_asiento_contable_id:head,cuenta_contable_auxiliar_id:acct,cuenta_contable_control_id:ctrl,valor_debito_decimal:60)
    svc=Contabilidad::ConciliacionBancaria.new
    con=svc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-01-01',fecha_hasta:'2026-01-31',saldo_inicial_extracto:0,saldo_final_extracto:0},actor:@actor)

    tr=Contabilidad::TransitosBancarios.new
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) { svc.cerrar!(id:con[:id],actor:@actor) }
    [l1,l2].each do |l|
      a={detalle_asiento_contable_id:l,tipo:'deposito_transito',motivo:'QA',request_key:SecureRandom.uuid}
      tr.registrar!(id:con[:id],atributos:a,actor:@actor)
      assert_equal l,tr.registrar!(id:con[:id],atributos:a,actor:@actor)[:detalle_asiento_contable_id]
    end
    assert_equal 'cerrada',svc.cerrar!(id:con[:id],actor:@actor)[:estado]
    original=DetalleAsientoContable.find(l1).valor_debito_decimal
    DetalleAsientoContable.where(id:l1).update_all(valor_debito_decimal:41)
    err=assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
      svc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-02-01',fecha_hasta:'2026-02-28',saldo_inicial_extracto:0,saldo_final_extracto:100},actor:@actor)
    end
    assert_match(/detalle histórico verificable/,err.message)
    DetalleAsientoContable.where(id:l1).update_all(valor_debito_decimal:original)
    nextcon=svc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-02-01',fecha_hasta:'2026-02-28',saldo_inicial_extracto:0,saldo_final_extracto:100},actor:@actor)
    assert_equal 2,tr.arrastrados(ConciliacionBancaria.find(nextcon[:id])).count
    part=svc.agregar_partida!(conciliacion_id:nextcon[:id],atributos:{fecha:'2026-02-05',referencia:'QA',descripcion:'Grupo',monto:100},actor:@actor)[:partida][:id]
    svc.emparejar_grupo!(conciliacion_id:nextcon[:id],partida_id:part,detalle_ids:[l1,l2],actor:@actor)
    assert_equal 'cerrada',svc.cerrar!(id:nextcon[:id],actor:@actor)[:estado]
    # Un cierre anterior con un tránsito sin evidencia no puede arrastrarse.
    ConciliacionBancaria.where(id: nextcon[:id]).update_all(movimientos_gl_transito: 25)
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
      svc.crear!(atributos: { cuenta_bancaria_id: bank, fecha_desde: '2026-03-01', fecha_hasta: '2026-03-31',
        saldo_inicial_extracto: 100, saldo_final_extracto: 100 }, actor: @actor)
    end
    ConciliacionBancaria.where(id: nextcon[:id]).update_all(movimientos_gl_transito: 0, cobertura_transitos_snapshot: nil)
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
      svc.crear!(atributos: { cuenta_bancaria_id: bank, fecha_desde: '2026-03-01', fecha_hasta: '2026-03-31',
        saldo_inicial_extracto: 100, saldo_final_extracto: 100 }, actor: @actor)
    end
  end
end
