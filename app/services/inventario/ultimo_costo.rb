require 'bigdecimal'

module Inventario
  # Motor separado: ninguna ruta operativa lo invoca mientras el gate permanezca cerrado.
  class UltimoCosto
    HABILITADO = false # Abrir únicamente tras QA del ciclo integrado.

    def self.habilitado?
      HABILITADO || (Rails.env.test? && ENV['NOVAC_TEST_ULTIMO_COSTO'] == '1')
    end
    class Error < StandardError; end

    def self.fuente!(articulo:, fecha:)
      movimientos = MovimientoInventarioValorizado.where(articulo_id: articulo.id,
        direccion: 'entrada', tipo: %w[apertura compra recepcion_compra ajuste_inicial ajuste_inventario])
        .where('fecha_efectiva <= ?', fecha).order(fecha_efectiva: :desc, id: :desc).lock.to_a
      fuente = movimientos.find do |m|
        m.cantidad_base.to_d.positive? && m.costo_unitario_funcional.to_d.positive? &&
          m.valor_funcional.to_d.positive? && !MovimientoInventarioValorizado.exists?(reversa_de_id: m.id)
      end
      raise Error, 'No existe una entrada histórica valorizada válida para este artículo.' unless fuente
      raise Error, 'La entrada histórica no supera su verificación de identidad.' unless fuente.valid?
      verificar_fuente!(fuente)
      fuente
    end

    def self.verificar_fuente!(fuente)
      case fuente.tipo
      when 'apertura'
        detalle = fuente.apertura_inventario_detalle
        valido = detalle && detalle.apertura_inventario.estado == 'aprobada' &&
          detalle.articulo_id == fuente.articulo_id && detalle.valor_funcional.to_d == fuente.valor_funcional.to_d
      when 'compra'
        registro = ::FuenteAsientoInventarioCompra.find_by(movimiento_inventario_valorizado_id: fuente.id)
        valido = registro && registro.valid? && registro.contabilizacion_automatica&.procesada_historicamente? &&
          registro.cabeza_asiento_contable&.estado && registro.cabeza_asiento_contable.is_validated
      when 'recepcion_compra'
        # La recepción previa a factura no acredita por sí sola un costo contable definitivo.
        valido = false
      when 'ajuste_inicial', 'ajuste_inventario'
        eventos = fuente.tipo == 'ajuste_inicial' ? ['inventario_ajuste_inicial'] : ['inventario_ajuste_entrada']
        posting = ContabilizacionAutomatica.find_by(origen_type: fuente.origen_type, origen_id: fuente.origen_id, evento_key: eventos)
        valido = posting&.procesada_historicamente? && posting.cabeza_asiento_contable&.estado &&
          posting.cabeza_asiento_contable.is_validated
      else
        valido = false
      end
      raise Error, 'La fuente histórica carece de evidencia contable aprobada.' unless valido
      true
    end

    def self.politica!(fecha:)
      politica = PoliticaUltimoCosto.where('vigente_desde <= ?', fecha).order(version: :desc).first
      unless politica && politica.tratamiento_transitoria == 'pasivo_acreedor' &&
          politica.fuente == 'ultima_entrada_wac_verificable' && politica.sin_fuente == 'bloquear' &&
          politica.diferencias == 'ajustar_costo_ventas' && politica.reversas == 'revertir_importes_historicos' &&
          politica.cierre == 'bloquear_con_pendientes'
        raise Error, 'No hay una política completa y vigente de último costo.'
      end
      validar_cuenta!(politica.cuenta_transitoria, 2, politica.cuentas_snapshot.fetch('cuenta_transitoria_id'))
      validar_cuenta!(politica.cuenta_costo_ventas, 5, politica.cuentas_snapshot.fetch('cuenta_costo_ventas_id'))
      politica
    end

    def self.validar_cuenta!(cuenta, grupo, snapshot)
      unless PoliticaUltimoCosto.cuenta_elegible?(cuenta, grupo) && cuenta.id == snapshot['id'] &&
          cuenta.codigo == snapshot['codigo'] && cuenta.grupo_cuenta.grupo == snapshot['grupo'] &&
          cuenta.origen == snapshot['origen'] && cuenta.tipo == snapshot['tipo']
        raise Error, 'Una cuenta histórica de la política cambió o ya no es elegible.'
      end
    end

    def self.provisional!(faltante:, actor:)
      raise Error, 'El motor de último costo permanece cerrado.' unless habilitado?
      raise Error, 'La captura provisional requiere una transacción.' unless ActiveRecord::Base.connection.transaction_open?
      Ledger.lock!
      faltante = FaltanteInventarioValorizado.lock.find(faltante.id)
      raise Error, 'El faltante no admite costo provisional.' unless
        faltante.tipo == 'faltante' && faltante.politica_snapshot == 'permitir_con_ultimo_costo' &&
        faltante.contabilidad_habilitada_snapshot == true
      politica = politica!(fecha: faltante.fecha_efectiva)
      raise Error, 'El COGS del artículo difiere de la política publicada.' unless
        faltante.cuenta_contable_costo_ventas_id == politica.cuenta_costo_ventas_id
      clave = "ultimo-costo:provisional:#{faltante.id}"
      existente = EvidenciaUltimoCosto.find_by(request_key: clave)
      return existente if existente && verificar_evidencia!(existente)
      fuente = fuente!(articulo: faltante.articulo, fecha: faltante.fecha_efectiva)
      cantidad = faltante.cantidad_faltante_base.to_d
      costo = fuente.costo_unitario_funcional.to_d
      provisional = (cantidad * costo).round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El costo provisional redondea a cero.' unless provisional.positive?
      posting = contabilizar!(evento: 'ultimo_costo_provisional', origen: faltante, articulo: faltante.articulo, fecha: faltante.fecha_efectiva,
        actor: actor, politica: politica, lineas: [
          [politica.cuenta_costo_ventas, :debito, provisional, 'costo_ventas'],
          [politica.cuenta_transitoria, :credito, provisional, 'transitoria']
        ])
      registrar_evidencia!(tipo: 'provisional', politica: politica, faltante: faltante, fuente: fuente,
        actor: actor, fecha: faltante.fecha_efectiva, cantidad: cantidad, costo: costo,
        provisional: provisional, real: 0, posting: posting)
    end

    def self.regularizar!(asignacion:, actor:)
      raise Error, 'El motor de último costo permanece cerrado.' unless habilitado?
      raise Error, 'La regularización requiere una transacción.' unless ActiveRecord::Base.connection.transaction_open?
      Ledger.lock!
      asignacion = AsignacionRegularizacionFaltante.lock.find(asignacion.id)
      faltante = asignacion.faltante_inventario_valorizado
      original = EvidenciaUltimoCosto.lock.find_by!(faltante_inventario_valorizado_id: faltante.id, tipo: 'provisional')
      verificar_evidencia!(original)
      raise Error, 'La asignación requiere un posting real válido.' unless
        asignacion.tipo == 'regularizacion' && asignacion.send(:posting_contable_propio_verificado?)
      clave = "ultimo-costo:regularizacion:#{asignacion.id}"
      existente = EvidenciaUltimoCosto.find_by(request_key: clave)
      return existente if existente && verificar_evidencia!(existente)
      previas = EvidenciaUltimoCosto.where(faltante_inventario_valorizado_id: faltante.id, tipo: %w[regularizacion nota_pendiente])
        .where.not(id: EvidenciaUltimoCosto.where(tipo: 'reversa').select(:reversa_de_id)).order(:id).lock.to_a
      cantidad = asignacion.cantidad_base.to_d
      provisional = disponible!(original, previas, cantidad)
      real = asignacion.valor_funcional_contable_snapshot.to_d
      politica = original.politica_ultimo_costo
      validar_cuentas_historicas!(politica)
      # El posting real ya reconoce COGS/inventario; compensar el provisional
      # evita duplicar COGS y deja la diferencia real menos provisional.
      posting = contabilizar!(evento: 'ultimo_costo_regularizacion', origen: asignacion, articulo: faltante.articulo, fecha: asignacion.fecha_efectiva,
        actor: actor, politica: politica, lineas: [
          [politica.cuenta_transitoria, :debito, provisional, 'transitoria'],
          [politica.cuenta_costo_ventas, :credito, provisional, 'costo_ventas']
        ])
      registrar_evidencia!(tipo: 'regularizacion', politica: politica, faltante: faltante,
        fuente: asignacion.movimiento_compra_valorizado, actor: actor, fecha: asignacion.fecha_efectiva,
        cantidad: cantidad, costo: asignacion.costo_unitario_funcional_snapshot,
        provisional: provisional, real: real, posting: posting, asignacion: asignacion)
    end

    def self.nota_pendiente!(asignacion:, actor:)
      raise Error, 'El motor de último costo permanece cerrado.' unless habilitado?
      raise Error, 'La nota requiere una transacción.' unless ActiveRecord::Base.connection.transaction_open?
      Ledger.lock!
      faltante = asignacion.faltante_inventario_valorizado
      return unless faltante.politica_snapshot == 'permitir_con_ultimo_costo'
      raise Error, 'Se requiere una asignación pendiente exacta.' unless
        asignacion.tipo == 'asignacion' && asignacion.segmento == 'pendiente_no_entregado'
      original = EvidenciaUltimoCosto.find_by!(faltante_inventario_valorizado_id: faltante.id, tipo: 'provisional')
      verificar_evidencia!(original)
      politica = original.politica_ultimo_costo
      validar_cuentas_historicas!(politica)
      clave = "ultimo-costo:nota_pendiente:#{asignacion.id}"
      existente = EvidenciaUltimoCosto.find_by(request_key: clave)
      return existente if existente && verificar_evidencia!(existente)
      previas = EvidenciaUltimoCosto.where(faltante_inventario_valorizado_id: faltante.id, tipo: %w[regularizacion nota_pendiente])
        .where.not(id: EvidenciaUltimoCosto.where(tipo: 'reversa').select(:reversa_de_id)).order(:id).lock.to_a
      cantidad = asignacion.cantidad_base.to_d
      provisional = disponible!(original, previas, cantidad)
      posting = contabilizar!(evento: 'ultimo_costo_nota_pendiente', origen: asignacion, articulo: faltante.articulo, fecha: asignacion.fecha_efectiva,
        actor: actor, politica: politica, lineas: [
          [politica.cuenta_transitoria, :debito, provisional, 'transitoria'],
          [politica.cuenta_costo_ventas, :credito, provisional, 'costo_ventas']
        ])
      registrar_evidencia!(tipo: 'nota_pendiente', politica: politica, faltante: faltante,
        fuente: original.movimiento_fuente, actor: actor, fecha: asignacion.fecha_efectiva, cantidad: cantidad,
        costo: original.costo_unitario_snapshot, provisional: provisional, real: 0, posting: posting, nota: asignacion)
    end

    def self.revertir!(evidencia:, actor:, fecha:, origen:)
      raise Error, 'El motor de último costo permanece cerrado.' unless habilitado?
      raise Error, 'La reversa requiere una transacción.' unless ActiveRecord::Base.connection.transaction_open?
      Ledger.lock!
      original = EvidenciaUltimoCosto.lock.find(evidencia.id)
      verificar_evidencia!(original)
      raise Error, 'No se puede revertir esta evidencia.' unless %w[regularizacion nota_pendiente].include?(original.tipo) &&
        fecha.to_date >= original.fecha_efectiva
      existente = EvidenciaUltimoCosto.find_by(reversa_de_id: original.id)
      if existente
        verificar_evidencia!(existente)
        posting = existente.contabilizacion_automatica
        raise Error, 'La reversa existente pertenece a otra operación.' unless
          posting.origen_type == origen.class.name && posting.origen_id == origen.id && existente.fecha_efectiva == fecha.to_date
        return existente
      end
      politica = original.politica_ultimo_costo
      validar_cuentas_historicas!(politica)
      asiento = original.contabilizacion_automatica.cabeza_asiento_contable
      lineas = asiento.detalles_asientos_contables.order(:id).map do |linea|
        cuenta = CuentaContable.find(linea.cuenta_contable_auxiliar_id)
        [cuenta, linea.valor_debito.present? ? :credito : :debito,
          (linea.valor_debito || linea.valor_credito).to_d, linea.rol_contable]
      end
      posting = contabilizar!(evento: 'ultimo_costo_reversa', origen: origen, articulo: original.faltante_inventario_valorizado.articulo, fecha: fecha,
        actor: actor, politica: politica, lineas: lineas)
      registrar_evidencia!(tipo: 'reversa', politica: politica, faltante: original.faltante_inventario_valorizado,
        fuente: original.movimiento_fuente, actor: actor, fecha: fecha, cantidad: original.cantidad_base,
        costo: original.costo_unitario_snapshot, provisional: original.provisional_snapshot,
        real: original.real_snapshot, posting: posting, reversa: original)
    end

    def self.validar_cuentas_historicas!(politica)
      validar_cuenta!(politica.cuenta_transitoria, 2, politica.cuentas_snapshot.fetch('cuenta_transitoria_id'))
      validar_cuenta!(politica.cuenta_costo_ventas, 5, politica.cuentas_snapshot.fetch('cuenta_costo_ventas_id'))
    end

    def self.registrar_evidencia!(tipo:, politica:, faltante:, fuente:, actor:, fecha:, cantidad:, costo:,
      provisional:, real:, posting:, asignacion: nil, nota: nil, reversa: nil)
      datos = { tipo: tipo, politica_ultimo_costo_id: politica.id, faltante_inventario_valorizado_id: faltante.id,
        movimiento_fuente_id: fuente.id, asignacion_regularizacion_faltante_id: asignacion&.id,
        asignacion_faltante_nota_credito_id: nota&.id, reversa_de_id: reversa&.id,
        contabilizacion_automatica_id: posting&.id, actor_id: actor.id, fecha_efectiva: fecha.to_date,
        cantidad_base: cantidad, costo_unitario_snapshot: costo, provisional_snapshot: provisional,
        real_snapshot: real, fuente_snapshot: { id: fuente.id, articulo_id: fuente.articulo_id,
          fecha: fuente.fecha_efectiva.iso8601, costo: fuente.costo_unitario_funcional.to_s('F'),
          valor: fuente.valor_funcional.to_s('F'), request_fingerprint: fuente.request_fingerprint },
        request_key: "ultimo-costo:#{tipo}:#{(reversa || nota || asignacion || faltante).id}" }
      fingerprint = Ledger.fingerprint(datos)
      existente = EvidenciaUltimoCosto.find_by(request_key: datos[:request_key])
      if existente
        raise Error, 'La clave de evidencia ya existe con otros datos.' unless existente.fingerprint == fingerprint
        return existente
      end
      EvidenciaUltimoCosto.create!(datos.merge(fingerprint: fingerprint))
    end

    def self.verificar_evidencia!(evidencia)
      posting = evidencia.contabilizacion_automatica
      asiento = posting&.cabeza_asiento_contable
      fuente = evidencia.movimiento_fuente
      snapshot = evidencia.fuente_snapshot
      raise Error, 'La evidencia no conserva su fuente y asiento procesado.' unless
        posting&.procesada_historicamente? && asiento&.estado && asiento.is_validated &&
        fuente && snapshot['id'] == fuente.id && snapshot['articulo_id'] == fuente.articulo_id &&
        snapshot['fecha'] == fuente.fecha_efectiva.iso8601 &&
        snapshot['costo'].to_d == fuente.costo_unitario_funcional.to_d &&
        snapshot['valor'].to_d == fuente.valor_funcional.to_d &&
        snapshot['request_fingerprint'] == fuente.request_fingerprint
      politica = evidencia.politica_ultimo_costo
      verificar_fuente!(fuente)
      importe = evidencia.provisional_snapshot.to_d
      tipo = evidencia.tipo
      origen, evento, debito, credito = case tipo
      when 'provisional'
        [evidencia.faltante_inventario_valorizado, 'ultimo_costo_provisional', politica.cuenta_costo_ventas_id, politica.cuenta_transitoria_id]
      when 'regularizacion'
        [evidencia.asignacion_regularizacion_faltante, 'ultimo_costo_regularizacion', politica.cuenta_transitoria_id, politica.cuenta_costo_ventas_id]
      when 'nota_pendiente'
        [evidencia.asignacion_faltante_nota_credito, 'ultimo_costo_nota_pendiente', politica.cuenta_transitoria_id, politica.cuenta_costo_ventas_id]
      when 'reversa'
        original = evidencia.reversa_de
        raise Error, 'La reversa no conserva su evidencia original.' unless original && original.provisional_snapshot == importe
        verificar_evidencia!(original)
        [nil, 'ultimo_costo_reversa', politica.cuenta_costo_ventas_id, politica.cuenta_transitoria_id]
      else
        raise Error, 'El tipo de evidencia no es verificable.'
      end
      # La reversa siempre invierte las líneas de la evidencia compensada.
      if tipo == 'reversa' && evidencia.reversa_de.tipo == 'provisional'
        raise Error, 'No se admite revertir directamente la provisión.'
      end
      lineas = asiento.detalles_asientos_contables.order(:id).to_a
      esperado = [[debito, importe, 0.to_d], [credito, 0.to_d, importe]]
      actual = lineas.map { |l| [l.cuenta_contable_auxiliar_id, l.valor_debito.to_d, l.valor_credito.to_d] }
      raise Error, 'El asiento no coincide con la evidencia de último costo.' unless
        posting.evento_key == evento && posting.plantilla_key == 'politica_ultimo_costo' &&
        posting.plantilla_version == politica.version && posting.fecha.to_date == evidencia.fecha_efectiva &&
        (!origen || (posting.origen_type == origen.class.name && posting.origen_id == origen.id)) &&
        actual.sort_by(&:first) == esperado.sort_by(&:first)
      evidencia
    end

    def self.verificar_cierre!(faltante:, fecha:, cantidad_pendiente:)
      filas = EvidenciaUltimoCosto.where(faltante_inventario_valorizado_id: faltante.id)
        .where('fecha_efectiva <= ?', fecha).order(:id).to_a
      originales = filas.select { |e| e.tipo == 'provisional' }
      raise Error, 'El faltante no conserva una provisión única verificable.' unless originales.one?
      filas.each { |e| verificar_evidencia!(e) }
      original = originales.first
      raise Error, 'La provisión no coincide con el faltante.' unless
        original.cantidad_base.to_d == faltante.cantidad_faltante_base.to_d
      aplicaciones = filas.select { |e| %w[regularizacion nota_pendiente].include?(e.tipo) }
      reversas = filas.select { |e| e.tipo == 'reversa' }
      raise Error, 'Existen compensaciones sin aplicación original.' unless
        reversas.all? { |r| aplicaciones.any? { |a| a.id == r.reversa_de_id } }
      activas = aplicaciones.reject { |a| reversas.any? { |r| r.reversa_de_id == a.id } }
      cantidad = original.cantidad_base.to_d - activas.sum { |a| a.cantidad_base.to_d }
      valor = original.provisional_snapshot.to_d - activas.sum { |a| a.provisional_snapshot.to_d }
      raise Error, 'El pasivo provisional no concilia con el faltante histórico.' unless
        cantidad == cantidad_pendiente.to_d && valor >= 0 && (cantidad.zero? ? valor.zero? : valor.positive?)
      true
    end

    def self.disponible!(original, previas, cantidad)
      cantidad_restante = original.cantidad_base.to_d - previas.sum { |e| e.cantidad_base.to_d }
      valor_restante = original.provisional_snapshot.to_d - previas.sum { |e| e.provisional_snapshot.to_d }
      cantidad = cantidad.to_d
      raise Error, 'El tramo excede la capacidad histórica disponible.' unless
        cantidad.positive? && cantidad <= cantidad_restante && valor_restante.positive?
      valor = cantidad == cantidad_restante ? valor_restante :
        (valor_restante * cantidad / cantidad_restante).round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El tramo provisional redondea a cero o consume el saldo restante.' unless
        valor.positive? && (cantidad == cantidad_restante || valor < valor_restante)
      valor
    end

    # Propuesta explícita contra cuentas aprobadas. El escritor estándar valida
    # período, balance, cuentas y clave idempotente.
    def self.contabilizar!(evento:, origen:, articulo:, fecha:, actor:, lineas:, politica:)
      raise Error, 'Se requiere una transacción y un actor autenticado.' unless
        ActiveRecord::Base.connection.transaction_open? && actor&.persisted?
      PeriodoFiscal.with_open_period_for!(fecha)
      filas = lineas.reject { |_, _, importe, _| importe.to_d.zero? }.map.with_index do |(cuenta, lado, importe, rol), i|
        valor = importe.to_d.round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe contable debe ser positivo.' unless valor.positive?
        { orden: i + 1, cuenta_contable_auxiliar_id: cuenta.id, cuenta_contable_control_id: cuenta.cuenta_control_id,
          valor_debito: lado == :debito ? valor : nil, valor_credito: lado == :credito ? valor : nil,
          cuenta_comun: true, rol_contable: rol, origen_type: origen.class.name, origen_id: origen.id,
          entidad_type: 'Articulo', entidad_id: articulo.id }
      end
      debito = filas.sum { |l| l[:valor_debito].to_d }
      credito = filas.sum { |l| l[:valor_credito].to_d }
      raise Error, 'El asiento de último costo no balancea.' unless debito.positive? && debito == credito
      identidad = { evento_key: evento, origen_type: origen.class.name, origen_id: origen.id, revision: 1 }
      propuesta = identidad.merge(plantilla_key: 'politica_ultimo_costo', plantilla_version: politica.version,
        fecha: fecha, lineas: filas, total_debito: debito, total_credito: credito)
      propuesta[:idempotency_key] = Contabilidad::AsientosAutomaticos::IdentidadEvento.clave(**identidad)
      propuesta[:fingerprint] = Contabilidad::AsientosAutomaticos::IdentidadEvento.fingerprint(propuesta)
      asiento = Contabilidad::AsientosAutomaticos::Persistidor.new.procesar(propuesta: propuesta,
        usuario_creador_id: actor.id, comentario: "Último costo: #{evento} ##{origen.id}")
      ContabilizacionAutomatica.find_by!(cabeza_asiento_contable_id: asiento.id)
    end

  end
end
