require 'test_helper'
require 'csv'
require 'base64'
require 'digest'
class ImportacionAperturaContableTest < ActiveSupport::TestCase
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
  def test_previsualizacion_detecta_divisa_funcional_invalida
    svc=Contabilidad::ImportacionAperturaContable.new
    bad=rows; bad[2][:importe_divisa]='50'; bad[2][:tasa_aplicada]='2'
    args={periodo_id:@period,fecha_asiento:'2025-12-31',archivo_base64:encode(bad)}
    pre=svc.previsualizar!(**args)
    assert_raises(StandardError) { svc.importar!(**args,lote:'qa-rate',actor:@actor) }
    assert_not_empty pre[:errores]
  end
  def test_previsualizacion_errores_fila
    svc=Contabilidad::ImportacionAperturaContable.new
    cases=[]
    a=rows; a[2][:entidad_id]=999999999; cases << a
    a=rows; a[2][:divisa_id]=999999999; cases << a
    a=rows; a[2][:divisa_funcional_id]=@usd; cases << a
    a=rows; a[2][:importe_divisa]='100.001'; a[2][:importe_funcional]='100.001'; a[0][:debito]='100.001'; a[1][:credito]='100.001'; a[3][:importe_divisa]='100.001'; a[3][:importe_funcional]='100.001'; cases << a
    a=rows; a[2][:importe_divisa]='50'; a[2][:importe_funcional]='50'; a << a[2].dup; cases << a
    cases.each do |bad|
      args={periodo_id:@period,fecha_asiento:'2025-12-31',archivo_base64:encode(bad)}
      errores=svc.previsualizar!(**args)[:errores]
      assert errores.any? { |e| e[:fila] }, errores.inspect
      assert_raises(Contabilidad::ImportacionAperturaContable::Error) { svc.importar!(**args,lote:'qa-invalid',actor:@actor) }
    end
  end
  def test_importacion_ciclo_completo
    svc=Contabilidad::ImportacionAperturaContable.new
    args={periodo_id:@period,fecha_asiento:'2025-12-31',archivo_base64:encode(rows)}
    antes=[CabezaAsientoContable.count, AperturaContable.count, AperturaImportacionContable.count]
    pre=svc.previsualizar!(**args)
    assert_empty pre[:errores], pre.inspect
    assert_equal antes,[CabezaAsientoContable.count, AperturaContable.count, AperturaImportacionContable.count]
    bad=rows; bad[0][:debito]='99'
    assert svc.previsualizar!(**args.merge(archivo_base64:encode(bad)))[:errores].any?
    assert_raises(Contabilidad::ImportacionAperturaContable::Error) { svc.importar!(**args.merge(archivo_base64:encode(bad)),lote:'qa-bad',actor:@actor) }
    apertura=svc.importar!(**args,lote:'qa-1',actor:@actor)
    assert_equal apertura.id,svc.importar!(**args,lote:'qa-1',actor:@actor).id
    assert_raises(Contabilidad::ImportacionAperturaContable::Error) { svc.importar!(**args.merge(archivo_base64:encode(bad)),lote:'qa-1',actor:@actor) }
    assert_equal 2,apertura.documentos_auxiliares.count
    assert_equal 1,AperturaImportacionContable.where(apertura_contable_id:apertura.id).count
    assert_equal Base64.strict_decode64(args[:archivo_base64]),AperturaImportacionContable.find_by!(apertura_contable_id:apertura.id).archivo
    assert_equal antes[0]+1,CabezaAsientoContable.count
    assert_raises(Contabilidad::ImportacionAperturaContable::Error) { svc.importar!(**args,lote:'qa-2',actor:@actor) }
    Contabilidad::AperturaContable.new.aprobar!(apertura_id:apertura.id,request_key:'qa-approve',actor:@actor)
    assert_equal 'aprobada',apertura.reload.estado
  end
end
