require 'digest'
require 'json'

module Contabilidad
  class AperturaContable
    PREFIJO = 'APERTURA CONTABLE:'.freeze
    LOCK = 'apertura-contable-inicial'.freeze
    class Error < StandardError; end

    def mostrar
      {
        periodos: PeriodoFiscal.where(estado: true).order(fecha_inicio: :desc).map { |p| { id: p.id, fecha_inicio: p.fecha_inicio } },
        aperturas: ::AperturaContable.order(id: :desc).map { |a| serializar(a) }
      }
    end

    def candidatos(periodo_id:)
      periodo = PeriodoFiscal.find(periodo_id)
      asientos = candidatos_scope(periodo).order(:fecha_equivalente, :id)
      { periodo_id: periodo.id, asientos: asientos.map do |asiento|
        { id: asiento.id, fecha: asiento.fecha_equivalente, codigo: asiento.codigo, comentario: asiento.comentario,
          lineas: asiento.detalles_asientos_contables.order(:id).map { |linea| diagnostico_linea(linea, periodo) } }
      end }
    end

    def crear!(periodo_id:, asiento_ids:, request_key:, actor:, documentos: [])
      ids = Array(asiento_ids).map { |id| Integer(id.to_s, 10) }.sort
      raise Error, 'Seleccione asientos distintos.' if ids.empty? || ids.uniq != ids
      clave = clave!(request_key)
      huella = Digest::SHA256.hexdigest(JSON.generate([periodo_id.to_s, ids, documentos.map { |d| d.to_h.stringify_keys.sort.to_h }]))
      transaccion do
        existente = ::AperturaContable.find_by(request_key: clave)
        if existente
          raise Error, 'La clave ya fue usada con otros datos.' unless existente.request_fingerprint == huella
          next existente
        end
        periodo = PeriodoFiscal.find(periodo_id)
        raise Error, 'Ya existe una apertura activa para el período.' if ::AperturaContable.where(periodo_fiscal: periodo, estado: %w[borrador aprobada]).exists?
        snapshots = capturar!(periodo, ids, documentos: documentos)
        apertura = ::AperturaContable.create!(periodo_fiscal: periodo, user_creador: actor, estado: 'borrador',
          request_key: clave, request_fingerprint: huella, snapshot_fingerprint: fingerprint(snapshots))
        snapshots.each { |s| apertura.lineas.create!(detalle_asiento_contable_id: s.fetch('id'), snapshot: s) }
        auxiliares.guardar!(apertura, snapshots.filter_map { |s| s.dig('evidencia', 'documentos') }.flatten)
        apertura
      end
    rescue ArgumentError, TypeError
      raise Error, 'Los identificadores de asiento no son válidos.'
    end

    def aprobar!(apertura_id:, request_key:, actor:)
      clave = clave!(request_key)
      transaccion do
        apertura = ::AperturaContable.lock.find(apertura_id)
        if apertura.estado == 'aprobada'
          raise Error, 'La apertura ya fue aprobada con otra clave.' unless apertura.approval_request_key == clave
          next apertura
        end
        raise Error, 'Solo se aprueba un borrador.' unless apertura.estado == 'borrador'
        lineas = apertura.lineas.order(:detalle_asiento_contable_id).to_a
        ids = lineas.map { |l| l.snapshot.fetch('asiento_id') }.uniq.sort
        auxiliares.verificar!(apertura)
        documentos = apertura.documentos_auxiliares.order(:apertura_contable_linea_id, :entidad_id, :numero_documento).map(&:snapshot)
        actuales = capturar!(apertura.periodo_fiscal, ids, documentos: documentos, apertura_id: apertura.id)
        guardadas = lineas.map(&:snapshot)
        unless fingerprint(actuales) == apertura.snapshot_fingerprint && fingerprint(guardadas) == apertura.snapshot_fingerprint
          raise Error, 'El GL o sus auxiliares cambiaron. Descarte el borrador y capture nuevamente.'
        end
        auxiliares.crear_documentos_operativos!(apertura, actor)
        apertura.update!(estado: 'aprobada', user_aprobador: actor, aprobada_at: Time.current, approval_request_key: clave)
        auxiliares.registrar_partidas_fx!(apertura)
        apertura
      end
    end

    def descartar!(apertura_id:, request_key:, motivo:, actor:)
      clave = clave!(request_key)
      motivo = motivo.to_s.strip
      raise Error, 'Indique el motivo del descarte.' if motivo.blank? || motivo.length > 255
      transaccion do
        apertura = ::AperturaContable.lock.find(apertura_id)
        if apertura.estado == 'descartada'
          raise Error, 'El descarte ya fue registrado con otros datos.' unless apertura.discard_request_key == clave && apertura.motivo_descarte == motivo
          next apertura
        end
        raise Error, 'Solo se descarta un borrador.' unless apertura.estado == 'borrador'
        apertura.update!(estado: 'descartada', user_descartador: actor, descartada_at: Time.current,
          discard_request_key: clave, motivo_descarte: motivo)
        apertura
      end
    end

    def serializar(apertura)
      importacion = AperturaImportacionContable.find_by(apertura_contable_id: apertura.id)
      { id: apertura.id, periodo_id: apertura.periodo_fiscal_id, estado: apertura.estado,
        aprobada_at: apertura.aprobada_at, snapshot_fingerprint: apertura.snapshot_fingerprint,
        importacion: importacion && { lote: importacion.lote, huella: importacion.huella, fecha_asiento: importacion.fecha_asiento },
        lineas: apertura.lineas.order(:detalle_asiento_contable_id).map(&:snapshot),
        documentos: apertura.documentos_auxiliares.order(:id).map { |d| d.snapshot.merge('id' => d.id, 'cabecera_factura_id' => d.cabecera_factura_id, 'saldo' => d.saldo) } }
    end

    # Solo saldos del mayor sin un auxiliar operativo propio. La clasificación
    # debe estar declarada en la cuenta posteable al corte.
    def evidencia_mayor!(linea, cuenta, periodo)
      control = cuenta.cuenta_control
      unless cuenta.estado? && !cuenta.is_control && cuenta.tipo == 'R' && control&.estado? &&
          control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
          control.tipo == cuenta.tipo && control.origen == cuenta.origen
        raise Error, "Línea #{linea.id}: se requiere una cuenta auxiliar real activa con control válido."
      end
      clasificacion = ClasificacionFinancieraCuenta.where(cuenta_contable_id: cuenta.id)
        .where('vigente_desde <= ?', periodo.fecha_inicio).order(vigente_desde: :desc, id: :desc).first
      unless %w[activo contraactivo pasivo patrimonio].include?(clasificacion&.balance_categoria)
        raise Error, "Línea #{linea.id}: falta evidencia de clasificación de balance explícita vigente en la cuenta auxiliar."
      end
      origen_esperado = { 'activo' => 'D', 'contraactivo' => 'C', 'pasivo' => 'C', 'patrimonio' => 'C' }
      unless cuenta.origen == origen_esperado.fetch(clasificacion.balance_categoria)
        raise Error, "Línea #{linea.id}: el origen de la cuenta no coincide con su clasificación."
      end
      bancos = CuentaBancaria.where(cuenta_contable_id: cuenta.id)
        .or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta.id)).to_a
      mapeos = EntidadCuentaContable.includes(:configuracion_entidad_cuenta).where(cuenta_contable_id: cuenta.id).to_a
      evidencia = linea.persisted? ? linea.evidencia_moneda_detalle_asiento : nil
      if evidencia && (!evidencia.es_moneda_funcional_snapshot || evidencia.tasa_aplicada.to_d != 1 ||
          evidencia.importe_divisa.to_d != (linea.valor_debito.to_d + linea.valor_credito.to_d))
        raise Error, "Línea #{linea.id}: una posición en moneda extranjera requiere su apertura FX."
      end
      base = { 'tipo' => 'saldo_mayor', 'clasificacion_id' => clasificacion.id,
        'categoria' => clasificacion.balance_categoria, 'vigente_desde' => clasificacion.vigente_desde.iso8601 }
      # También se revisan las raíces: una cuenta operativa sin mapeo no es
      # elegible como saldo genérico.
      ancestros, actual = [], cuenta
      while actual
        raise Error, "Línea #{linea.id}: jerarquía de cuentas inválida." if ancestros.include?(actual.id)
        ancestros << actual.id
        actual = actual.cuenta_control
      end
      configuraciones = ConfiguracionEntidadCuenta.where(cuenta_contable_id: ancestros)
      operativas = configuraciones.where(entidad: 'cliente', key: 'cobrar')
        .or(configuraciones.where(entidad: 'suplidor', key: 'pagar'))
        .or(configuraciones.where(entidad: 'articulo', key: 'inventario'))
      banco_raiz = configuraciones.where(entidad: 'cuenta_bancaria', key: 'efectivo_banco')
      if operativas.exists? || (bancos.empty? && banco_raiz.exists?)
        raise Error, "Línea #{linea.id}: falta evidencia de auxiliar operativo."
      end
      if bancos.any?
        banco = bancos.first
        principal = Divisa.where(estado: true, is_principal: true).to_a
        mapeo_valido = mapeos.empty? || (mapeos.one? && mapeos.first.origen_entidad_type == 'CuentaBancaria' &&
          mapeos.first.origen_entidad_id == banco.id && !mapeos.first.is_comun &&
          mapeos.first.configuracion_entidad_cuenta&.entidad == 'cuenta_bancaria' &&
          mapeos.first.configuracion_entidad_cuenta&.key == 'efectivo_banco' &&
          mapeos.first.configuracion_entidad_cuenta&.is_nacional == true)
        dimension_valida = linea.entidad_type.blank? && linea.entidad_id.blank? ||
          (linea.entidad_type == 'CuentaBancaria' && linea.entidad_id == banco.id)
        unless bancos.one? && banco.estado? && banco.cuenta_contable_id == cuenta.id &&
            principal.one? && banco.divisa_id == principal.first.id && (!evidencia || evidencia.divisa_id == principal.first.id) &&
            !linea.cuenta_comun && dimension_valida && mapeo_valido
          raise Error, "Línea #{linea.id}: banco sin vínculo único en moneda funcional; use el circuito FX cuando corresponda."
        end
        return base.merge('tipo' => 'banco_funcional', 'banco_id' => banco.id, 'divisa_id' => principal.first.id)
      end
      if mapeos.any? || linea.cuenta_comun || linea.entidad_id.present? || linea.entidad_type.present?
        raise Error, "Línea #{linea.id}: falta evidencia inicial verificable del auxiliar operativo."
      end
      return { 'tipo' => 'patrimonio', 'clasificacion_id' => clasificacion.id } if clasificacion.balance_categoria == 'patrimonio'

      base
    end

    # Mismo orden que los escritores de divisa, banco y mayor.
    def self.bloquear!
      AdvisoryLock.acquire!('divisa-moneda-funcional')
      AdvisoryLock.acquire!('cuenta-bancaria-mapping')
      AdvisoryLock.acquire!('clasificacion-financiera-cuentas')
      PeriodoFiscal.order(:id).lock.load
      AdvisoryLock.acquire!(LOCK)
    end

    private

    def transaccion
      ActiveRecord::Base.transaction do
        raise Error, 'La apertura requiere contabilidad activa.' unless system_has_contabilidad == true
        self.class.bloquear!
        yield
      end
    end

    def clave!(valor)
      clave = valor.to_s.strip
      raise Error, 'La clave de solicitud es obligatoria y admite hasta 200 caracteres.' if clave.blank? || clave.length > 200
      clave
    end

    def candidatos_scope(periodo)
      CabezaAsientoContable.where(tipo: AsientoContable.manual, estado: true, is_validated: true)
        .where('fecha_equivalente < ?', periodo.fecha_inicio)
        .where('UPPER(TRIM(comentario)) LIKE ? OR UPPER(TRIM(comentario)) LIKE ?', "#{PREFIJO}%", 'APERTURA EFECTIVO FX:%')
    end

    def capturar!(periodo, ids, documentos: [], apertura_id: nil)
      raise Error, 'El período de corte debe estar activo y abierto.' unless periodo.estado && periodo.is_open
      PeriodoFiscal.with_open_period_for!(periodo.fecha_inicio)
      asientos = candidatos_scope(periodo).where(id: ids).order(:id).to_a
      raise Error, 'Hay asientos no elegibles o fuera del corte.' unless asientos.map(&:id) == ids.sort
      lineas = DetalleAsientoContable.where(cabeza_asiento_contable_id: ids).order(:id).to_a
      raise Error, 'Cada asiento debe tener líneas.' unless lineas.map(&:cabeza_asiento_contable_id).uniq.sort == ids.sort
      asientos.each do |asiento|
        propias = lineas.select { |l| l.cabeza_asiento_contable_id == asiento.id }
        debito = propias.sum { |l| decimal_gl(l.valor_debito_decimal, l.valor_debito) }
        credito = propias.sum { |l| decimal_gl(l.valor_credito_decimal, l.valor_credito) }
        raise Error, "El asiento #{asiento.id} no está balanceado." unless debito.positive? && debito == credito
      end
      historia = DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cabezas_asientos_contables: { estado: true }).where('cabezas_asientos_contables.fecha_equivalente < ?', periodo.fecha_inicio)
      if historia.where('cabezas_asientos_contables.is_validated IS DISTINCT FROM TRUE').exists?
        raise Error, 'Hay asientos activos anteriores al corte sin validar.'
      end
      unless historia.pluck(:id).sort == lineas.map(&:id).sort
        raise Error, 'Existe historia GL previa al corte fuera de los asientos de apertura seleccionados.'
      end
      documentos_capturados = auxiliares.capturar!(periodo: periodo, lineas: lineas, documentos: documentos, apertura_id: apertura_id)
      snapshots = lineas.map do |linea|
        propios = documentos_capturados.select { |d| d['detalle_asiento_contable_id'] == linea.id }
        snapshot_linea!(linea, periodo, documentos: propios)
      end
      validar_cobertura!(periodo, snapshots)
      snapshots
    end

    def diagnostico_linea(linea, periodo)
      tipo_auxiliar = auxiliares.tipo_linea(linea)
      if tipo_auxiliar
        return { id: linea.id, cuenta_id: linea.cuenta_contable_auxiliar_id, cuenta_codigo: linea.cuenta_contable_auxiliar&.codigo,
          debito: linea.valor_debito.to_d.to_s('F'), credito: linea.valor_credito.to_d.to_s('F'),
          tipo_auxiliar: tipo_auxiliar, error: nil }
      end
      snapshot_linea!(linea, periodo).merge('error' => nil)
    rescue Error => error
      { id: linea.id, cuenta_id: linea.cuenta_contable_auxiliar_id, error: error.message }
    end

    def snapshot_linea!(linea, periodo, documentos: [])
      cuenta = linea.cuenta_contable_auxiliar
      control = linea.cuenta_contable_control
      unless cuenta && !cuenta.is_control && control&.is_control && cuenta.cuenta_control_id == control.id
        raise Error, "Línea #{linea.id}: auxiliar y cuenta control no coinciden."
      end
      debito = decimal_gl(linea.valor_debito_decimal, linea.valor_debito)
      credito = decimal_gl(linea.valor_credito_decimal, linea.valor_credito)
      raise Error, "Línea #{linea.id}: importe GL inválido." unless (debito.positive? && credito.zero?) || (credito.positive? && debito.zero?)
      evidencia = if documentos.any?
        { 'tipo' => 'auxiliares', 'documentos' => documentos }
      else
        evidencia!(linea, cuenta, periodo, debito, credito)
      end
      { 'id' => linea.id, 'asiento_id' => linea.cabeza_asiento_contable_id, 'fecha' => linea.cabeza_asiento_contable.fecha_equivalente.to_date.iso8601,
        'cuenta_id' => cuenta.id, 'cuenta_codigo' => cuenta.codigo, 'control_id' => control.id,
        'entidad_type' => linea.entidad_type, 'entidad_id' => linea.entidad_id, 'cuenta_comun' => linea.cuenta_comun,
        'debito' => debito.to_s('F'), 'credito' => credito.to_s('F'), 'evidencia' => evidencia }
    end

    def evidencia!(linea, cuenta, periodo, debito, credito)
      fx = AperturaEfectivoDivisaDetalle.joins(:apertura_efectivo_divisa)
        .where(detalle_asiento_contable_id: linea.id, aperturas_efectivo_divisas: { estado: 'aprobada', periodo_fiscal_id: periodo.id }).first
      if fx
        unless fx.cuenta_contable_id == cuenta.id && credito.zero? && fx.importe_funcional.to_d == debito && fx.unidades.to_d.positive? &&
            (fx.unidades.to_d * fx.tasa_aplicada.to_d).round(6) == debito && fx.fecha_tasa == periodo.fecha_inicio
          raise Error, "Línea #{linea.id}: posición FX no coincide con GL."
        end
        return { 'tipo' => 'efectivo_fx', 'id' => fx.id, 'divisa_id' => fx.divisa_id, 'codigo' => fx.divisa_codigo_snapshot,
          'unidades' => fx.unidades.to_s('F'), 'tasa' => fx.tasa_aplicada.to_s('F'), 'fecha_tasa' => fx.fecha_tasa.iso8601 }
      end
      mapeos = EntidadCuentaContable.joins(:configuracion_entidad_cuenta).where(cuenta_contable_id: cuenta.id,
        configuraciones_entidades_cuentas: { entidad: 'articulo', key: 'inventario' })
      if mapeos.exists?
        unless linea.entidad_type == 'Articulo' && linea.entidad_id.present? && !linea.cuenta_comun && credito.zero? &&
            mapeos.where(origen_entidad_type: 'Articulo', origen_entidad_id: linea.entidad_id, is_comun: false).one?
          raise Error, "Línea #{linea.id}: inventario requiere auxiliar individual de artículo y mapeo único verificable."
        end
        detalle = AperturaInventarioDetalle.joins(:apertura_inventario).find_by(articulo_id: linea.entidad_id,
          apertura_inventarios: { estado: 'aprobada', fecha_corte: periodo.fecha_inicio })
        movimiento = detalle&.movimiento_inventario_valorizado
        unless detalle && movimiento&.tipo == 'apertura' && movimiento.articulo_id == detalle.articulo_id &&
            movimiento.cantidad_base.to_d == detalle.cantidad_base.to_d && movimiento.valor_funcional.to_d == detalle.valor_funcional.to_d &&
            detalle.valor_funcional.to_d == debito
          raise Error, "Línea #{linea.id}: falta apertura WAC aprobada y conciliada al corte."
        end
        return { 'tipo' => 'inventario', 'id' => detalle.id, 'articulo_id' => detalle.articulo_id,
          'movimiento_id' => movimiento.id, 'cantidad' => detalle.cantidad_base.to_s('F'), 'valor' => detalle.valor_funcional.to_s('F') }
      end
      evidencia_mayor!(linea, cuenta, periodo)
    end

    def validar_cobertura!(periodo, snapshots)
      inventario = AperturaInventario.find_by(estado: 'aprobada', fecha_corte: periodo.fecha_inicio)
      if inventario
        esperados = inventario.detalles.where('valor_funcional > 0').pluck(:id).sort
        usados = snapshots.filter_map { |s| s.dig('evidencia', 'id') if s.dig('evidencia', 'tipo') == 'inventario' }.sort
        raise Error, 'La apertura WAC no está cubierta exactamente por el GL.' unless usados == esperados
      elsif SaldoInventarioValorizado.where('cantidad_base <> 0').exists? || Articulo.where('existencia <> 0').exists?
        raise Error, 'Hay inventario material sin apertura WAC aprobada para la fecha de corte.'
      end
      fx = ::AperturaEfectivoDivisa.find_by(estado: 'aprobada', periodo_fiscal_id: periodo.id)
      if fx
        esperados = fx.detalles.pluck(:id).sort
        usados = snapshots.filter_map { |s| s.dig('evidencia', 'id') if s.dig('evidencia', 'tipo') == 'efectivo_fx' }.sort
        raise Error, 'La apertura FX no está cubierta exactamente por el GL.' unless usados == esperados
      end
      if PartidaCuentaCobrarDivisa.where('fecha_operacion < ?', periodo.fecha_inicio).exists? ||
          PartidaCuentaPagarDivisa.where('fecha_operacion < ?', periodo.fecha_inicio).exists?
        raise Error, 'Hay partidas operativas FX previas sin contrato de saldo inicial conciliado; revise CxC/CxP antes de abrir.'
      end
      if CabeceraFactura.where(estado: true, es_apertura_auxiliar: false).where('fecha_equivalente < ?', periodo.fecha_inicio)
          .where("LOWER(condicion) = ? AND LOWER(tipo) IN (?)", 'crédito', %w[venta compra]).exists?
        raise Error, 'Hay facturas a crédito previas al corte sin evidencia de apertura de CxC/CxP.'
      end
    end

    def decimal_gl(exacto, legado)
      BigDecimal((exacto.nil? ? legado || 0 : exacto).to_s).round(6, BigDecimal::ROUND_HALF_UP)
    end

    def auxiliares
      @auxiliares ||= AperturaAuxiliares.new
    end

    def fingerprint(snapshots)
      Inventario::Ledger.fingerprint(snapshots.sort_by { |s| s.fetch('id') })
    end
  end
end
