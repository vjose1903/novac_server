require 'bigdecimal'
require 'digest'
require 'json'

module Contabilidad
  class RevaluacionAuxiliaresFx
    class Error < StandardError; end
    LOCK = 'revaluacion-auxiliares-fx'.freeze

    def self.habilitada?
      ENV.fetch('NOVAC_REVALUACION_AUXILIARES_FX_HABILITADA', 'false') == 'true'
    end

    def self.verificar_reversa_pendiente!(tipo, factura_id, fecha)
      linea = LineaRevaluacionAuxiliarFx.joins(:revaluacion_auxiliar_fx)
        .where(tipo: tipo, cabecera_factura_id: factura_id, revaluaciones_auxiliares_fx: { reversa_de_id: nil })
        .where('revaluaciones_auxiliares_fx.fecha <= ?', fecha)
        .where('lineas_revaluacion_auxiliares_fx.diferencia <> 0').to_a.find do |l|
          r = l.revaluacion_auxiliar_fx
          r.configuracion_revaluacion_auxiliar_fx.politica_reversa == 'primer_dia_siguiente' &&
            !r.reversa && r.fecha.next_day <= fecha.to_date
        end
      raise Error, 'Registre primero la reversa de la revaluación FX de esta factura.' if linea
    end

    def self.validar_partida!(partida, tipo)
      l = partida.linea_revaluacion_auxiliar_fx
      r = l&.revaluacion_auxiliar_fx
      inversa = partida.evento == 'reversa_revaluacion'
      diferencia = l&.diferencia.to_d
      lado = if tipo == 'cxc'
        diferencia.positive? ? 'debito' : 'credito'
      else
        diferencia.positive? ? 'credito' : 'debito'
      end
      d = partida.detalle_asiento_contable
      entidad = tipo == 'cxc' ? ['Cliente', partida.cliente_id] : ['Suplidor', partida.suplidor_id]
      valor = lado == 'debito' ? d&.valor_debito.to_d : d&.valor_credito.to_d
      contrario = lado == 'debito' ? d&.valor_credito.to_d : d&.valor_debito.to_d
      posting = d && ContabilizacionAutomatica.find_by(cabeza_asiento_contable_id: d.cabeza_asiento_contable_id,
        origen_type: 'RevaluacionAuxiliarFx', origen_id: r&.id, estado: 'procesada')
      valido = l && r && l.tipo == tipo && l.cabecera_factura_id == partida.cabecera_factura_id &&
        [l.entidad_type, l.entidad_id] == entidad && l.divisa_id == partida.divisa_id &&
        l.tasa_cambio_id == partida.tasa_cambio_id && l.fecha_tasa == partida.fecha_tasa &&
        l.tasa == partida.tasa_aplicada && partida.importe_divisa.zero? &&
        diferencia.abs == partida.importe_funcional && partida.lado == lado &&
        partida.fecha_operacion == r.fecha && partida.fuente_tasa == (inversa ? 'reversa' : r.configuracion_revaluacion_auxiliar_fx.fuente_tasa) &&
        inversa == r.reversa_de_id.present? && d && d.cuenta_contable_auxiliar_id == l.cuenta_contable_id &&
        d.origen_type == 'RevaluacionAuxiliarFx' && d.origen_id == r.id &&
        d.origen_detalle_type == 'LineaRevaluacionAuxiliarFx' && d.origen_detalle_id == l.id &&
        d.tercero_type == entidad[0] && d.tercero_id == entidad[1] &&
        d.rol_contable == (tipo == 'cxc' ? 'cuenta_por_cobrar' : 'cuenta_por_pagar_fx') &&
        valor == diferencia.abs && contrario.zero? && d.cabeza_asiento_contable&.estado? &&
        d.cabeza_asiento_contable&.is_validated? && posting&.procesada_historicamente?
      if inversa && r
        original = r.reversa_de&.lineas&.find_by(tipo: tipo, cabecera_factura_id: partida.cabecera_factura_id)
        valido &&= original && original.diferencia == -diferencia && original.cuenta_contable_id == l.cuenta_contable_id &&
          original.saldo_funcional_antes == l.saldo_funcional_despues && original.saldo_funcional_despues == l.saldo_funcional_antes
      end
      raise Error, 'La partida no coincide con la evidencia y asiento de revaluación.' unless valido
    end

    def configurar!(atributos:, actor:)
      raise Error, 'Se requiere un usuario.' unless actor
      ConfiguracionRevaluacionAuxiliarFx.transaction do
        AdvisoryLock.acquire!(LOCK)
        fecha = fecha!(atributos[:vigente_desde])
        anterior = ConfiguracionRevaluacionAuxiliarFx.order(:version).last
        raise Error, 'La vigencia debe iniciar el primer día de un mes y ser posterior a la versión anterior.' unless
          fecha.day == 1 && (!anterior || fecha > anterior.vigente_desde)
        ConfiguracionRevaluacionAuxiliarFx.create!(atributos.merge(vigente_desde: fecha, version: (anterior&.version || 0) + 1, actor: actor))
      end
    end

    def previsualizar(fecha_corte:, tasas: [])
      fecha = corte!(fecha_corte)
      config = ConfiguracionRevaluacionAuxiliarFx.vigente(fecha)
      errores = []
      return { fecha_corte: fecha, configuracion_id: nil, filas: [], errores: ['No hay configuración vigente.'],
        divisas_pendientes: [], conciliacion: [], habilitada: self.class.habilitada?,
        puede_contabilizar_con_tasas: false } unless config

      funcional = Divisa.where(estado: true, is_principal: true).to_a
      raise Error, 'Debe existir una sola moneda funcional activa.' unless funcional.one?
      tasas = Array(tasas).map { |t| t.to_h.with_indifferent_access }
      raise Error, 'No repita tasas por divisa.' unless tasas.map { |t| t[:divisa_id].to_s }.uniq.size == tasas.size
      filas, pendientes, errores_tasas, cuentas = [], [], [], Hash.new { |h, k| h[k] = 0.to_d }
      %w[cxc cxp].each do |tipo|
        clase = tipo == 'cxc' ? PartidaCuentaCobrarDivisa : PartidaCuentaPagarDivisa
        ids = clase.where('fecha_operacion <= ?', fecha).distinct.pluck(:cabecera_factura_id)
        # Las facturas extranjeras sin partida impiden declarar el auxiliar conciliado.
        tipo_factura = tipo == 'cxc' ? 'venta' : 'compra'
        faltantes = CabeceraFactura.joins(:divisa).where(tipo: tipo_factura, estado: true, is_nota: [false, nil],
          condicion: 'Crédito', divisas: { is_principal: false }).where('fecha_equivalente <= ?', fecha.end_of_day)
          .where.not(id: ids).pluck(:id)
        errores << "#{tipo}: documentos FX sin partida inicial: #{faltantes.join(', ')}." if faltantes.any?
        ids.sort.each do |id|
          movimientos = clase.where(cabecera_factura_id: id).where('fecha_operacion <= ?', fecha).order(:fecha_operacion, :id).to_a
          iniciales = movimientos.select { |m| %w[factura apertura].include?(m.evento) }
          unless iniciales.one? && iniciales.first.origen_inicial_coincide?
            errores << "#{tipo} ##{id}: partida inicial no verificable."
            next
          end
          inicial = iniciales.first
          detalle = inicial.detalle_asiento_contable || inicial.apertura_auxiliar_documento&.apertura_contable_linea&.detalle_asiento_contable
          unless detalle && detalle.cabeza_asiento_contable&.estado? && detalle.cabeza_asiento_contable&.is_validated?
            errores << "#{tipo} ##{id}: falta la cuenta histórica del mayor."
            next
          end
          cuenta_id = detalle.cuenta_contable_auxiliar_id
          if movimientos.any? { |m| m.divisa_id != inicial.divisa_id || (tipo == 'cxc' ? m.cliente_id != inicial.cliente_id : m.suplidor_id != inicial.suplidor_id) }
            errores << "#{tipo} ##{id}: movimientos con identidad o moneda distintas."
            next
          end
          divisa = inicial.divisa_id
          saldo = movimientos.each_with_object([0.to_d, 0.to_d]) do |m, s|
            signo = m.lado == (tipo == 'cxc' ? 'debito' : 'credito') ? 1 : -1
            s[0] += signo * m.importe_divisa
            s[1] += signo * m.importe_funcional
          end
          cuentas[[tipo, cuenta_id]] += saldo[1]
          next if saldo.all?(&:zero?)
          unless saldo.all?(&:positive?)
            errores << "#{tipo} ##{id}: saldo original y funcional incompatibles."
            next
          end
          begin
            tasa = tasa!(config, divisa, fecha, tasas.find { |t| t[:divisa_id].to_s == divisa.to_s })
            despues = (saldo[0] * tasa[:valor]).round(6, BigDecimal::ROUND_HALF_UP)
            entidad_id = tipo == 'cxc' ? inicial.cliente_id : inicial.suplidor_id
            filas << { tipo: tipo, cabecera_factura_id: id, entidad_type: tipo == 'cxc' ? 'Cliente' : 'Suplidor',
              entidad_id: entidad_id, divisa_id: divisa, cuenta_contable_id: detalle.cuenta_contable_auxiliar_id,
              saldo_divisa: saldo[0], saldo_funcional_antes: saldo[1], saldo_funcional_despues: despues,
              diferencia: despues - saldo[1], tasa: tasa[:valor], tasa_cambio_id: tasa[:id], fecha_tasa: fecha,
              motivo_tasa: tasa[:motivo] }
          rescue Error => error
            pendientes << divisa unless pendientes.include?(divisa)
            errores_tasas << "#{tipo} ##{id}: #{error.message}"
          end
        end
      end
      conciliacion = conciliar!(cuentas, fecha, errores)
      { fecha_corte: fecha, configuracion_id: config.id, fuente_tasa: config.fuente_tasa,
        divisa_funcional_id: funcional.first.id, divisas_pendientes: pendientes, filas: filas,
        errores: (errores + errores_tasas).uniq, conciliacion: conciliacion, habilitada: self.class.habilitada?,
        puede_contabilizar_con_tasas: self.class.habilitada? && errores.empty? &&
          (errores_tasas.empty? || config.fuente_tasa == 'captura_manual') }
    end

    def crear!(fecha_corte:, tasas:, request_key:, actor:)
      exigir_habilitada!
      raise Error, 'Se requiere un usuario.' unless actor
      fecha = corte!(fecha_corte)
      clave = clave!(request_key)
      huella = huella([fecha, tasas])
      RevaluacionAuxiliarFx.transaction do
        bloquear!
        existente = RevaluacionAuxiliarFx.find_by(request_key: clave)
        if existente
          raise Error, 'La clave ya se usó con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        activa = RevaluacionAuxiliarFx.where(fecha: fecha, reversa_de_id: nil).order(:id).last
        raise Error, 'Ya existe una revaluación activa para este corte.' if activa && !activa.reversa
        bloquear_documentos!(fecha)
        periodo = PeriodoFiscal.with_open_period_for!(fecha)
        vista = previsualizar(fecha_corte: fecha, tasas: tasas)
        raise Error, vista[:errores].join(' ') if vista[:errores].any?
        # Un asiento retroactivo invalidaría liquidaciones o revaluaciones ya registradas.
        [PartidaCuentaCobrarDivisa, PartidaCuentaPagarDivisa].each do |clase|
          raise Error, 'Existen movimientos posteriores al corte; reviértalos antes de revaluar.' if
            clase.where(cabecera_factura_id: vista[:filas].map { |f| f[:cabecera_factura_id] }).where('fecha_operacion > ?', fecha).exists?
        end
        r = RevaluacionAuxiliarFx.create!(configuracion_revaluacion_auxiliar_fx_id: vista[:configuracion_id],
          periodo_fiscal: periodo, divisa_funcional_id: vista[:divisa_funcional_id], actor: actor, fecha: fecha,
          request_key: clave, request_fingerprint: huella, snapshot: json(vista))
        vista[:filas].each do |fila|
          l = r.lineas.create!(fila.except(:entidad_type, :entidad_id).merge(entidad_type: fila[:entidad_type], entidad_id: fila[:entidad_id]))
          contabilizar!(r, l, actor) unless l.diferencia.zero?
        end
        r
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    def revertir!(id:, fecha:, request_key:, motivo:, actor:)
      exigir_habilitada!
      raise Error, 'Se requiere usuario y motivo.' unless actor && motivo.to_s.strip.present?
      fecha = fecha!(fecha)
      clave = clave!(request_key)
      huella = huella([id, fecha, motivo.to_s.strip])
      RevaluacionAuxiliarFx.transaction do
        bloquear!
        original = RevaluacionAuxiliarFx.lock.find(id)
        existente = RevaluacionAuxiliarFx.find_by(request_key: clave)
        if existente
          raise Error, 'La clave ya se usó con otros datos.' unless existente.request_fingerprint == huella && existente.reversa_de_id == original.id
          next existente
        end
        raise Error, 'Solo se revierte una revaluación original una vez.' if original.reversa_de_id || original.reversa
        politica = original.configuracion_revaluacion_auxiliar_fx.politica_reversa
        raise Error, 'La reversa debe ser posterior al corte.' unless fecha > original.fecha
        if politica == 'primer_dia_siguiente' && fecha != original.fecha.next_day
          raise Error, 'La reversa debe registrarse el primer día del mes siguiente.'
        end
        ids = original.lineas.pluck(:cabecera_factura_id)
        ids_cxc = original.lineas.where(tipo: 'cxc').distinct.order(:cabecera_factura_id).pluck(:cabecera_factura_id)
        ids_cxc.each { |id| AdvisoryLock.acquire!("cxc-fx-cobro:factura:#{id}") }
        raise Error, 'Hay notas electrónicas FX pendientes sobre estos auxiliares.' if ReservaNotaCreditoVentaFx.para_facturas?(ids_cxc)
        [PartidaCuentaCobrarDivisa, PartidaCuentaPagarDivisa].each do |clase|
          raise Error, 'Hay liquidaciones u otros movimientos posteriores: no se puede revertir sin corregirlos primero.' if
            clase.where(cabecera_factura_id: ids)
              .where('fecha_operacion > ? OR (fecha_operacion = ? AND created_at > ?)', original.fecha, original.fecha, original.created_at)
              .where('linea_revaluacion_auxiliar_fx_id IS NULL OR linea_revaluacion_auxiliar_fx_id NOT IN (?)', original.lineas.select(:id)).exists?
        end
        periodo = PeriodoFiscal.with_open_period_for!(fecha)
        r = RevaluacionAuxiliarFx.create!(configuracion_revaluacion_auxiliar_fx: original.configuracion_revaluacion_auxiliar_fx,
          periodo_fiscal: periodo, divisa_funcional_id: original.divisa_funcional_id, actor: actor, fecha: fecha,
          reversa_de: original, request_key: clave, request_fingerprint: huella, motivo: motivo, snapshot: { original_id: original.id })
        original.lineas.order(:id).each do |l|
          nueva = r.lineas.create!(l.attributes.symbolize_keys.slice(:tipo, :cabecera_factura_id, :divisa_id, :tasa_cambio_id,
            :cuenta_contable_id, :entidad_type, :entidad_id, :saldo_divisa, :tasa, :fecha_tasa, :motivo_tasa).merge(
              saldo_funcional_antes: l.saldo_funcional_despues, saldo_funcional_despues: l.saldo_funcional_antes, diferencia: -l.diferencia))
          contabilizar!(r, nueva, actor) unless nueva.diferencia.zero?
        end
        r
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    end

    def verificar_cierre!(fecha:)
      config = ConfiguracionRevaluacionAuxiliarFx.vigente(fecha)
      fecha = fecha.to_date
      exposicion = [PartidaCuentaCobrarDivisa, PartidaCuentaPagarDivisa].any? do |clase|
        clase.where('fecha_operacion <= ?', fecha).group(:cabecera_factura_id, :lado)
          .pluck(:cabecera_factura_id, :lado, Arel.sql('SUM(importe_divisa)'), Arel.sql('SUM(importe_funcional)'))
          .group_by(&:first).any? do |_id, filas|
            [2, 3].any? { |i| filas.sum { |f| (f[1] == 'debito' ? 1 : -1) * f[i] } != 0 }
          end
      end
      return unless exposicion
      raise Error, 'Hay exposición FX y la revaluación de auxiliares no está habilitada.' unless self.class.habilitada?
      raise Error, 'Configure la revaluación de auxiliares FX antes de cerrar.' unless config
      anterior = RevaluacionAuxiliarFx.where(reversa_de_id: nil, fecha: fecha.prev_month.end_of_month).first
      if anterior && anterior.configuracion_revaluacion_auxiliar_fx.politica_reversa == 'primer_dia_siguiente' && !anterior.reversa
        raise Error, 'Falta la reversa programada de la revaluación FX del mes anterior.'
      end
      registro = RevaluacionAuxiliarFx.where(fecha: fecha, reversa_de_id: nil).order(:id).last
      raise Error, 'Registre y concilie la revaluación de auxiliares FX antes de cerrar el mes.' unless registro
      raise Error, 'La revaluación del corte fue revertida; registre una nueva.' if registro.reversa && registro.reversa.fecha == fecha
      vista = previsualizar(fecha_corte: fecha, tasas: tasas_snapshot(registro))
      actuales = vista[:filas].map { |f| [f[:tipo], f[:cabecera_factura_id], f[:saldo_divisa], f[:saldo_funcional_antes], f[:tasa]] }.sort
      historicas = registro.lineas.map { |l| [l.tipo, l.cabecera_factura_id, l.saldo_divisa, l.saldo_funcional_despues, l.tasa] }.sort
      raise Error, 'Cambió el saldo de auxiliares FX después de revaluar; revise y corrija la revaluación.' if
        vista[:errores].any? || actuales != historicas
    end

    private

    def bloquear!
      AdvisoryLock.acquire!(LOCK)
      AdvisoryLock.acquire!('divisa-moneda-funcional')
      AdvisoryLock.acquire!('cxp-fx-transactions')
    end

    def bloquear_documentos!(fecha)
      ids_cxc = PartidaCuentaCobrarDivisa.where('fecha_operacion <= ?', fecha).distinct.order(:cabecera_factura_id).pluck(:cabecera_factura_id)
      ids_cxc.each { |id| AdvisoryLock.acquire!("cxc-fx-cobro:factura:#{id}") }
      raise Error, 'Hay notas electrónicas FX pendientes sobre estos auxiliares.' if ReservaNotaCreditoVentaFx.para_facturas?(ids_cxc)
      ids_cxp = PartidaCuentaPagarDivisa.where('fecha_operacion <= ?', fecha).distinct.order(:cabecera_factura_id).pluck(:cabecera_factura_id)
      ids_cxp.each { |id| AdvisoryLock.acquire!("cxp-fx-factura:#{id}") }
      CabeceraFactura.where(id: (ids_cxc + ids_cxp).uniq).order(:id).lock.load
    end

    def exigir_habilitada!
      raise Error, 'La revaluación de auxiliares FX no está habilitada.' unless self.class.habilitada?
    end

    def fecha!(v)
      Date.iso8601(v.to_s)
    rescue Date::Error, ArgumentError
      raise Error, 'La fecha debe tener formato AAAA-MM-DD.'
    end

    def corte!(v)
      fecha = fecha!(v)
      raise Error, 'El corte debe ser el último día del mes.' unless fecha == fecha.end_of_month
      fecha
    end

    def clave!(v)
      clave = v.to_s.strip
      raise Error, 'Indique una clave de solicitud válida.' unless clave.present? && clave.size <= 160
      clave
    end

    def huella(v)
      Digest::SHA256.hexdigest(JSON.generate(json(v)))
    end

    def json(v)
      Contabilidad::AsientosAutomaticos::IdentidadEvento.canonicalizar(v)
    end

    def tasa!(config, divisa_id, fecha, entrada)
      if config.fuente_tasa == 'tasa_cambio_por_fecha'
        raise Error, 'No envíe tasa manual para esta política.' if entrada && entrada[:tasa].present?
        tasas = TasaCambio.where(divisa_id: divisa_id, fecha_equivalente: fecha).order(:id).limit(2).to_a
        raise Error, 'Debe existir una sola tasa de cambio para el corte.' unless tasas.one?
        raise Error, 'La tasa indicada no coincide con el corte.' if entrada && entrada[:tasa_cambio_id].present? && entrada[:tasa_cambio_id].to_s != tasas.first.id.to_s
        valor, id, motivo = tasas.first.valor.to_d, tasas.first.id, nil
      else
        raise Error, 'Indique tasa manual, fecha del corte y motivo.' unless entrada && entrada[:tasa_cambio_id].blank? &&
          entrada[:fecha_tasa].to_s == fecha.iso8601 && entrada[:motivo].present?
        valor = BigDecimal(entrada[:tasa].to_s)
        id, motivo = nil, entrada[:motivo].to_s.strip
      end
      raise Error, 'La tasa debe ser positiva y tener hasta diez decimales.' unless valor.finite? && valor.positive? && valor == valor.round(10)
      { valor: valor, id: id, motivo: motivo }
    rescue ArgumentError, TypeError
      raise Error, 'La tasa de cambio no es válida.'
    end

    def tasas_snapshot(registro)
      registro.lineas.to_a.uniq(&:divisa_id).map do |l|
        { divisa_id: l.divisa_id, tasa_cambio_id: l.tasa_cambio_id, tasa: l.tasa_cambio_id ? nil : l.tasa.to_s('F'),
          fecha_tasa: l.fecha_tasa.iso8601, motivo: l.motivo_tasa }
      end
    end

    def conciliar!(cuentas, fecha, errores)
      cuentas.map do |(tipo, cuenta_id), saldo|
        periodo = PeriodoFiscal.where('fecha_inicio <= ? AND fecha_cierre >= ?', fecha, fecha).order(:id).first
        unless periodo
          errores << 'No se encontró período fiscal para conciliar el mayor.'
          next
        end
        detalles = DetalleAsientoContable.joins(:cabeza_asiento_contable)
          .where(cuenta_contable_auxiliar_id: cuenta_id, cabezas_asientos_contables: {
            estado: true, is_validated: true, fecha_equivalente: ..fecha })
        gl = detalles.sum('COALESCE(detalles_asientos_contables.valor_debito_decimal, detalles_asientos_contables.valor_debito, 0)::numeric - COALESCE(detalles_asientos_contables.valor_credito_decimal, detalles_asientos_contables.valor_credito, 0)::numeric').to_d.round(6)
        gl = -gl if tipo == 'cxp'
        local = saldo_local_identificado(tipo, cuenta_id, detalles, fecha)
        total = (saldo + local).round(6)
        errores << "#{tipo} cuenta #{cuenta_id}: el mayor #{gl.to_s('F')} no concilia con el auxiliar #{total.to_s('F')}." unless gl == total
        { tipo: tipo, cuenta_contable_id: cuenta_id, saldo_auxiliar_fx: saldo, saldo_local_identificado: local,
          saldo_auxiliar: total, saldo_mayor: gl, diferencia: gl - total }
      end.compact
    end

    # Las cuentas comunes pueden incluir documentos locales y extranjeros. Solo
    # se descuenta del mayor la actividad local con origen documental verificable.
    def saldo_local_identificado(tipo, cuenta_id, detalles, fecha)
      principal = Divisa.find_by!(estado: true, is_principal: true)
      local = AperturaAuxiliarDocumento.joins(apertura_contable_linea: :apertura_contable)
        .where(tipo: tipo, divisa_id: principal.id, aperturas_contables: { estado: 'aprobada' })
        .where('aperturas_contables.id IS NOT NULL')
      suma = local.to_a.select { |d| d.fecha_corte <= fecha &&
        d.apertura_contable_linea.detalle_asiento_contable.cuenta_contable_auxiliar_id == cuenta_id }.sum do |d|
        d.importe_funcional + d.apertura_auxiliar_aplicaciones.where('fecha_operacion <= ?', fecha).sum do |a|
          a.evento == 'reversa' ? a.importe_funcional : -a.importe_funcional
        end
      end
      detalles.each do |d|
        next if d.origen_type == 'RevaluacionAuxiliarFx'
        factura = case d.origen_type
        when 'CabeceraFactura' then CabeceraFactura.find_by(id: d.origen_id)
        when 'RecibosIngreso', 'PagoFactura'
          detalle = d.origen_detalle_type == 'DetalleRecibo' ? DetalleRecibo.find_by(id: d.origen_detalle_id) :
            (PagoFacturaDetalle.find_by(id: d.origen_detalle_id) if d.origen_detalle_type == 'PagoFacturaDetalle')
          detalle&.cabecera_factura
        end
        next unless factura && factura.divisa_id == principal.id && !factura.es_apertura_auxiliar? &&
          (tipo == 'cxc' ? factura.tipo.to_s.casecmp('venta').zero? : factura.tipo.to_s.casecmp('compra').zero?)
        monto = d.valor_debito.to_d - d.valor_credito.to_d
        suma += tipo == 'cxc' ? monto : -monto
      end
      suma.round(6)
    end

    def contabilizar!(r, linea, actor)
      config = r.configuracion_revaluacion_auxiliar_fx
      lado = if linea.tipo == 'cxc'
        linea.diferencia.positive? ? 'debito' : 'credito'
      else
        linea.diferencia.positive? ? 'credito' : 'debito'
      end
      ganancia = (linea.tipo == 'cxc' && linea.diferencia.positive?) || (linea.tipo == 'cxp' && linea.diferencia.negative?)
      contra = ganancia ? config.cuenta_ganancia : config.cuenta_perdida
      importe = linea.diferencia.abs
      origen = { origen_type: 'RevaluacionAuxiliarFx', origen_id: r.id }
      detalle = { origen_detalle_type: 'LineaRevaluacionAuxiliarFx', origen_detalle_id: linea.id }
      clase = linea.tipo == 'cxc' ? PartidaCuentaCobrarDivisa : PartidaCuentaPagarDivisa
      inicial = clase.find_by!(cabecera_factura_id: linea.cabecera_factura_id, evento: %w[factura apertura])
      detalle_inicial = inicial.detalle_asiento_contable || inicial.apertura_auxiliar_documento.apertura_contable_linea.detalle_asiento_contable
      lineas = [
        origen.merge(detalle).merge(cuenta_contable_auxiliar_id: linea.cuenta_contable_id,
          tercero_type: linea.entidad_type, tercero_id: linea.entidad_id,
          entidad_type: linea.entidad_type, entidad_id: linea.entidad_id,
          cuenta_comun: detalle_inicial.cuenta_comun == true,
          rol_contable: linea.tipo == 'cxc' ? 'cuenta_por_cobrar' : 'cuenta_por_pagar_fx',
          valor_debito: lado == 'debito' ? importe : nil, valor_credito: lado == 'credito' ? importe : nil),
        origen.merge(detalle).merge(cuenta_contable_auxiliar_id: contra.id, rol_contable: ganancia ? 'ganancia_fx_no_realizada' : 'perdida_fx_no_realizada',
          valor_debito: lado == 'credito' ? importe : nil, valor_credito: lado == 'debito' ? importe : nil)
      ]
      identidad = { evento_key: r.reversa_de_id ? 'revaluacion_auxiliar_fx_reversa' : 'revaluacion_auxiliar_fx',
        origen_type: 'RevaluacionAuxiliarFx', origen_id: r.id, revision: linea.id }
      propuesta = identidad.merge(plantilla_key: 'revaluacion_auxiliar_fx', plantilla_version: config.version,
        fecha: r.fecha, total_debito: importe, total_credito: importe, lineas: lineas)
      propuesta[:idempotency_key] = AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      asiento = AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta, usuario_creador_id: actor.id,
        comentario: "Revaluación auxiliar FX ##{r.id}, documento ##{linea.cabecera_factura_id}")
      gl = asiento.detalles_asientos_contables.find_by!(rol_contable: linea.tipo == 'cxc' ? 'cuenta_por_cobrar' : 'cuenta_por_pagar_fx')
      datos = { cabecera_factura_id: linea.cabecera_factura_id, divisa_id: linea.divisa_id, tasa_cambio_id: linea.tasa_cambio_id,
        detalle_asiento_contable: gl, linea_revaluacion_auxiliar_fx: linea, evento: r.reversa_de_id ? 'reversa_revaluacion' : 'revaluacion',
        lado: lado, fuente_tasa: r.reversa_de_id ? 'reversa' : config.fuente_tasa, divisa_codigo_snapshot: inicial.divisa_codigo_snapshot,
        idempotency_key: "revaluacion_auxiliar_fx:#{linea.id}", fecha_operacion: r.fecha, fecha_tasa: linea.fecha_tasa,
        importe_divisa: 0, tasa_aplicada: linea.tasa, importe_funcional: importe,
        revision: clase.where(cabecera_factura_id: linea.cabecera_factura_id, evento: r.reversa_de_id ? 'reversa_revaluacion' : 'revaluacion').maximum(:revision).to_i + 1 }
      if linea.tipo == 'cxc'
        datos.merge!(cliente_id: linea.entidad_id, origen: r, origen_detalle: linea,
          configuracion_moneda_extranjera_id: inicial.configuracion_moneda_extranjera_id,
          configuracion_moneda_extranjera_version: inicial.configuracion_moneda_extranjera_version)
      else
        datos.merge!(suplidor_id: linea.entidad_id)
      end
      clase.create!(datos)
      if linea.tipo == 'cxc'
        operacion = linea.diferencia.positive? ? '+' : '-'
        result = Cliente.calculate_balance_cliente(linea.entidad_id, importe, operacion, true)
        raise Error, result.get_msgs.to_a.join(' ') unless result.status_valid
      end
    end
  end
end
