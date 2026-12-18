require 'test_helper'

# Opt-in: only run against an explicitly isolated QA database.
class PilotoContableIntegralTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'apertura, operación, conciliación, estados y cierres conservan el historial' do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    qa_assert_database!
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    begin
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
      qa_template('recibo_ingreso',[
       {lado:'credito',importe_key:'deposito',ambito:'aplicacion',selector_tipo:'cuenta_origen',selector_key:'cuenta_por_cobrar',omitir_si_cero:true},
       {lado:'credito',importe_key:'mora',ambito:'aplicacion',selector_tipo:'cuenta_fija',selector_key:'mora',cuenta_contable_id:bankacct,omitir_si_cero:true},
       {lado:'debito',importe_key:'monto_pago',ambito:'pago',selector_tipo:'cuenta_forma_pago',selector_key:'Efectivo',cuenta_contable_id:bankacct,omitir_si_cero:true}
      ])
      qa_template('pago_suplidor_cheque',[
       {lado:'debito',importe_key:'deposito',ambito:'aplicacion',selector_tipo:'cuenta_origen',selector_key:'cuenta_por_pagar',omitir_si_cero:true},
       {lado:'credito',importe_key:'monto_pago',ambito:'pago',selector_tipo:'cuenta_bancaria',selector_key:'banco_cheque',omitir_si_cero:false}
      ])
      cxc=a.documentos_auxiliares.find_by!(tipo:'cxc',divisa_id:local)
      cxp=a.documentos_auxiliares.find_by!(tipo:'cxp',divisa_id:local)
      recparams={tipo_factura_id:TipoFactura.find_by!(key:'recibo_ingreso').id,fecha_equivalente:'2026-01-12',cliente_id:cliente,total:40,bruto:40,mora:0,devuelta:0,balance_cliente:300,estado:true,metodos_de_pago:[{forma_pago:'Efectivo',monto:40}],detalle_recibos:[{cabecera_factura_id:cxc.cabecera_factura_id,deposito:40,mora:0,pago_total:false}]}
      r=RecibosIngreso.create_update_recibo(ActionController::Parameters.new(recparams),true)
      qa_check(r.status_valid,"local CxC receipt #{r.get_msgs.to_a.inspect}")
      qa_check(cxc.reload.saldo[:divisa]==60 && cxc.cabecera_factura.reload.balance.to_d==60,'local CxC partial balance')

      cxp=a.documentos_auxiliares.find_by!(tipo:'cxp',divisa_id:local)
      payparams={idempotency_key:SecureRandom.uuid,suplidor_id:suplidor,fecha_equivalente:'2026-01-14',metodos_de_pago:[{forma_pago:'Cheque',monto:30,cuenta_bancaria_id:bank}],pago_factura_detalles:[{cabecera_factura_id:cxp.cabecera_factura_id,deposito:30}]}
      svc=Contabilidad::PagoSuplidorConCheque.new(payparams)
      svc.crear
      r=svc.instance_variable_get(:@response)
      qa_check(r.status_valid,"local payment #{r.get_msgs.to_a.inspect}")
      qa_check(cxp.reload.saldo[:divisa]==90,'local CxP 90')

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

      efe=Contabilidad::ConfiguracionFlujoEfectivo.new
      politicas=PoliticaFlujoEfectivo::OPCIONES.except('base_ajuste_indirecto').map{|k,v|{politica:k,opcion:({'transferencias_propias'=>'excluir_del_flujo','efectivo_restringido'=>'incluir_con_efectivo','moneda_extranjera'=>'sin_saldos_en_moneda_extranjera','partidas_no_monetarias'=>'bloquear_si_falta_ajuste'}.fetch(k,'operacion'))}}
      catalogo=efe.send(:opciones_selectores_evento).select{|x|%w[RecibosIngreso PagoFactura].include?(x[:fuente])}
      reglas=catalogo.select{|x| %w[pago_suplidor_cheque medio_pago_efectivo].include?(x[:rol])}.map.with_index{|x,i| x.slice(:fuente,:evento,:rol,:plantilla_key,:plantilla_version).merge(selector_tipo:'evento',actividad:'operacion',rubro:"Cobros y pagos #{i}",orden:i+1)}
      begin
      efecfg=efe.publicar!(atributos:{vigente_desde:'2026-01-01',motivo:'Piloto QA',metodo:'directo',cuentas:[{cuenta_contable_id:bankacct,clasificacion:'efectivo',restringida:false}],politicas:politicas,reglas:reglas},actor:actor)
      rescue ActiveRecord::RecordInvalid => e
       puts "INVALID #{e.record.class} #{e.record.errors.full_messages.inspect} #{e.record.errors.details.inspect}"
       raise
      end
      report=Contabilidad::ReportesContables.new
      res=report.estado_flujo_efectivo(periodo_fiscal_id:period)
      qa_check(res[:preparado_para_estado_oficial],"EFE direct official: #{res[:bloqueos].inspect}")
      qa_check(res[:resumen][:saldo_final_mayor].to_d==10 && res[:resumen][:flujo_neto].to_d==10,'EFE cash 0 + 40 - 30 = 10')
      bsvc=Contabilidad::ConciliacionBancaria.new
      brec=bsvc.crear!(atributos:{cuenta_bancaria_id:bank,fecha_desde:'2026-01-01',fecha_hasta:'2026-01-31',saldo_inicial_extracto:'0',saldo_final_extracto:'10'},actor:actor)
      bid=brec[:id]
      lines=DetalleAsientoContable.where(cuenta_contable_auxiliar_id:bankacct).order(:id).to_a
      lines.each_with_index do |l,i|
       part=bsvc.agregar_partida!(conciliacion_id:bid,atributos:{fecha:l.cabeza_asiento_contable.fecha_equivalente.to_s,referencia:"QA#{i}",descripcion:'QA',monto:((l.valor_debito_decimal||0)-(l.valor_credito_decimal||0)).to_s},actor:actor)
       bsvc.emparejar!(conciliacion_id:bid,partida_id:part[:partida][:id],detalle_id:l.id,actor:actor)
      end
      closed=bsvc.cerrar!(id:bid,actor:actor)
      qa_check(closed[:estado]=='cerrada','bank reconciliation closed')


      CuentaContable.where(id:[control,*cuentas[0,2]]).update_all(origen:'D')
      qa_classify(control,{balance_categoria:'activo'},actor)
      qa_classify(control2,{balance_categoria:'pasivo'},actor)
      g3=qa_insert(GrupoCuenta,descripcion:"Patrimonio #{token}",grupo:3,origen:'test',tipo:'test',estado:true)
      g4=qa_insert(GrupoCuenta,descripcion:"Ingreso #{token}",grupo:4,origen:'test',tipo:'test',estado:true)
      ec,e=qa_acct(g3,"E#{token}",'C','R')
      bc,bridge=qa_acct(g3,"B#{token}",'C','R')
      ic,income=qa_acct(g4,"I#{token}",'C','N')
      oc,otherasset=qa_acct(grupo,"O#{token}",'D','R')
      [bankctrl,oc].each{|id|qa_classify(id,{balance_categoria:'activo'},actor)}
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
        evento=attrs[:tipo]=='venta' ? 'factura_venta_credito' : 'factura_compra'
        gl=ContabilizacionAutomatica.find_by!(origen_type:'CabeceraFactura',origen_id:factura.id,evento_key:evento)
          .cabeza_asiento_contable.detalles_asientos_contables
        qa_check(gl.sum(:valor_debito_decimal)==25 && gl.sum(:valor_credito_decimal)==25 && factura.balance.to_d==25,
          "#{attrs[:tipo]} GL y saldo 25")
      end
      ClasificacionPatrimonio.create!(cuenta_contable_id:e,user:actor,vigente_desde:'2020-01-01',categoria:'aporte',motivo:'QA')
      h=qa_insert(CabezaAsientoContable,usuario_creador_id:actor.id,periodo_fiscal_id:period,tipo:AsientoContable.manual,fecha_equivalente:'2026-01-20',estado:true,is_validated:true,codigo:"AC-#{token}",comentario:'QA devengo')
      qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:h,cuenta_contable_auxiliar_id:otherasset,cuenta_contable_control_id:oc,valor_debito_decimal:25)
      qa_insert(DetalleAsientoContable,cabeza_asiento_contable_id:h,cuenta_contable_auxiliar_id:income,cuenta_contable_control_id:ic,valor_credito_decimal:25)
      er=report.estado_resultados(periodo_fiscal_id:period)
      qa_check(er[:totales][:resultado_neto].to_d==25,'results 25')
      bg=report.balance_general(periodo_fiscal_id:period)
      qa_check(bg[:totales][:diferencia].to_d==0 && bg[:totales][:resultado_no_cerrado].to_d==25,'balance balances with accrued result')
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
      qa_month(period,1,'close_month',actor)
      qa_month(period,1,'reopen_month',actor)
      qa_month(period,1,'close_month',actor)
      (2..12).each do |m|
        qa_month(period,m,'open_month',actor)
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
      qa_check(report.estado_resultados(periodo_fiscal_id:period)[:totales][:resultado_neto].to_d==26,'closed income not duplicated')
      rev=annual.ejecutar(periodo_id:period,accion:'reopen_year',actor:actor,motivo:'QA piloto',request_key:'annual-reopen')
      qa_check(PeriodoFiscal.find(period).is_open && rev.estado=='reabierto','annual reopen by reversing')
      qa_check(CabezaAsientoContable.where(operacion_cierre_anual:'reverso_nominal').exists?,'annual reversal retained')
      qa_check(report.balance_general(periodo_fiscal_id:period)[:totales][:diferencia].to_d==0,'reopened balance remains balanced')

    ensure
      Thread.current[:current_user] = previous_user
      Thread.current[:has_contabilidad] = previous_accounting
    end
  end

  test 'compra local de contado mixta conserva WAC, GL y roles de efectivo' do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    qa_assert_database!
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    begin
      token=SecureRandom.hex(5)
      actor=User.find(qa_insert(User,uid:SecureRandom.uuid,provider:'email',email:"qa-#{token}@example.test",usuario:"qa-#{token}",nombre:'QA',apellido:'Test',sexo:'i',telefono:'0000000000',fecha_nacimiento:Date.new(1990,1,1),estado:true))
      today=Date.current
      p=qa_insert(PeriodoFiscal,fecha_inicio:today.beginning_of_year,fecha_cierre:today.end_of_year,estado:true,is_open:true)
      qa_insert(DetallePeriodoFiscal,Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }.merge('periodo_fiscal_id'=>p))
      g=qa_insert(GrupoCuenta,descripcion:'Activo QA',grupo:1,origen:'test',tipo:'test',estado:true)
      ic,ia=qa_account(g,"inventario#{token}",'D','R')
      cc,cash=qa_account(g,"efectivo#{token}",'D','R')
      tc,card=qa_account(g,"tarjeta#{token}",'D','R')
      pc,pa=qa_account(g,"pagar#{token}",'C','R')
      ta=qa_insert(TipoArticulo,descripcion:'QA',tipo:TipoArticuloType.venta_normal)
      a=Articulo.find(qa_insert(Articulo,tipo_articulo_id:ta,nombre:"Articulo QA #{token}",codigo:"A#{token}",estado:true,existencia:0,costo_principal:10,precio_principal:20,medida:'Unidad'))
      icfg=qa_insert(ConfiguracionEntidadCuenta,descripcion:'Inventario QA',entidad:'articulo',key:'inventario',cuenta_contable_id:ic,is_nacional:true)
      qa_insert(EntidadCuentaContable,origen_entidad_type:'Articulo',origen_entidad_id:a.id,key:'inventario',tipo_agrupacion_contable:'individual',cuenta_contable_id:ia,configuracion_entidad_cuenta_id:icfg,is_comun:false)
      local=qa_insert(Divisa,nombre:'Peso QA',simbolo:'RD$',code:'DOP',is_principal:true,estado:true)
      sup=qa_insert(Suplidor,nombre:"Suplidor #{token}",direccion:'QA',estado:true,divisa_id:local)
      compra=qa_insert(TipoFactura,key:'compra',descripcion:'Compra',referencia:'compra',serie:'N')
      qa_insert(ConfiguracionInventarioCosteo,singleton_key:'principal',revision:1,itbis_recuperable:'separar_credito_fiscal',cargos_indirectos:'registrar_como_gasto',devoluciones_compra:'revertir_costo_origen',devoluciones_venta:'revertir_costo_origen',compras_retroactivas:'bloquear_si_hay_movimientos_posteriores',inventario_negativo:'permitir_costo_provisional_cero',orden_regularizacion_faltantes:'mas_antiguo_primero',tratamiento_faltantes_cierre:'arrastrar_faltantes_abiertos',evento_salida_factura_adelantada:'al_facturar')
      plantillas=Contabilidad::PlantillasAsientosAutomaticos.new
      inv={orden:1,concepto:'Inventario',lado:'debito',selector_tipo:'entidad_configurada',selector_entidad:'articulo',selector_key:'inventario',configuracion_entidad_cuenta_id:icfg,importe_key:'valor_funcional',ambito:'detalle',omitir_si_cero:true}
      qa_make_template('factura_compra_contado',[inv,
       {orden:2,concepto:'Efectivo',lado:'credito',selector_tipo:'cuenta_forma_pago',selector_key:'Efectivo',cuenta_contable_id:cash,importe_key:'monto_pago',ambito:'pago',omitir_si_cero:true},
       {orden:3,concepto:'Tarjeta',lado:'credito',selector_tipo:'cuenta_forma_pago',selector_key:'Tarjeta',cuenta_contable_id:card,importe_key:'monto_pago',ambito:'pago',omitir_si_cero:true}])
      qa_make_template('factura_compra_contado_efectivo',[inv,
       {orden:2,concepto:'Efectivo',lado:'credito',selector_tipo:'cuenta_fija',selector_key:'efectivo',cuenta_contable_id:cash,importe_key:'total',ambito:'documento',omitir_si_cero:false}])
      Thread.current[:has_contabilidad]=true
      Thread.current[:current_user]={id:actor.id}.with_indifferent_access
      op=Inventario::Apertura.new
      snap={articulo_id:a.id,cantidad_base:'0',costo_unitario_funcional:'0',existencia_snapshot:'0',articulo_updated_at_snapshot:a.updated_at.iso8601(6)}
      ap=op.crear!(atributos:{fecha_corte:today.to_s,request_key:'opening',detalles:[snap]},actor:actor)
      op.aprobar!(apertura:ap,request_key:'opening-approve',actor:actor)
      f,d=qa_buy(compra,actor,local,sup,a,[['Efectivo',10],['Tarjeta',20]])
      qa_process(f,d)
      w=SaldoInventarioValorizado.find(a.id)
      qa_check(w.cantidad_base==3 && w.valor_funcional==30,'mixed WAC 3 x 10')
      post=ContabilizacionAutomatica.find_by!(origen_type:'CabeceraFactura',origen_id:f.id,evento_key:'factura_compra_contado',estado:'procesada')
      gl=CabezaAsientoContable.find(post.cabeza_asiento_contable_id).detalles_asientos_contables
      qa_check(gl.sum(:valor_debito)==30 && gl.sum(:valor_credito)==30,'mixed purchase GL balanced')
      qa_check(gl.find_by!(rol_contable:'medio_pago_efectivo').valor_credito==10 && gl.find_by!(rol_contable:'medio_pago_tarjeta').valor_credito==20,'mixed EFE roles 10/20')
      qa_check(FuenteAsientoInventarioCompra.where(cabecera_factura_id:f.id).sole.valor_wac_snapshot==30,'mixed WAC snapshot')
      f2,d2=qa_buy(compra,actor,local,sup,a,[['Efectivo',30]])
      qa_process(f2,d2)
      post2=ContabilizacionAutomatica.find_by!(origen_type:'CabeceraFactura',origen_id:f2.id,evento_key:'factura_compra_contado_efectivo',estado:'procesada')
      qa_check(DetalleAsientoContable.where(cabeza_asiento_contable_id:post2.cabeza_asiento_contable_id,rol_contable:'medio_pago_efectivo').sole.valor_credito==30,'legacy cash EFE role')
      qa_check(SaldoInventarioValorizado.find(a.id).cantidad_base==6 && SaldoInventarioValorizado.find(a.id).valor_funcional==60,'legacy cash WAC')
      f3,d3=qa_buy(compra,actor,local,sup,a,[['Efectivo',10],['Tarjeta',19]])
      begin
       CabeceraFactura.transaction(requires_new:true){qa_process(f3,d3)}
       raise 'accepted mismatched payments'
      rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError => e
       assert_match(/pagos/i, e.message)
      end


      f4,d4=qa_buy(compra,actor,local,sup,a,[['Transferencia',30]])
      begin
       CabeceraFactura.transaction(requires_new:true){qa_process(f4,d4)}
       raise 'accepted unmapped payment'
      rescue Contabilidad::AsientosAutomaticos::ReglaIncompletaError => e
       assert_match(/falta mapear/i, e.message)
      end
      qa_check(!FuenteAsientoInventarioCompra.exists?(cabecera_factura_id:f4.id),'unmapped payment rolls back source')
    ensure
      Thread.current[:current_user] = previous_user
      Thread.current[:has_contabilidad] = previous_accounting
    end
  end

  test 'pago local mixto conserva CxP históricas, importes y reversa' do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    qa_assert_database!
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    begin
      token = SecureRandom.hex(5)
      actor = User.find(qa_insert(User, uid: SecureRandom.uuid, provider: 'email', email: "qa-#{token}@example.test",
        usuario: "qa-#{token}", nombre: 'QA', apellido: 'Test', sexo: 'i', telefono: '0000000000', fecha_nacimiento: Date.new(1990, 1, 1), estado: true))
      fecha = Date.current
      periodo = qa_insert(PeriodoFiscal, fecha_inicio: fecha.beginning_of_year, fecha_cierre: fecha.end_of_year, estado: true, is_open: true)
      qa_insert(DetallePeriodoFiscal, Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }.merge('periodo_fiscal_id' => periodo))
      activo = qa_insert(GrupoCuenta, descripcion: 'Activo QA', grupo: 1, origen: 'test', tipo: 'test', estado: true)
      pasivo = qa_insert(GrupoCuenta, descripcion: 'Pasivo QA', grupo: 2, origen: 'test', tipo: 'test', estado: true)
      nominal = qa_insert(GrupoCuenta, descripcion: 'Gasto QA', grupo: 6, origen: 'test', tipo: 'test', estado: true)
      _, efectivo = qa_acct(activo, "EF#{token}", 'D', 'R')
      _, banco_cuenta = qa_acct(activo, "BA#{token}", 'D', 'R')
      _, gasto = qa_acct(nominal, "GA#{token}", 'D', 'N')
      control, primera = qa_acct(pasivo, "P1#{token}", 'C', 'R')
      segunda = qa_insert(CuentaContable, grupo_cuenta_id: pasivo, descripcion: 'Segunda CxP', codigo: "P2#{token}",
        nivel: 2, origen: 'C', tipo: 'R', is_control: false, estado: true, cuenta_control_id: control)
      local = qa_insert(Divisa, nombre: 'Peso QA', simbolo: 'RD$', code: 'DOP', is_principal: true, estado: true)
      suplidor = qa_insert(Suplidor, nombre: "Suplidor #{token}", direccion: 'QA', estado: true, divisa_id: local)
      banco = qa_insert(Banco, nombre: "Banco #{token}", estado: true)
      tipo_banco = qa_insert(TipoCuentaBancaria, descripcion: 'Corriente', estado: true)
      cuenta_banco = qa_insert(CuentaBancaria, banco_id: banco, tipo_cuenta_bancaria_id: tipo_banco, divisa_id: local,
        cuenta_contable_id: banco_cuenta, numero_cuenta: "QA#{token}", descripcion: 'Banco QA', estado: true)
      config = qa_insert(ConfiguracionEntidadCuenta, entidad: 'suplidor', key: 'pagar', descripcion: 'CxP',
        cuenta_contable_id: control, has_individual: true, has_comun: false)
      entidad = qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: config, origen_entidad_type: 'Suplidor',
        origen_entidad_id: suplidor, tipo_agrupacion_contable: 'individual', cuenta_contable_id: primera, key: 'pagar', is_comun: false)
      tipo_compra = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra', referencia: 'compra', serie: 'N')
      tipo_pago = qa_insert(TipoFactura, key: 'pago_factura', descripcion: 'Pago', referencia: 'pago', serie: 'N')
      qa_insert(SecuenciaFactura, tipo_factura_id: tipo_pago, secuencia: 0)
      tipo_articulo = qa_insert(TipoArticulo, descripcion: "Tipo #{token}", tipo: TipoArticuloType.servicio)
      articulo = qa_insert(Articulo, tipo_articulo_id: tipo_articulo, nombre: "Articulo #{token}", codigo: "A#{token}", estado: true, existencia: 0, costo_principal: 100, precio_principal: 100, medida: 'Unidad')
      qa_make_template('factura_compra', [
        { orden: 1, concepto: 'Compra', lado: 'debito', importe_key: 'base_bruta', ambito: 'detalle', selector_tipo: 'cuenta_fija', selector_key: 'compras', cuenta_contable_id: gasto, omitir_si_cero: false },
        { orden: 2, concepto: 'CxP', lado: 'credito', importe_key: 'total', ambito: 'documento', selector_tipo: 'entidad_configurada', selector_entidad: 'suplidor', selector_key: 'pagar', configuracion_entidad_cuenta_id: config, omitir_si_cero: false }
      ])
      qa_make_template('pago_suplidor_local_mixto', [
        { orden: 1, concepto: 'CxP', lado: 'debito', importe_key: 'deposito', ambito: 'aplicacion', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar', omitir_si_cero: true },
        { orden: 2, concepto: 'Efectivo', lado: 'credito', importe_key: 'monto_efectivo', ambito: 'documento', selector_tipo: 'cuenta_fija', cuenta_contable_id: efectivo, omitir_si_cero: false },
        { orden: 3, concepto: 'Banco', lado: 'credito', importe_key: 'monto_transferencia', ambito: 'documento', selector_tipo: 'cuenta_bancaria', selector_key: 'banco_pago_mixto', omitir_si_cero: false }
      ])
      Thread.current[:has_contabilidad] = true
      Thread.current[:current_user] = actor
      facturas = [primera, segunda].map do |cuenta|
        EntidadCuentaContable.find(entidad).update_columns(cuenta_contable_id: cuenta)
        f = CabeceraFactura.find(qa_insert(CabeceraFactura, tipo_factura_id: tipo_compra, user_id: actor.id, suplidor_id: suplidor,
          tipo: 'compra', condicion: 'Crédito', serie: 'N', estado: true, is_nota: false, is_adelantada: false, is_external: false,
          fecha_equivalente: FechaOperativa.en_zona(fecha), divisa_id: local, divisa_codigo_snapshot: 'DOP', tasa_aplicada: 1,
          tasa_fecha_aplicada: fecha, total_factura: 100, Bruto: 100, itbis: 0, descuento: 0, balance: 100))
        qa_insert(DetalleFactura, cabecera_factura_id: f.id, articulo_id: articulo, cantidad: 1, cantidad_en_unidades: 1,
          unidad: 'Unidad', costo: 100, precio: 100, total: 100, itbis: 0, descuento_valor: 0)
        CabeceraFactura.send(:contabilizar_compra_si_aplica!, f)
        f
      end
      params = { idempotency_key: SecureRandom.uuid, suplidor_id: suplidor, fecha_equivalente: fecha.to_s,
        metodos_de_pago: [{ forma_pago: 'Efectivo', monto: 30 }, { forma_pago: 'Transferencia', monto: 90, cuenta_bancaria_id: cuenta_banco }],
        pago_factura_detalles: facturas.zip([50, 70]).map { |f, m| { cabecera_factura_id: f.id, deposito: m } } }
      servicio = Contabilidad::PagoSuplidorLocalMixto
      assert servicio.new(params).crear.status_valid
      assert servicio.new(params).crear.status_valid
      pago = PagoFactura.find_by!(idempotency_key: params[:idempotency_key])
      assert_equal fecha, pago.fecha_equivalente.to_date
      assert_equal [50, 30], facturas.map { |f| f.reload.balance.to_d }
      gl = ContabilizacionAutomatica.find_by!(evento_key: 'pago_suplidor_local_mixto', origen_type: 'PagoFactura', origen_id: pago.id).cabeza_asiento_contable.detalles_asientos_contables
      assert_equal [primera, segunda].sort, gl.where(rol_contable: 'cuenta_por_pagar').pluck(:cuenta_contable_auxiliar_id).sort
      assert_equal 120, gl.sum(:valor_debito)
      assert_equal 120, gl.sum(:valor_credito)
      assert_equal 30, gl.find_by!(rol_contable: 'pago_mixto_efectivo').valor_credito
      assert_equal 90, gl.find_by!(rol_contable: 'pago_mixto_banco').valor_credito
      conflicto = params.deep_dup
      conflicto[:metodos_de_pago].first[:monto] = 31
      refute servicio.new(conflicto).crear.status_valid
      args = { pago_id: pago.id, fecha_efectiva: fecha.to_s, motivo: 'QA', request_key: SecureRandom.uuid, actor: actor }
      reversor = Contabilidad::ReversionPagoSuplidorLocalMixto.new
      reversa = reversor.revertir!(**args)
      assert_equal reversa.id, reversor.revertir!(**args).id
      opciones = Contabilidad::ConfiguracionFlujoEfectivo.new.send(:opciones_selectores_evento)
      assert opciones.any? { |o| o[:fuente] == 'ReversionPagoContable' && o[:evento] == 'pago_suplidor_local_mixto_reversa' && o[:rol] == 'pago_mixto_banco' && o[:plantilla_key] == 'pago_suplidor_local_mixto' && o[:plantilla_version] == 1 }
      assert_equal [100, 100], facturas.map { |f| f.reload.balance.to_d }
      refute pago.reload.estado?
      assert_equal 1, ReversionPagoContable.where(pago_factura_id: pago.id).count
    ensure
      Thread.current[:current_user] = previous_user
      Thread.current[:has_contabilidad] = previous_accounting
    end
  end

  test 'nota de compra local devuelve y revierte inventario y CxP históricos' do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    qa_assert_database!
    previous_user = Thread.current[:current_user]
    previous_accounting = Thread.current[:has_contabilidad]
    begin
      token = SecureRandom.hex(5)
      actor = User.find(qa_insert(User, uid: SecureRandom.uuid, provider: 'email', email: "qa-#{token}@example.test",
        usuario: "qa-#{token}", nombre: 'QA', apellido: 'Test', sexo: 'i', telefono: '0000000000',
        fecha_nacimiento: Date.new(1990, 1, 1), estado: true))
      today = Date.current
      period = qa_insert(PeriodoFiscal, fecha_inicio: today.beginning_of_year, fecha_cierre: today.end_of_year, estado: true, is_open: true)
      qa_insert(DetallePeriodoFiscal, Contabilidad::TransicionMensualPeriodoFiscal::MESES.index_with { true }.merge('periodo_fiscal_id' => period))
      asset = qa_insert(GrupoCuenta, descripcion: 'Activo QA', grupo: 1, origen: 'D', tipo: 'R', estado: true)
      liability = qa_insert(GrupoCuenta, descripcion: 'Pasivo QA', grupo: 2, origen: 'C', tipo: 'R', estado: true)
      invctrl, inv = qa_acct(asset, "INV#{token}", 'D', 'R')
      payctrl, pay = qa_acct(liability, "CXP#{token}", 'C', 'R')
      type = qa_insert(TipoArticulo, descripcion: "Tipo #{token}", tipo: TipoArticuloType.venta_normal)
      article = qa_insert(Articulo, tipo_articulo_id: type, nombre: "Artículo #{token}", codigo: "A#{token}",
        estado: true, existencia: 0, costo_principal: 10, precio_principal: 20, medida: 'Unidad')
      local = qa_insert(Divisa, nombre: 'Peso QA', simbolo: 'RD$', code: 'DOP', is_principal: true, estado: true)
      supplier = qa_insert(Suplidor, nombre: "Suplidor #{token}", direccion: 'QA', estado: true, divisa_id: local)
      invcfg = qa_insert(ConfiguracionEntidadCuenta, descripcion: 'Inventario', entidad: 'articulo', key: 'inventario',
        cuenta_contable_id: invctrl, is_nacional: true)
      paycfg = qa_insert(ConfiguracionEntidadCuenta, descripcion: 'CxP', entidad: 'suplidor', key: 'pagar',
        cuenta_contable_id: payctrl, is_nacional: true)
      [[invcfg, 'Articulo', article, 'inventario', inv], [paycfg, 'Suplidor', supplier, 'pagar', pay]].each do |cfg, klass, id, key, account|
        qa_insert(EntidadCuentaContable, configuracion_entidad_cuenta_id: cfg, origen_entidad_type: klass,
          origen_entidad_id: id, key: key, tipo_agrupacion_contable: 'individual', cuenta_contable_id: account, is_comun: false)
      end
      qa_insert(ConfiguracionInventarioCosteo, singleton_key: 'principal', revision: 1, itbis_recuperable: 'separar_credito_fiscal',
        cargos_indirectos: 'registrar_como_gasto', devoluciones_compra: 'revertir_costo_origen',
        devoluciones_venta: 'revertir_costo_origen', compras_retroactivas: 'bloquear_si_hay_movimientos_posteriores',
        inventario_negativo: 'bloquear', orden_regularizacion_faltantes: 'mas_antiguo_primero',
        tratamiento_faltantes_cierre: 'arrastrar_faltantes_abiertos', evento_salida_factura_adelantada: 'al_facturar')
      qa_make_template('factura_compra', [
        { orden: 1, concepto: 'Inventario', lado: 'debito', selector_tipo: 'entidad_configurada', selector_entidad: 'articulo',
          selector_key: 'inventario', configuracion_entidad_cuenta_id: invcfg, importe_key: 'valor_funcional', ambito: 'detalle', omitir_si_cero: true },
        { orden: 2, concepto: 'CxP', lado: 'credito', selector_tipo: 'entidad_configurada', selector_entidad: 'suplidor',
          selector_key: 'pagar', configuracion_entidad_cuenta_id: paycfg, importe_key: 'total', ambito: 'documento', omitir_si_cero: false }
      ])
      qa_make_template('nota_credito_compra_local', [
        { orden: 1, concepto: 'CxP', lado: 'debito', selector_tipo: 'cuenta_origen', selector_key: 'cuenta_por_pagar',
          importe_key: 'total', ambito: 'documento', omitir_si_cero: false },
        { orden: 2, concepto: 'Inventario', lado: 'credito', selector_tipo: 'cuenta_origen', selector_key: 'inventario',
          importe_key: 'wac_devolucion_compra', ambito: 'detalle', omitir_si_cero: false }
      ])
      Thread.current[:has_contabilidad] = true
      Thread.current[:current_user] = { id: actor.id }.with_indifferent_access
      apertura = Inventario::Apertura.new
      snap = { articulo_id: article, cantidad_base: '0', costo_unitario_funcional: '0', existencia_snapshot: '0',
        articulo_updated_at_snapshot: Articulo.find(article).updated_at.iso8601(6) }
      batch = apertura.crear!(atributos: { fecha_corte: today.to_s, request_key: 'qa-open', detalles: [snap] }, actor: actor)
      apertura.aprobar!(apertura: batch, request_key: 'qa-open-approve', actor: actor)
      tipo = qa_insert(TipoFactura, key: 'compra', descripcion: 'Compra', referencia: 'compra', serie: 'N')
      qa_insert(SecuenciaFactura, tipo_factura_id: tipo, secuencia: 0)
      payload = ActionController::Parameters.new(tipo: 'compra', FACTURA_DE: tipo, tipo_factura_id: tipo, suplidor_id: supplier,
        numero_comprobante: "QA-#{token}", idempotency_key: SecureRandom.uuid, condicion: 'Crédito', fecha_equivalente: today.to_s,
        serie: 'normal', divisa_id: local, total_factura: 100, Bruto: 100, itbis: 0, descuento: 0, balance: 100,
        detalle_facturas: [{ articulo_id: article, codigo: "A#{token}", unidad: 'Unidad', cantidad: 10, cantidad_en_unidades: 10,
          total: 100, precio: 10, costo: 10, itbis: 0, descuento_valor: 0 }])
      result = CabeceraFactura.create_factura(payload, true)
      qa_check(result.status_valid, "compra: #{result.get_msgs.to_a.inspect}")
      invoice = CabeceraFactura.find(result.get_data[:id] || result.get_data['id'])
      line = invoice.detalle_facturas.sole
      params = { idempotency_key: SecureRandom.uuid, cabecera_factura_id: invoice.id, suplidor_id: supplier,
        numero_documento: "NC-#{token}", tipo_documento: 'regular', fecha_documento: today.to_s, fecha_equivalente: today.to_s,
        importe_divisa: '20', detalles: [{ detalle_factura_id: line.id, naturaleza: 'devolucion_fisica',
          cantidad_documento: '2', importe_base: '20', importe_descuento: '0', importe_itbis: '0', importe_otros: '0' }] }
      capture = -> { Contabilidad::RegistrarNotaCreditoCompra.call(params: ActionController::Parameters.new(params), actor: actor) }
      note = capture.call
      assert_equal note.id, capture.call.id
      assert_equal 100, invoice.reload.balance.to_d
      writer = Contabilidad::NotaCreditoCompraLocal.new
      entry = writer.procesar!(nota: note, actor: actor)
      assert_equal entry.id, writer.procesar!(nota: note, actor: actor).id
      balance = SaldoInventarioValorizado.find(article)
      assert_equal [8, 80, 8, 80], [balance.cantidad_base, balance.valor_funcional, Articulo.find(article).existencia.to_d, invoice.reload.balance.to_d]
      gl = entry.detalles_asientos_contables
      assert_equal [20, 20, pay], [gl.sum(:valor_debito_decimal), gl.sum(:valor_credito_decimal),
        gl.find_by!(rol_contable: 'cuenta_por_pagar').cuenta_contable_auxiliar_id]
      args = { fecha_efectiva: today.to_s, request_key: SecureRandom.uuid, motivo: 'QA' }
      reversal = writer.revertir!(nota_id: note.id, params: args, actor: actor)
      assert_equal reversal.id, writer.revertir!(nota_id: note.id, params: args, actor: actor).id
      assert_equal [10, 100, 10, 100], [balance.reload.cantidad_base, balance.valor_funcional, Articulo.find(article).existencia.to_d, invoice.reload.balance.to_d]
      glr = reversal.cabeza_asiento_reverso.detalles_asientos_contables
      assert_equal [20, 20], [glr.sum(:valor_debito_decimal), glr.sum(:valor_credito_decimal)]
    ensure
      Thread.current[:current_user] = previous_user
      Thread.current[:has_contabilidad] = previous_accounting
    end
  end

  private

  def qa_process(f,d)
   CabeceraFactura.transaction do
    r=d.procesos_detalle({},f,origen_factura:f,idempotency_key:"test-#{f.id}")
    raise "detail failed #{r.get_msgs.to_a.inspect}" unless r.status_valid
    f.reload
    CabeceraFactura.send(:contabilizar_compra_si_aplica!,f)
   end
  end

  def qa_buy(compra,actor,local,sup,a,payments)
   f=CabeceraFactura.find(qa_insert(CabeceraFactura,tipo_factura_id:compra,user_id:actor.id,suplidor_id:sup,tipo:'compra',condicion:'Contado',serie:'N',estado:true,is_nota:false,is_adelantada:false,is_external:false,fecha_equivalente:Date.current,divisa_id:local,divisa_codigo_snapshot:'DOP',tasa_aplicada:1,tasa_fecha_aplicada:Date.current,total_factura:30,Bruto:30,itbis:0,descuento:0,balance:0))
   d=DetalleFactura.find(qa_insert(DetalleFactura,cabecera_factura_id:f.id,articulo_id:a.id,cantidad:3,cantidad_en_unidades:3,unidad:'Unidad',costo:10,precio:10,total:30,itbis:0,descuento_valor:0))
   payments.each{|form,m|f.metodos_de_pago.create!(forma_pago:form,monto:m)}
   [f,d]
  end

  def qa_make_template(key,lines)
   pl=PlantillaAsientoAutomatico.create!(key:key,nombre:key,version:1,vigente_desde:Date.current.beginning_of_year,estado:false)
   svc=Contabilidad::PlantillasAsientosAutomaticos.new
   svc.actualizar!(plantilla:pl,atributos:{},lineas:lines)
   svc.publicar!(plantilla:pl)
   pl
  end

  def qa_account(g,k,orig,tip)
   ctrl=qa_insert(CuentaContable,grupo_cuenta_id:g,descripcion:"Control #{k}",codigo:"C#{k}",nivel:1,origen:orig,tipo:tip,is_control:true,estado:true)
   aux=qa_insert(CuentaContable,grupo_cuenta_id:g,descripcion:"Aux #{k}",codigo:"A#{k}",nivel:2,origen:orig,tipo:tip,is_control:false,estado:true,cuenta_control_id:ctrl)
   [ctrl,aux]
  end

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
