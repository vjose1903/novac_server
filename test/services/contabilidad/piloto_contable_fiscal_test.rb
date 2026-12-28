require 'test_helper'

# Ejecutar únicamente en una base QA desechable.
class PilotoContableFiscalTest < ActiveSupport::TestCase
  self.fixture_table_names = []
  self.use_transactional_tests = false

  test 'apertura, operación, conciliación, estados y cierres conservan el historial' do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    qa_assert_database!
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    previous_empresa = ENV['FIREBASE_EMPRESA_ID']
    previous_mora = MoraConfiguracion.proveedor
    begin
      ENV['FIREBASE_EMPRESA_ID'] = 'empresa-piloto-qa'
      MoraConfiguracion.reiniciar!
      MoraConfiguracion.proveedor = ->(_empresa) { false }
      token=SecureRandom.hex(6)
      actor=User.find(qa_insert(User, uid: SecureRandom.uuid,provider:'email',email:"qa-#{token}@example.test",usuario:"qa-#{token}",nombre:'QA',apellido:'Test',sexo:'i',telefono:'0000000000',fecha_nacimiento:Date.new(1990,1,1),estado:true))
      old=qa_insert(PeriodoFiscal,fecha_inicio:Date.new(2025,1,1),fecha_cierre:Date.new(2025,12,31),estado:true,is_open:false)
      period=qa_insert(PeriodoFiscal,fecha_inicio:Date.new(2026,1,1),fecha_cierre:Date.new(2026,12,31),estado:true,is_open:true)
      qa_insert(DetallePeriodoFiscal,Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { nil }.merge('enero'=>true,'periodo_fiscal_id'=>period))
      grupo=qa_insert(GrupoCuenta,descripcion:"Grupo #{token}",grupo:1,origen:'test',tipo:'test',estado:true)
      control=qa_insert(CuentaContable,grupo_cuenta_id:grupo,descripcion:'Control',codigo:"C-#{token}",nivel:1,origen:'C',tipo:'R',is_control:true,estado:true)
      grupo2=qa_insert(GrupoCuenta,descripcion:"Pasivo #{token}",grupo:2,origen:'test',tipo:'test',estado:true)
      control2=qa_insert(CuentaContable,grupo_cuenta_id:grupo2,descripcion:'Control CxP',codigo:"P-#{token}",nivel:1,origen:'C',tipo:'R',is_control:true,estado:true)
      cuentas=4.times.map{|i| qa_insert(CuentaContable,grupo_cuenta_id:i<2 ? grupo : grupo2,descripcion:"Aux #{i}",codigo:"A#{i}-#{token}",nivel:2,origen:'C',tipo:'R',is_control:false,estado:true,cuenta_control_id:i<2 ? control : control2)}
      local=qa_insert(Divisa,nombre:'Peso QA',simbolo:'RD$',code:'DOP',is_principal:true,estado:true)
      usd=qa_insert(Divisa,nombre:'USD QA',simbolo:'US$',code:'USD',is_principal:false,estado:true)
      cliente=qa_insert(Cliente,nombre:'Cliente',apellido:token,telefono:'123',direccion:'QA',sexo:'M',estado:true,balance:0,limite_credito:30,maximo_credito:999999,vendedor_id:actor.id)
      suplidor=qa_insert(Suplidor,nombre:"Suplidor #{token}",direccion:'QA',estado:true,divisa_id:local)
      cfgs=[['cliente','cobrar',true],['cliente','cobrar',true],['suplidor','pagar',true],['suplidor','pagar',false]].map.with_index do |(entidad,key,nac),i|
       qa_insert(ConfiguracionEntidadCuenta,descripcion:"Config #{i}",entidad:entidad,key:key,is_nacional:nac,cuenta_contable_id:control)
      end
      cuentas.each_with_index do |cuenta,i|
       qa_insert(EntidadCuentaContable,origen_entidad_type:i<2 ? 'Cliente' : 'Suplidor',origen_entidad_id:i<2 ? cliente : suplidor,key:i<2 ? 'cobrar' : 'pagar',tipo_agrupacion_contable:'categoria',cuenta_contable_id:cuenta,configuracion_entidad_cuenta_id:cfgs[i],is_comun:true)
      end
      %w[venta_credito compra recibo_ingreso pago_factura].each{|key| qa_insert(TipoFactura,key:key,descripcion:key,referencia:key,serie:'N')}
      qa_insert(ConfiguracionMonedaExtranjera,version:1,vigente_desde:Date.new(2025,1,1),motivo:'QA',user_creacion_id:actor.id,publicada_at:Time.current)
      asiento=qa_insert(CabezaAsientoContable,usuario_creador_id:actor.id,periodo_fiscal_id:old,tipo:AsientoContable.manual,fecha_equivalente:Date.new(2025,12,31),estado:true,is_validated:true,codigo:"AP-#{token}",comentario:'APERTURA CONTABLE: QA')
      lines=[100,200,120,180].each_with_index.map do |v,i|
       qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:asiento,cuenta_contable_auxiliar_id:cuentas[i],cuenta_contable_control_id:i<2 ? control : control2,valor_debito_decimal:i<2 ? v : nil,valor_credito_decimal:i>=2 ? v : nil,cuenta_comun:true)
      end
      docs=lines.each_with_index.map do |line,i|
       {detalle_asiento_contable_id:line,tipo:i<2 ? 'cxc' : 'cxp',entidad_type:i<2 ? 'Cliente' : 'Suplidor',entidad_id:i<2 ? cliente : suplidor,numero_documento:"DOC-#{i}",fecha_documento:'2025-12-01',fecha_vencimiento:'2026-02-01',divisa_id:[local,usd,local,usd][i],divisa_funcional_id:local,fecha_tasa:'2026-01-01',importe_divisa:[100,10,120,9][i].to_s,tasa_aplicada:[1,20,1,20][i].to_s,importe_funcional:[100,200,120,180][i].to_s}
      end
      s=Contabilidad::AperturaContable.new
      Thread.current[:has_contabilidad]=false
      begin
       s.crear!(periodo_id:period,asiento_ids:[asiento],request_key:'gate-off',actor:actor,documentos:docs)
       raise 'accepted opening when accounting off'
      rescue Contabilidad::AperturaContable::Error => e
       assert_match(/contabilidad/i, e.message)
      end
      Thread.current[:has_contabilidad]=true
      base={periodo_id:period,asiento_ids:[asiento],actor:actor}
      begin
       s.crear!(**base,request_key:'bad-sum',documentos:docs.map.with_index{|d,i| i==0 ? d.merge(importe_divisa:'99',importe_funcional:'99') : d})
       raise 'accepted unmatched GL'
      rescue Contabilidad::AperturaAuxiliares::Error => e
       assert_match(/concili/i, e.message)
      end
      b=s.crear!(**base,request_key:'create',documentos:docs)
      qa_check(s.crear!(**base,request_key:'create',documentos:docs).id==b.id,'idempotent draft')
      begin
       s.crear!(**base,request_key:'create',documentos:docs.reverse)
       raise 'different fingerprint accepted'
      rescue Contabilidad::AperturaContable::Error => e
       assert_match(/clave/i, e.message)
      end
      before=[CabezaAsientoContable.count,DetalleAsientoContable.count]
      a=s.aprobar!(apertura_id:b.id,request_key:'approve',actor:actor)
      qa_check(a.estado=='aprobada','approved')
      qa_check(s.aprobar!(apertura_id:b.id,request_key:'approve',actor:actor).id==a.id,'idempotent approval')
      qa_check(before==[CabezaAsientoContable.count,DetalleAsientoContable.count],'GL not duplicated')
      qa_check(a.documentos_auxiliares.count==4 && CabeceraFactura.where(es_apertura_auxiliar:true).count==4,'four operational documents')
      qa_check(PartidaCuentaCobrarDivisa.where(evento:'apertura').count==1 && PartidaCuentaPagarDivisa.where(evento:'apertura').count==1,'FX opening subledgers')
      qa_check(a.documentos_auxiliares.sum(:importe_funcional)==600,'document functional totals')
      doc=a.documentos_auxiliares.first
      qa_check(!doc.update(numero_documento:'changed'),'approved evidence immutable')
      Thread.current[:current_user]={id:actor.id}
      Thread.current[:has_contabilidad]=true
      bankctrl=qa_insert(CuentaContable,grupo_cuenta_id:grupo,descripcion:'Banco control',codigo:"BC-#{token}",nivel:1,origen:'D',tipo:'R',is_control:true,estado:true)
      bankacct=qa_insert(CuentaContable,grupo_cuenta_id:grupo,descripcion:'Banco auxiliar',codigo:"BA-#{token}",nivel:2,origen:'D',tipo:'R',is_control:false,estado:true,cuenta_control_id:bankctrl)
      banco=qa_insert(Banco,nombre:"Banco #{token}",estado:true)
      banco_tipo=qa_insert(TipoCuentaBancaria,descripcion:'Corriente',estado:true)
      bank=qa_insert(CuentaBancaria,banco_id:banco,tipo_cuenta_bancaria_id:banco_tipo,divisa_id:local,cuenta_contable_id:bankacct,numero_cuenta:"123#{token}",descripcion:'Banco QA',estado:true,has_chequera:true)
      qa_insert(SecuenciaDocumento,origen_secuencia_type:'CuentaBancaria',origen_secuencia_id:bank,secuencia:1)
      %w[recibo_ingreso pago_factura].each do |key|
       t=TipoFactura.find_by!(key:key)
       qa_insert(SecuenciaFactura,tipo_factura_id:t.id,secuencia:0)
      end
      control_cheque,transito_cheque=qa_acct(grupo,"TC#{token}",'D','R')
      qa_template('deposito_cobro_vinculado',[
        {lado:'debito',importe_key:'total',ambito:'documento',selector_tipo:'cuenta_bancaria',selector_key:'banco_deposito'},
        {lado:'credito',importe_key:'total',ambito:'documento',selector_tipo:'cuenta_origen',selector_key:'cuenta_contrapartida_deposito'}])
      qa_template('recibo_ingreso',[
       {lado:'credito',importe_key:'deposito',ambito:'aplicacion',selector_tipo:'cuenta_origen',selector_key:'cuenta_por_cobrar',omitir_si_cero:true},
       {lado:'credito',importe_key:'mora',ambito:'aplicacion',selector_tipo:'cuenta_fija',selector_key:'mora',cuenta_contable_id:bankacct,omitir_si_cero:true},
       {lado:'debito',importe_key:'monto_pago',ambito:'pago',selector_tipo:'cuenta_forma_pago',selector_key:'Efectivo',cuenta_contable_id:bankacct,omitir_si_cero:true},
       {lado:'debito',importe_key:'monto_pago',ambito:'pago',selector_tipo:'cuenta_forma_pago',selector_key:'Cheque',cuenta_contable_id:transito_cheque,omitir_si_cero:true}
      ])
      qa_template('pago_suplidor_cheque',[
       {lado:'debito',importe_key:'deposito',ambito:'aplicacion',selector_tipo:'cuenta_origen',selector_key:'cuenta_por_pagar',omitir_si_cero:true},
       {lado:'credito',importe_key:'monto_pago',ambito:'pago',selector_tipo:'cuenta_bancaria',selector_key:'banco_cheque',omitir_si_cero:false}
      ])
      report=Contabilidad::ReportesContables.new
      CuentaContable.where(id:[control,*cuentas[0,2]]).update_all(origen:'D')
      qa_classify(control,{balance_categoria:'activo'},actor)
      qa_classify(control2,{balance_categoria:'pasivo'},actor)
      g3=qa_insert(GrupoCuenta,descripcion:"Patrimonio #{token}",grupo:3,origen:'test',tipo:'test',estado:true)
      g4=qa_insert(GrupoCuenta,descripcion:"Ingreso #{token}",grupo:4,origen:'test',tipo:'test',estado:true)
      ec,e=qa_acct(g3,"E#{token}",'C','R')
      bc,bridge=qa_acct(g3,"B#{token}",'C','R')
      ic,income=qa_acct(g4,"I#{token}",'C','N')
      oc,otherasset=qa_acct(grupo,"O#{token}",'D','R')
      [bankctrl,oc,control_cheque].each{|id|qa_classify(id,{balance_categoria:'activo'},actor)}
      [ec,bc].each{|id|qa_classify(id,{balance_categoria:'patrimonio'},actor)}
      qa_classify(ic,{estado_resultados_categoria:'ingreso'},actor)
      # Operación real a crédito dentro del mismo período del piloto.
      g6=qa_insert(GrupoCuenta,descripcion:"Gasto #{token}",grupo:6,origen:'D',tipo:'test',estado:true)
      gc,expense=qa_acct(g6,"G#{token}",'D','N')
      qa_classify(gc,{estado_resultados_categoria:'gasto'},actor)
      service_type=qa_insert(TipoArticulo,descripcion:"Servicio #{token}",tipo:TipoArticuloType.servicio)
      service=qa_insert(Articulo,tipo_articulo_id:service_type,nombre:"Servicio #{token}",codigo:"S#{token}",
        estado:true,existencia:0,costo_principal:25,precio_principal:25,medida:'Unidad')
      qa_template('factura_venta_credito',[
        {lado:'debito',importe_key:'total',ambito:'documento',selector_tipo:'entidad_configurada',
         selector_entidad:'cliente',selector_key:'cobrar',configuracion_entidad_cuenta_id:cfgs[0],omitir_si_cero:false},
        {lado:'credito',importe_key:'base_bruta',ambito:'detalle',selector_tipo:'cuenta_fija',
         selector_key:'ventas',cuenta_contable_id:income,omitir_si_cero:false}
      ])
      cxc=a.documentos_auxiliares.find_by!(tipo:'cxc',divisa_id:local)
      cxp=a.documentos_auxiliares.find_by!(tipo:'cxp',divisa_id:local)
      recparams={tipo_factura_id:TipoFactura.find_by!(key:'recibo_ingreso').id,cliente_id:cliente,total:40,bruto:40,mora:0,devuelta:0,balance_cliente:300,estado:true,fecha_calculo:'2026-01-12',empresa_id:'empresa-piloto-qa',usa_mora:false,metodos_de_pago:[{forma_pago:'Efectivo',monto:40}],detalle_recibos:[{cabecera_factura_id:cxc.cabecera_factura_id,deposito:40,mora:0,pago_total:false,modo_mora:'personalizada',mora_aplicable:0,balance_esperado:60+40}]}
      r=travel_to(Time.zone.local(2026, 1, 12, 12)) do
        RecibosIngreso.create_update_recibo(ActionController::Parameters.new(recparams),true)
      end
      qa_check(r.status_valid,"local CxC receipt #{r.get_msgs.to_a.inspect}")
      qa_check(cxc.reload.saldo[:divisa]==60 && cxc.cabecera_factura.reload.balance.to_d==60,'local CxC partial balance')

      cxp=a.documentos_auxiliares.find_by!(tipo:'cxp',divisa_id:local)
      payparams={idempotency_key:SecureRandom.uuid,suplidor_id:suplidor,fecha_equivalente:'2026-01-14',metodos_de_pago:[{forma_pago:'Cheque',monto:30,cuenta_bancaria_id:bank}],pago_factura_detalles:[{cabecera_factura_id:cxp.cabecera_factura_id,deposito:30}]}
      svc=Contabilidad::PagoSuplidorConCheque.new(payparams)
      svc.crear
      r=svc.instance_variable_get(:@response)
      qa_check(r.status_valid,"local payment #{r.get_msgs.to_a.inspect}")
      qa_check(cxp.reload.saldo[:divisa]==90,'local CxP 90')

      # El cheque se deposita y rechaza con reversas históricas, sin alterar el saldo final.
      Contabilidad::ChequesRecibidos.publicar!(atributos:{vigente_desde:'2026-01-01',motivo:'Piloto',
        cuenta_transitoria_id:transito_cheque,tratamiento_rechazo:'revertir_cobro'},actor:actor)
      Contabilidad::ConfiguracionLiquidacionDeposito.new.publicar!(atributos:{
        vigente_desde:'2026-01-01',motivo:'Piloto',politica_fecha_reversa:'periodo_original',
        origenes:[{tipo_origen:'traslado_caja',habilitado:false,modo_contrapartida:'cuenta_fija'},
          {tipo_origen:'cobro_vinculado',habilitado:true,modo_contrapartida:'cuenta_origen_vinculada'},
          {tipo_origen:'otro',habilitado:false,modo_contrapartida:'seleccion_documento'}]},actor:actor)
      cheque_params=recparams.merge(total:10,bruto:10,balance_cliente:60,fecha_calculo:'2026-01-24',
        metodos_de_pago:[{forma_pago:'Cheque',monto:10}],
        cheques_recibidos:[{metodo_pago_indice:0,numero:"CH#{token}",banco:'Banco QA',fecha_cheque:'2026-01-23'}],
        detalle_recibos:[{cabecera_factura_id:cxc.cabecera_factura_id,deposito:10,mora:0,pago_total:false,
          modo_mora:'personalizada',mora_aplicable:0,balance_esperado:60}])
      r=travel_to(Time.zone.local(2026,1,24,12)) { RecibosIngreso.create_update_recibo(ActionController::Parameters.new(cheque_params),true) }
      qa_check(r.status_valid,"cheque recibido #{r.get_msgs.to_a.inspect}")
      recibo=RecibosIngreso.where(cliente_id:cliente).order(id: :desc).first!
      cheque=ChequeRecibido.find_by!(recibos_ingreso_id:recibo.id)
      deposito=Deposito.create!(cuenta_bancaria_id:bank,divisa_id:local,user_creador_id:actor.id,
        fecha_equivalente:Date.new(2026,1,24),monto:10,tasa:1,monto_local:10,estado:true,
        tipo_origen:'cobro_vinculado',es_moneda_funcional_snapshot:true,divisa_codigo_snapshot:'DOP')
      liq=Contabilidad::LiquidacionesDepositos.new.liquidar!(deposito:deposito,fecha_liquidacion:'2026-01-24',
        request_key:'piloto-cheque-deposito',evidencia_bancaria:'Piloto',recibo_ingreso_id:recibo.id,
        cheque_recibido_id:cheque.id,actor:actor)
      rechazo=Contabilidad::RechazosChequesRecibidos.new
      rechazo_args={cheque_id:cheque.id,fecha_efectiva:'2026-01-24',motivo:'Rechazo QA',
        evidencia_bancaria:'Aviso QA',request_key:'piloto-cheque-rechazo',actor:actor}
      rechazado=rechazo.rechazar!(**rechazo_args)
      qa_check(rechazado.reversion_liquidacion_deposito_id==liq.reversion.id &&
        rechazo.rechazar!(**rechazo_args).id==rechazado.id && cxc.reload.saldo[:divisa]==60,
        'cheque depositado y rechazado restaura CxC sin duplicación')

      chctrl,chacct=qa_acct(grupo,"BCO#{token}",'D','R')
      chbank=qa_insert(CuentaBancaria,banco_id:banco,tipo_cuenta_bancaria_id:banco_tipo,divisa_id:local,
        cuenta_contable_id:chacct,numero_cuenta:"COM#{token}",descripcion:'Banco cargos QA',estado:true)
      efe=Contabilidad::ConfiguracionFlujoEfectivo.new
      politicas=PoliticaFlujoEfectivo::OPCIONES.except('base_ajuste_indirecto').map{|k,v|{politica:k,opcion:({'transferencias_propias'=>'excluir_del_flujo','efectivo_restringido'=>'incluir_con_efectivo','moneda_extranjera'=>'sin_saldos_en_moneda_extranjera','partidas_no_monetarias'=>'bloquear_si_falta_ajuste'}.fetch(k,'operacion'))}}
      catalogo=efe.send(:opciones_selectores_evento).select{|x|%w[RecibosIngreso PagoFactura LiquidacionDeposito Deposito].include?(x[:fuente])}
      reglas=catalogo.select{|x| %w[pago_suplidor_cheque medio_pago_efectivo banco_deposito].include?(x[:rol])}.map.with_index{|x,i| x.slice(:fuente,:evento,:rol,:plantilla_key,:plantilla_version).merge(selector_tipo:'evento',actividad:'operacion',rubro:"Cobros y pagos #{i}",orden:i+1)}
      reglas << {selector_tipo:'manual',actividad:'operacion',rubro:'Comisiones',orden:reglas.size+1}
      begin
      efecfg=efe.publicar!(atributos:{vigente_desde:'2026-01-01',motivo:'Piloto QA',metodo:'directo',cuentas:[bankacct,chacct].map{|id| {cuenta_contable_id:id,clasificacion:'efectivo',restringida:false}},politicas:politicas,reglas:reglas},actor:actor)
      rescue ActiveRecord::RecordInvalid => e
       puts "INVALID #{e.record.class} #{e.record.errors.full_messages.inspect} #{e.record.errors.details.inspect}"
       raise
      end
      res=report.estado_flujo_efectivo(periodo_fiscal_id:period)
      qa_check(res[:preparado_para_estado_oficial],"EFE direct official: #{res[:bloqueos].inspect}")
      qa_check(res[:resumen][:saldo_final_mayor].to_d==10 && res[:resumen][:flujo_neto].to_d==10,'EFE cash 0 + 40 - 30 = 10')
      bsvc=Contabilidad::ConciliacionBancaria.new
      brec=bsvc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-01-01',fecha_hasta:'2026-01-31',saldo_inicial_extracto:'0',saldo_final_extracto:'0'},actor:actor)
      bid=brec[:id]
      lines=DetalleAsientoContable.where(cuenta_contable_auxiliar_id:bankacct).order(:id).to_a
      qa_check(lines.size==4 && lines.sum { |l| (l.valor_debito_decimal || 0) - (l.valor_credito_decimal || 0) } == 10,
        'movimientos bancarios y reversa compensados')
      transitos=Contabilidad::TransitosBancarios.new
      lines.each_with_index do |l,i|
       monto=(l.valor_debito_decimal||0)-(l.valor_credito_decimal||0)
       tipo=monto.positive? ? 'deposito_transito' : 'cheque_pendiente'
       args={detalle_asiento_contable_id:l.id,tipo:tipo,motivo:'Piloto QA',request_key:"transito-#{i}"}
       transitos.registrar!(id:bid,atributos:args,actor:actor)
       transitos.registrar!(id:bid,atributos:args,actor:actor)
      end
      closed=bsvc.cerrar!(id:bid,actor:actor)
      qa_check(closed[:estado]=='cerrada','bank reconciliation closed')


      # Conciliación documental por cuenta histórica, antes de revaluar o cerrar.
      esperados = [60, 200, 90, 180]
      a.documentos_auxiliares.order(:apertura_contable_linea_id).each_with_index do |documento, i|
        cuenta = documento.apertura_contable_linea.detalle_asiento_contable.cuenta_contable_auxiliar_id
        lineas_mayor = DetalleAsientoContable.joins(:cabeza_asiento_contable).where(
          cuenta_contable_auxiliar_id: cuenta, cabezas_asientos_contables: { estado: true, is_validated: true })
          .where('cabezas_asientos_contables.fecha_equivalente <= ?', Date.new(2026, 1, 31))
        neto = lineas_mayor.sum(:valor_debito_decimal).to_d - lineas_mayor.sum(:valor_credito_decimal).to_d
        neto = -neto if documento.tipo == 'cxp'
        qa_check(documento.saldo[:funcional] == esperados[i] && neto == esperados[i],
          "#{documento.tipo} #{documento.numero_documento}: auxiliar y mayor #{esperados[i]}")
      end

      qa_template('factura_compra',[
        {lado:'debito',importe_key:'base_bruta',ambito:'detalle',selector_tipo:'cuenta_fija',
         selector_key:'compras',cuenta_contable_id:expense,omitir_si_cero:false},
        {lado:'credito',importe_key:'total',ambito:'documento',selector_tipo:'entidad_configurada',
         selector_entidad:'suplidor',selector_key:'pagar',configuracion_entidad_cuenta_id:cfgs[2],omitir_si_cero:false}
      ])
      doc_type=qa_insert(TipoFactura,key:'factura_sin_comprobante',descripcion:'Factura sin comprobante',referencia:'00',serie:'normal')
      qa_insert(SecuenciaFactura,tipo_factura_id:doc_type,secuencia:0)
      qa_insert(SecuenciaComprobante,tipo_factura_id:doc_type,secuencia:90_000_000,referencia:'00',desde:90_000_000,
        hasta:90_000_010,fecha_compra:Date.new(2026,1,1),fecha_valida:Date.new(2027,12,31),estado:true,usado:false)
      venta_tipo=TipoFactura.find_by!(key:'venta_credito')
      compra_tipo=TipoFactura.find_by!(key:'compra')
      qa_insert(SecuenciaFactura,tipo_factura_id:venta_tipo.id,secuencia:0)
      qa_insert(SecuenciaFactura,tipo_factura_id:compra_tipo.id,secuencia:0)
      facturas_piloto = []
      [
        {tipo:'venta',FACTURA_DE:venta_tipo.id,tipo_factura_id:doc_type,cliente_id:cliente},
        {tipo:'compra',FACTURA_DE:compra_tipo.id,tipo_factura_id:compra_tipo.id,suplidor_id:suplidor,numero_comprobante:"QA-#{token}"}
      ].each do |attrs|
        payload=ActionController::Parameters.new(attrs.merge(idempotency_key:SecureRandom.uuid,condicion:'Crédito',
          fecha_equivalente:'2026-01-21',serie:'normal',divisa_id:local,total_factura:25,Bruto:25,itbis:0,descuento:0,balance:25,
          detalle_facturas:[{articulo_id:service,codigo:"S#{token}",unidad:'Unidad',cantidad:1,cantidad_en_unidades:1,
            total:25,precio:25,costo:25,itbis:0,descuento_valor:0}]))
        result=CabeceraFactura.create_factura(payload,true)
        qa_check(result.status_valid,"#{attrs[:tipo]} real: #{result.get_msgs.to_a.inspect}")
        factura=CabeceraFactura.find(result.get_data[:id] || result.get_data['id'])
        facturas_piloto << factura
        evento=attrs[:tipo]=='venta' ? 'factura_venta_credito' : 'factura_compra'
        gl=ContabilizacionAutomatica.find_by!(origen_type:'CabeceraFactura',origen_id:factura.id,evento_key:evento)
          .cabeza_asiento_contable.detalles_asientos_contables
        qa_check(gl.sum(:valor_debito_decimal)==25 && gl.sum(:valor_credito_decimal)==25 && factura.balance.to_d==25,
          "#{attrs[:tipo]} GL y saldo 25")
      end
      # Evidencia fiscal de las operaciones reales del piloto, con comprobantes sintéticos.
      qa_insert(ConfiguracionFiscal,version:1,vigente_desde:Date.new(2026,1,1),rnc:'131996035',
        regimen:'general',modo_emisor:'no_electronico',usa_itbis:false,presenta_606:true,presenta_607:true,
        cuentas:{},actor_id:actor.id)
      registro_fiscal=Contabilidad::Fiscal::Registro.new
      facturas_piloto.each do |factura|
        venta=factura.tipo=='venta'
        factura.update_columns(numero_comprobante:venta ? 'B0200000001' : 'B0100000002')
        campos=venta ? Contabilidad::Fiscal::Registro::CAMPOS_607 : Contabilidad::Fiscal::Registro::CAMPOS_606
        datos=campos.index_with { '0' }.merge(venta ?
          { 'tipo_ingreso'=>'1','monto_facturado'=>'25','credito'=>'25' } :
          { 'id_fiscal'=>'123456789','tipo_id'=>'1','tipo_bien'=>'2','forma_pago'=>'4','bienes'=>'25' })
        registro_fiscal.registrar!(atributos:{documento_type:'CabeceraFactura',documento_id:factura.id,
          formato:venta ? '607' : '606',datos:datos,detalle_itbis_ids:[]},actor:actor)
      end
      fiscal=Contabilidad::Fiscal::Declaracion.new
      declaracion=fiscal.crear!(periodo_fiscal_id:period,mes:1,actor:actor)
      qa_check(fiscal.crear!(periodo_fiscal_id:period,mes:1,actor:actor).id==declaracion.id,'declaración idempotente')
      qa_check(fiscal.vigente?(declaracion) && declaracion.snapshot['filas'].size==2,'conciliación fiscal de venta y compra')
      qa_check(fiscal.exportar!(declaracion:declaracion,formato:'606').first.include?('B0100000002'),'606 exportado')
      qa_check(declaracion.snapshot['resumen_consumo']['cantidad']==1,'607 consumo resumido')
      ClasificacionPatrimonio.create!(cuenta_contable_id:e,user:actor,vigente_desde:'2020-01-01',categoria:'aporte',motivo:'QA')
      h=qa_insert(CabezaAsientoContable,usuario_creador_id:actor.id,periodo_fiscal_id:period,tipo:AsientoContable.manual,fecha_equivalente:'2026-01-20',estado:true,is_validated:true,codigo:"AC-#{token}",comentario:'QA devengo')
      qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:h,cuenta_contable_auxiliar_id:otherasset,cuenta_contable_control_id:oc,valor_debito_decimal:25)
      qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:h,cuenta_contable_auxiliar_id:income,cuenta_contable_control_id:ic,valor_credito_decimal:25)
      er=report.estado_resultados(periodo_fiscal_id:period)
      qa_check(er[:totales][:resultado_neto].to_d==25,'results 25')
      bg=report.balance_general(periodo_fiscal_id:period)
      qa_check(bg[:totales][:diferencia].to_d==0 && bg[:totales][:resultado_no_cerrado].to_d==25,'balance balances with accrued result')
      filtros_estado={desde:'2026-01-01',hasta:'2026-01-31',anterior_desde:'2025-12-01',anterior_hasta:'2025-12-31'}
      comparativos=Contabilidad::EstadosComparativos.new.consultar(**filtros_estado)
      qa_check(comparativos[:oficial] && comparativos[:patrimonio][:conciliado],'estados comparativos y patrimonio conciliados')
      notas_estado=Contabilidad::NotasEstadosFinancieros.new
      nota_estado=notas_estado.guardar!(atributos:filtros_estado.merge(clave:'patrimonio',titulo:'Patrimonio QA',
        contenido:'Evidencia sintética del período',referencia:'QA'),actor:actor)
      qa_check(!notas_estado.estado(nota_estado)[:estados_modificados],'nota financiera ligada a estados históricos')
      reval = Contabilidad::RevaluacionAuxiliaresFx.new
      assert Contabilidad::RevaluacionAuxiliaresFx.habilitada?, 'Habilite revaluación FX solo en el entorno aislado de QA.'
      gc, gain = qa_acct(g4, "GX#{token}", 'C', 'N')
      gp, loss = qa_acct(g4, "PX#{token}", 'D', 'N')
      qa_classify(gc, {estado_resultados_categoria:'otros_ingresos'}, actor)
      qa_classify(gp, {estado_resultados_categoria:'otros_gastos'}, actor)
      reval.configurar!(atributos:{vigente_desde:'2026-01-01',fuente_tasa:'captura_manual',politica_reversa:'primer_dia_siguiente',cuenta_ganancia_id:gain,cuenta_perdida_id:loss},actor:actor)
      conciliacion_fx = reval.previsualizar(fecha_corte: Date.new(2026, 1, 31), tasas: [{
        divisa_id: usd, tasa: '21', fecha_tasa: '2026-01-31', motivo: 'Tasa sintética QA'
      }])
      qa_check(conciliacion_fx[:errores].empty? && conciliacion_fx[:conciliacion].all? { |fila| fila[:diferencia].zero? } &&
        conciliacion_fx[:conciliacion].size == 2, 'CxC/CxP FX conciliados con mayor antes de revaluar')
      revaluar = lambda do |mes|
        fecha = Date.new(2026, mes, 1).end_of_month
        tasas = [{divisa_id:usd,tasa:'21',fecha_tasa:fecha.to_s,motivo:'Tasa sintética QA'}]
        registro = reval.crear!(fecha_corte:fecha,tasas:tasas,request_key:"fx-#{mes}",actor:actor)
        qa_check(reval.crear!(fecha_corte:fecha,tasas:tasas,request_key:"fx-#{mes}",actor:actor).id==registro.id,'FX idempotente')
        registro
      end
      fx = revaluar.call(1)
      qa_check(fx.lineas.sum(:diferencia)==19 && fx.lineas.count==2 && fx.lineas.find_by!(tipo:'cxc').diferencia==10 && fx.lineas.find_by!(tipo:'cxp').diferencia==9,'FX CxC +10, CxP +9')
      qa_check(report.estado_resultados(periodo_fiscal_id:period)[:totales][:resultado_neto].to_d==26,'resultado incluye FX')
      # Comisión con asiento manual ya validado: identificación no duplica el GL.
      qa_classify(chctrl,{balance_categoria:'activo'},actor)
      chhead=qa_insert(CabezaAsientoContable,usuario_creador_id:actor.id,periodo_fiscal_id:period,
        tipo:AsientoContable.manual,fecha_equivalente:Date.new(2026,1,23),estado:true,is_validated:true,codigo:"COM-#{token}")
      chline=qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:chhead,cuenta_contable_auxiliar_id:chacct,
        cuenta_contable_control_id:chctrl,valor_credito_decimal:2)
      qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:chhead,cuenta_contable_auxiliar_id:expense,
        cuenta_contable_control_id:gc,valor_debito_decimal:2)
      CabezaAsientoContable.transaction do
        detalle=DetalleAsientoContable.find(chline)
        detalle.efe_regla_id_solicitada=efecfg.reglas_flujo_efectivo.find_by!(selector_tipo:'manual').id
        detalle.efe_regla_manual_presente=true
        asiento=CabezaAsientoContable.find(chhead)
        Contabilidad::ClasificadorManualFlujoEfectivo.new.sincronizar!(asiento:asiento,
          detalles:[detalle],snapshot_antes:{},actor:actor)
      end
      chcon=bsvc.crear!(atributos:{cuenta_bancaria_id:chbank,fecha_desde:'2026-01-01',fecha_hasta:'2026-01-31',
        saldo_inicial_extracto:0,saldo_final_extracto:-2},actor:actor)
      chpart=bsvc.agregar_partida!(conciliacion_id:chcon[:id],atributos:{fecha:'2026-01-23',
        referencia:'COM',descripcion:'Comisión',monto:-2},actor:actor)[:partida][:id]
      cargo=Contabilidad::IdentificadorCargosBancarios.new
      args={id:chcon[:id],partida_id:chpart,actor:actor,atributos:{tipo:'comision',motivo:'Piloto',
        request_key:'piloto-comision',detalle_asiento_contable_id:chline}}
      before= CabezaAsientoContable.count
      registro=cargo.registrar!(**args)
      qa_check(cargo.registrar!(**args)[:identificacion][:id]==registro[:identificacion][:id] &&
        CabezaAsientoContable.count==before,'comisión sin duplicar asiento')
      bsvc.cerrar!(id:chcon[:id],actor:actor)
      qa_month(period,1,'close_month',actor)
      qa_month(period,1,'reopen_month',actor)
      qa_check(!fiscal.vigente?(declaracion) && declaracion.reload.huella.present?,'reapertura conserva y marca declaración para revisión')
      nueva_declaracion=fiscal.crear!(periodo_fiscal_id:period,mes:1,actor:actor)
      qa_check(nueva_declaracion.version==declaracion.version+1 && fiscal.vigente?(nueva_declaracion),'nueva versión fiscal')
      qa_month(period,1,'close_month',actor)
      (2..12).each do |m|
        qa_month(period,m,'open_month',actor)
        if m == 2
          siguiente=bsvc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-02-01',fecha_hasta:'2026-02-28',saldo_inicial_extracto:'0',saldo_final_extracto:'10'},actor:actor)
          qa_check(transitos.arrastrados(ConciliacionBancaria.find(siguiente[:id])).count==4,'arrastre banco')
          lines.each_with_index do |l,i|
            monto=(l.valor_debito_decimal||0)-(l.valor_credito_decimal||0)
            part=bsvc.agregar_partida!(conciliacion_id:siguiente[:id],atributos:{fecha:'2026-02-05',referencia:"FEB#{i}",descripcion:'QA',monto:monto.to_s},actor:actor)
            bsvc.emparejar!(conciliacion_id:siguiente[:id],partida_id:part[:partida][:id],detalle_id:l.id,actor:actor)
          end
          cierre_feb=bsvc.cerrar!(id:siguiente[:id],actor:actor)
          qa_check(cierre_feb[:estado]=='cerrada','cierre febrero banco')
          efe_feb=report.estado_flujo_efectivo(periodo_fiscal_id:period)
          qa_check(efe_feb[:preparado_para_estado_oficial], "EFE febrero: #{efe_feb[:bloqueos].inspect}")
          qa_check(efe_feb[:resumen][:flujo_neto].to_d==8,'EFE sin duplicar tránsitos y con comisión')
        end
        fecha_reversa = Date.new(2026,m,1)
        reversa = reval.revertir!(id:fx.id,fecha:fecha_reversa,request_key:"fx-reversa-#{m}",motivo:'Reversa mensual QA',actor:actor)
        qa_check(reversa.lineas.sum(:diferencia)==-19,'reversa FX histórica')
        fx = revaluar.call(m)
        qa_month(period,m,'close_month',actor)
      end
      qa_check(DetallePeriodoFiscal.find_by!(periodo_fiscal_id:period).attributes.slice(*Contabilidad::TransicionMensualPeriodoFiscal::MESES).values.all?{|v|v==false},'monthly close/reopen and all 12 closed')
      Contabilidad::ConfiguracionCierreAnual.new.guardar!(atributos:{cuenta_puente_id:bridge,cuenta_acumulacion_id:e,alcance_cuentas_nominales:'todas_nominales',fecha_reverso:'periodo_original',tratamiento_dimensiones:'por_entidad',nominal_inactiva:'incluir_saldo'},actor:actor)
      annual=Contabilidad::CierreAnual.new
      closedyear=annual.ejecutar(periodo_id:period,accion:'close_year',actor:actor,motivo:'QA piloto',request_key:'annual-close')
      qa_check(!PeriodoFiscal.find(period).is_open && closedyear.estado=='cerrado','annual closing')
      qa_check(annual.ejecutar(periodo_id:period,accion:'close_year',actor:actor,motivo:'QA piloto',request_key:'annual-close').id==closedyear.id,'annual idempotent')
      qa_check(report.estado_resultados(periodo_fiscal_id:period)[:totales][:resultado_neto].to_d==24,'closed income not duplicated')
      rev=annual.ejecutar(periodo_id:period,accion:'reopen_year',actor:actor,motivo:'QA piloto',request_key:'annual-reopen')
      qa_check(PeriodoFiscal.find(period).is_open && rev.estado=='reabierto','annual reopen by reversing')
      qa_check(CabezaAsientoContable.where(operacion_cierre_anual:'reverso_nominal').exists?,'annual reversal retained')
      qa_check(report.balance_general(periodo_fiscal_id:period)[:totales][:diferencia].to_d==0,'reopened balance remains balanced')

    ensure
      Thread.current[:current_user] = previous_user
      Thread.current[:has_contabilidad] = previous_accounting
      MoraConfiguracion.reiniciar!
      MoraConfiguracion.proveedor = previous_mora
      ENV['FIREBASE_EMPRESA_ID'] = previous_empresa
    end
  end

  private

  def qa_assert_database!
    connection = ActiveRecord::Base.connection
    database = connection.select_value('select current_database()')
    user = connection.select_value('select current_user')
    address = connection.select_value('select inet_server_addr()::text')
    raise 'El piloto requiere una base y un usuario exclusivos de QA.' unless
      Rails.env.test? && database.to_s.match?(/\Anovac_qa_pilot_[a-zA-Z0-9_]+\z/) && user.to_s.start_with?('qa_') &&
      ENV['NOVAC_QA_PG_ADDRESS'].present? && address == ENV['NOVAC_QA_PG_ADDRESS']
  end


  def qa_insert(model, attrs)
    now=Time.current
    attrs={created_at: now, updated_at: now}.merge(attrs)
    model.insert_all!([attrs], returning: %w[id]).rows.first.first
  end

  def qa_check(v,msg)
    assert v, msg
  end

  def qa_template(key,lines)
   id=qa_insert(PlantillaAsientoAutomatico,key:key,nombre:key,version:1,vigente_desde:Date.new(2026,1,1),estado:true,publicada_at:Time.current)
   lines.each_with_index do |line,i|
    qa_insert(LineaPlantillaAsientoAutomatico,{plantilla_asiento_automatico_id:id,orden:i+1,concepto:key}.merge(line))
   end
   PlantillaAsientoAutomatico.find(id).validar_completa!
  end

  def qa_classify(id,attrs,actor)
   ClasificacionFinancieraCuenta.create!({cuenta_contable_id:id,vigente_desde:'2020-01-01',actor_id:actor.id,motivo:'QA'}.merge(attrs))
  end

  def qa_acct(g,code,origin,tip)
   ctrl=qa_insert(CuentaContable,grupo_cuenta_id:g,descripcion:"Control #{code}",codigo:"C#{code}",nivel:1,origen:origin,tipo:tip,is_control:true,estado:true)
   aux=qa_insert(CuentaContable,grupo_cuenta_id:g,descripcion:"Aux #{code}",codigo:code,nivel:2,origen:origin,tipo:tip,is_control:false,estado:true,cuenta_control_id:ctrl)
   [ctrl,aux]
  end

  def qa_month(period,month,action,actor)
   r=Contabilidad::TransicionMensualPeriodoFiscal.new(periodo_id:period,mes:month,accion:action,actor:actor,motivo:'QA piloto').ejecutar
   raise "MONTH #{month} #{action}: #{r.get_msgs.to_a.inspect}" unless r.status_valid
  end
end
