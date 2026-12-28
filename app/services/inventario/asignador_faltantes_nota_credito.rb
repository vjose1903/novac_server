require 'bigdecimal'
require 'set'

module Inventario
  class AsignadorFaltantesNotaCredito
    class Error < StandardError; end

    PAYLOAD_KEY = :asignaciones_faltantes
    WRITER_HABILITADO = PoliticaFaltantes::HABILITADA
    WRITER_REGULARIZADO_HABILITADO = PoliticaFaltantes::HABILITADA
    EVENTO_REVERSA_REGULARIZACION_KEY = 'nota_credito_reversion_regularizacion_faltante'.freeze

    def self.operativa?
      Inventario::SalidaValorizada::CAPTURA_FALTANTES_CERO_HABILITADA &&
        AsignacionRegularizacionFaltante::REGULARIZACION_FALTANTES_HABILITADA &&
        WRITER_HABILITADO && WRITER_REGULARIZADO_HABILITADO &&
        AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA
    end

    def self.requiere_asignacion?(detalle_factura)
      detalle_factura.present? && FaltanteInventarioValorizado.where(
        tipo: 'faltante', origen_type: 'CabeceraFactura', origen_id: detalle_factura.cabecera_factura_id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle_factura.id
      ).exists?
    end

    def prevalidar_nota!(nota:, payload_por_detalle:)
      detalles = nota.detalles_facturas_notas.includes(:articulo, detalle_factura: :cabecera_factura).order(:id).to_a
      raise Error, 'La nota no tiene líneas persistidas para validar sus faltantes.' if detalles.empty?

      detalle_ids = detalles.map(&:detalle_factura_id)
      extras = payload_por_detalle.keys.map(&:to_i) - detalle_ids
      raise Error, 'El payload contiene asignaciones para líneas que no pertenecen a la nota.' if extras.any?

      tiene_faltantes = detalles.any? { |detalle| self.class.requiere_asignacion?(detalle.detalle_factura) }
      if !tiene_faltantes && payload_por_detalle.blank?
        return detalles.to_h { |detalle| [detalle.id, nil] }
      end
      validar_nota_normal!(nota)
      raise Error, 'Las asignaciones de faltantes solo admiten una nota de crédito normal.' unless self.class.operativa?

      planes = detalles.each_with_object({}) do |detalle, result|
        payload = payload_por_detalle[detalle.detalle_factura_id.to_i]
        result[detalle.id] = plan_linea!(nota: nota, detalle: detalle, payload: payload)
      end

      planes
    end

    # Isolated original allocation writer for a regularized portion. It is not
    # called by Nota/API/UI and remains independently gated until the full NC
    # posting and cancellation lifecycle is approved.
    def asignar_regularizacion!(nota:, detalle:, faltante:, regularizacion:, cantidad_base:, actor:, request_key:)
      unless WRITER_REGULARIZADO_HABILITADO && AsignacionFaltanteNotaCredito::ASIGNACION_REGULARIZADA_HABILITADA
        raise Error, 'La asignación NC de una regularización sigue cerrada hasta completar el flujo integral.'
      end

      cantidad = decimal_cantidad!(cantidad_base)
      clave = request_key.to_s.strip
      raise Error, 'La clave idempotente es obligatoria y debe permitir los sufijos del ledger.' if clave.empty? || clave.length > 116
      raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?

      ejecutar_contexto_asignacion_regularizada(actor) do
        ActiveRecord::Base.transaction do
          Inventario::Ledger.lock!
          nota_bloqueada = Nota.lock.find(nota.id)
          detalle_bloqueado = DetalleFacturaNota.lock.find(detalle.id)
          faltante_bloqueado = FaltanteInventarioValorizado.lock.find(faltante.id)
          regularizacion_bloqueada = AsignacionRegularizacionFaltante.lock.find(regularizacion.id)
          articulo = Articulo.lock.find(faltante_bloqueado.articulo_id)
          existente = AsignacionFaltanteNotaCredito.lock.find_by(request_key: clave)
          if existente&.estado == 'sellada'
            snapshots = snapshots_asignacion_regularizada(existente)
            importes = { valor_wac: existente.valor_wac_snapshot.to_d,
              valor_cogs: existente.valor_funcional_cogs_snapshot.to_d }
            fingerprint = fingerprint_asignacion_regularizada(nota: nota_bloqueada,
              detalle: detalle_bloqueado, faltante: faltante_bloqueado,
              regularizacion: regularizacion_bloqueada, cantidad: cantidad,
              actor: actor, importes: importes, snapshots: snapshots)
            raise Error, 'La clave idempotente ya se usó con otro contenido.' unless existente.request_fingerprint == fingerprint
            raise Error, 'La asignación sellada no coincide con sus movimientos y referencias solicitadas.' unless
              asignacion_regularizada_exacta?(existente, nota: nota_bloqueada, detalle: detalle_bloqueado,
                faltante: faltante_bloqueado, regularizacion: regularizacion_bloqueada,
                cantidad: cantidad, importes: importes)
            next existente
          end

          # A pending replay is looked up before capacity/reversal checks. It
          # may continue only after proving that no physical or WAC effect exists.
          if existente
            raise Error, 'La clave idempotente ya se usó con otro contenido.' unless existente.tipo == 'asignacion' &&
              existente.segmento == 'regularizado' && existente.nota_id == nota_bloqueada.id &&
              existente.detalle_factura_nota_id == detalle_bloqueado.id &&
              existente.faltante_inventario_valorizado_id == faltante_bloqueado.id &&
              existente.asignacion_regularizacion_faltante_id == regularizacion_bloqueada.id &&
              existente.cantidad_base.to_d == cantidad
            raise Error, 'La asignación pendiente ya tiene efectos; no se permite reanudar un movimiento parcial.' if
              efectos_asignacion_regularizada?(existente)
          end

          validar_regularizacion_elegible!(regularizacion_bloqueada, faltante_bloqueado)
          validar_asignacion_regularizada!(nota: nota_bloqueada, detalle: detalle_bloqueado,
            faltante: faltante_bloqueado, regularizacion: regularizacion_bloqueada,
            articulo: articulo, cantidad: cantidad, actor: actor)
          snapshots = snapshots_contables_regularizacion!(regularizacion_bloqueada)
          importes = importes_asignacion_regularizada!(regularizacion_bloqueada, cantidad, exclude: existente)
          fingerprint = fingerprint_asignacion_regularizada(nota: nota_bloqueada,
            detalle: detalle_bloqueado, faltante: faltante_bloqueado,
            regularizacion: regularizacion_bloqueada, cantidad: cantidad,
            actor: actor, importes: importes, snapshots: snapshots)

          if existente
            raise Error, 'La clave idempotente ya se usó con otro contenido.' unless existente.request_fingerprint == fingerprint
            raise Error, 'La fila pendiente no coincide exactamente con la solicitud y sus snapshots.' unless
              snapshot_pendiente_regularizado_coherente?(existente, nota: nota_bloqueada, detalle: detalle_bloqueado,
                faltante: faltante_bloqueado, regularizacion: regularizacion_bloqueada, cantidad: cantidad,
                importes: importes, snapshots: snapshots, actor: actor, fingerprint: fingerprint)
          else
            validar_capacidad_regularizada!(regularizacion_bloqueada, cantidad)
            PeriodoFiscal.with_open_period_for!(nota_bloqueada.fecha_equivalente.to_date)
            existente = crear_asignacion_regularizada_pendiente!(nota: nota_bloqueada,
              detalle: detalle_bloqueado, faltante: faltante_bloqueado, regularizacion: regularizacion_bloqueada,
              cantidad: cantidad, importes: importes, snapshots: snapshots, actor: actor,
              clave: clave, fingerprint: fingerprint)
          end

          validar_capacidad_regularizada!(regularizacion_bloqueada, cantidad, actual: existente)
          PeriodoFiscal.with_open_period_for!(nota_bloqueada.fecha_equivalente.to_date)
          fisico = registrar_fisico_regularizado!(nota: nota_bloqueada, detalle: detalle_bloqueado,
            asignacion: existente, actor: actor, request_key: "#{clave}:fisico")
          wac = registrar_wac_regularizado!(nota: nota_bloqueada, detalle: detalle_bloqueado,
            asignacion: existente, actor: actor, request_key: "#{clave}:wac")

          existente.assign_attributes(movimiento_fisico: fisico, movimiento_wac: wac, estado: 'sellada')
          existente.save!
          raise Error, 'La asignación no quedó sellada con los movimientos físico y WAC exactos.' unless
            asignacion_regularizada_exacta?(existente, nota: nota_bloqueada, detalle: detalle_bloqueado,
              faltante: faltante_bloqueado, regularizacion: regularizacion_bloqueada,
              cantidad: cantidad, importes: importes)

          existente
        end
      end
    rescue LedgerValorizado::Error, UltimoCosto::Error, MovimientoFisico::Error, ActiveRecord::RecordInvalid,
      PeriodoFiscal::PeriodoCerradoError, ActiveRecord::RecordNotFound, Inventario::Ledger::Error => error
      raise Error, error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
    end

    # Isolated writer for the regularized segment only. It deliberately has no
    # caller from Nota while the vertical remains gated.
    def revertir_regularizacion_parcial!(nota:, asignacion_nc:, actor:, fecha_efectiva:, request_key:, batch_sibling_ids: [])
      unless WRITER_HABILITADO && ReversionAsignacionRegularizacionFaltante::HABILITADA
        raise Error, 'La reversa parcial de faltantes sigue cerrada hasta completar QA del flujo de NC.'
      end

      fecha = fecha_efectiva.to_date
      clave = request_key.to_s.strip
      raise Error, 'La clave idempotente de reversa es obligatoria y debe permitir los sufijos de ledger.' if clave.empty? || clave.length > 116
      raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
      raise Error, 'La reversa de inventario debe ejecutarse dentro de la misma transacción que anula y revierte el asiento de la nota.' unless
        ActiveRecord::Base.connection.transaction_open?

      ejecutar_contexto_reversion(actor) do
        ActiveRecord::Base.transaction do
          Inventario::Ledger.lock!
          nota = Nota.lock.find(nota.id)
          detalle = DetalleFacturaNota.lock.find(asignacion_nc.detalle_factura_nota_id)
          asignacion = AsignacionFaltanteNotaCredito.lock.find(asignacion_nc.id)
          regularizacion = AsignacionRegularizacionFaltante.lock.find(asignacion.asignacion_regularizacion_faltante_id)
          faltante = FaltanteInventarioValorizado.lock.find(regularizacion.faltante_inventario_valorizado_id)
          articulo = Articulo.lock.find(faltante.articulo_id)
          wac_original = MovimientoInventarioValorizado.lock.find(asignacion.movimiento_wac_id)
          fisico_original = MovimientosInventario.lock.find(asignacion.movimiento_fisico_id)

          fingerprint = Inventario::Ledger.fingerprint(
            evento: EVENTO_REVERSA_REGULARIZACION_KEY, nota_id: nota.id,
            asignacion_nc_id: asignacion.id, regularizacion_id: regularizacion.id,
            cantidad_base: asignacion.cantidad_base.to_d, fecha_nota_snapshot: asignacion.fecha_efectiva.to_date,
            fecha_efectiva: fecha, actor_id: actor.id,
            movimiento_fisico_origen_id: fisico_original.id, movimiento_wac_origen_id: wac_original.id,
            cuenta_inventario_id: asignacion.cuenta_contable_inventario_id,
            cuenta_cogs_id: asignacion.cuenta_contable_costo_ventas_id,
            valor_wac: asignacion.valor_wac_snapshot.to_d,
            valor_cogs: asignacion.valor_funcional_cogs_snapshot.to_d,
            contabilidad: asignacion.contabilidad_habilitada_snapshot
          )
          existente = ReversionAsignacionRegularizacionFaltante.lock.find_by(request_key: clave)
          if existente
            raise Error, 'La clave idempotente ya se usó con otro contenido.' unless existente.request_fingerprint == fingerprint
            if existente.estado == 'sellada' && existente.exacta_para_asignacion_nc?(asignacion)
              next existente
            end
            raise Error, 'La reversa pendiente ya tiene efectos; no se permite reanudar una operación incompleta.' if efectos_parciales?(existente)
            raise Error, 'La fila pendiente no corresponde exactamente a la asignación solicitada.' unless
              snapshot_pendiente_coherente?(existente, nota: nota, detalle: detalle, asignacion_nc: asignacion,
                regularizacion: regularizacion, actor: actor, fecha: fecha, fingerprint: fingerprint)
          else
            validar_reversion_regularizada!(nota: nota, detalle: detalle, asignacion_nc: asignacion,
              regularizacion: regularizacion, faltante: faltante, articulo: articulo,
              wac_original: wac_original, fisico_original: fisico_original, actor: actor, fecha: fecha,
              batch_sibling_ids: batch_sibling_ids)
            PeriodoFiscal.with_open_period_for!(fecha)
            existente = crear_reversion_pendiente!(nota: nota, detalle: detalle, asignacion_nc: asignacion,
              regularizacion: regularizacion, actor: actor, fecha: fecha, clave: clave, fingerprint: fingerprint)
          end

          if existente.estado == 'pendiente'
            validar_reversion_regularizada!(nota: nota, detalle: detalle, asignacion_nc: asignacion,
              regularizacion: regularizacion, faltante: faltante, articulo: articulo,
              wac_original: wac_original, fisico_original: fisico_original, actor: actor, fecha: fecha,
              reversion_actual: existente, batch_sibling_ids: batch_sibling_ids)
            PeriodoFiscal.with_open_period_for!(fecha)
          end

          posting, asiento = if existente.contabilidad_habilitada_snapshot
            evidencia_posting_reversa_nota!(nota: nota, asignacion_nc: asignacion)
          end

          fisico = registrar_reversion_fisica_parcial!(nota: nota, detalle: detalle, articulo: articulo,
            reversion: existente, actor: actor, request_key: "#{clave}:fisico", fecha: fecha)
          wac = registrar_reversion_wac_parcial!(nota: nota, detalle: detalle, asignacion_nc: asignacion,
            reversion: existente, actor: actor, request_key: "#{clave}:wac", fecha: fecha)

          existente.assign_attributes(movimiento_fisico: fisico, movimiento_wac: wac,
            contabilizacion_automatica: posting, cabeza_asiento_contable: asiento, estado: 'sellada')
          existente.save!
          raise Error, 'La reversa parcial no quedó sellada con todas sus referencias históricas.' unless existente.exacta_para_asignacion_nc?(asignacion)

          existente
        end
      end
    rescue PeriodoFiscal::PeriodoCerradoError, LedgerValorizado::Error, MovimientoFisico::Error,
      Contabilidad::AsientosAutomaticos::ReglaIncompletaError,
      Contabilidad::AsientosAutomaticos::CuentaNoResueltaError,
      Contabilidad::AsientosAutomaticos::AsientoDesbalanceadoError,
      Contabilidad::AsientosAutomaticos::ErrorPersistencia, ActiveRecord::RecordInvalid,
      ActiveRecord::RecordNotFound, Inventario::Ledger::Error => error
      raise Error, error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
    end

    def procesar_linea!(nota:, detalle:, segmentos:, actor:, request_key_prefix:)
      raise Error, 'La escritura de asignaciones de NC a faltantes sigue cerrada hasta completar posting y anulación exacta.' unless WRITER_HABILITADO

      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        # When the writer is enabled, resolve the request key before capacity checks:
        # same key+fingerprint replays the committed result; same key with a changed
        # fingerprint is a conflict. QA must cover both cases and pending partial rows.
        plan = plan_linea!(nota: nota, detalle: detalle, payload: segmentos)
        raise Error, 'La línea no requiere asignación de faltantes.' unless plan

        plan.map.with_index do |tramo, index|
          case tramo.fetch(:segmento)
          when 'pendiente_no_entregado'
            asignacion = crear_asignacion!(nota: nota, detalle: detalle, faltante: tramo.fetch(:faltante), tramo: tramo,
              actor: actor, movimiento_fisico: nil, movimiento_wac: nil, valor_wac: BigDecimal('0'),
              request_key: "#{request_key_prefix}:#{index}")
            UltimoCosto.nota_pendiente!(asignacion: asignacion, actor: actor) if
              tramo.fetch(:faltante).politica_snapshot == 'permitir_con_ultimo_costo'
            asignacion
          when 'cubierto_wac'
            fisico = registrar_fisico!(nota: nota, detalle: detalle, cantidad: tramo.fetch(:cantidad), actor: actor,
              request_key: "#{request_key_prefix}:#{index}:fisico", reversa_de: nil)
            wac = registrar_wac_cubierto!(nota: nota, detalle: detalle, tramo: tramo, actor: actor,
              request_key: "#{request_key_prefix}:#{index}:wac")
            crear_asignacion!(nota: nota, detalle: detalle, faltante: tramo.fetch(:faltante), tramo: tramo,
              actor: actor, movimiento_fisico: fisico, movimiento_wac: wac, valor_wac: wac.valor_funcional,
              request_key: "#{request_key_prefix}:#{index}")
          when 'regularizado'
            asignar_regularizacion!(nota: nota, detalle: detalle, faltante: tramo.fetch(:faltante),
              regularizacion: tramo.fetch(:regularizacion), cantidad_base: tramo.fetch(:cantidad),
              actor: actor, request_key: "#{request_key_prefix}:#{index}")
          else
            raise Error, 'El segmento de asignación no está soportado.'
          end
        end
      end
    rescue LedgerValorizado::Error, MovimientoFisico::Error, ActiveRecord::RecordInvalid,
           PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def ejecutar_contexto_asignacion_regularizada(actor)
      usuario_previo = Thread.current[:current_user]
      contexto_previo = Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY]
      lock_previo = Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY]
      Thread.current[:current_user] = actor.attributes if usuario_previo.blank?
      Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] = true
      Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] = true
      yield
    ensure
      Thread.current[:current_user] = usuario_previo
      Thread.current[AsignacionFaltanteNotaCredito::CONTEXTO_OPERATIVO_KEY] = contexto_previo
      Thread.current[AsignacionFaltanteNotaCredito::LOCK_GLOBAL_KEY] = lock_previo
    end

    def validar_asignacion_regularizada!(nota:, detalle:, faltante:, regularizacion:, articulo:, cantidad:, actor:)
      validar_nota_normal!(nota)
      invoice_detail = detalle.detalle_factura
      invoice = invoice_detail&.cabecera_factura
      raise Error, 'La nota debe estar activa y la línea debe pertenecer a ella.' unless nota.estado? && detalle.factura_aplicada&.nota_id == nota.id
      raise Error, 'La factura fuente no coincide con el detalle del faltante.' unless
        invoice&.tipo.to_s.casecmp('venta').zero? && invoice_detail.id == faltante.origen_detalle_id &&
        faltante.origen_type == 'CabeceraFactura' && faltante.origen_id == invoice.id
      raise Error, 'La nota y el artículo no corresponden al faltante seleccionado.' unless
        detalle.articulo_id == faltante.articulo_id && articulo.id == faltante.articulo_id && MovimientoFisico.inventariable?(articulo)
      raise Error, 'La cantidad debe ser positiva, exacta en unidades base y no superar la línea devuelta.' unless
        cantidad.positive? && cantidad == cantidad.round(12, BigDecimal::ROUND_HALF_UP) &&
        cantidad <= detalle.cantidad_en_unidades.to_d && cantidad <= invoice_detail.cantidad_en_unidades.to_d
      raise Error, 'La fecha de NC es anterior a la regularización.' if nota.fecha_equivalente.to_date < regularizacion.fecha_efectiva.to_date
      raise Error, 'El snapshot contable del faltante debe estar definido y coincidir con la regularización.' unless
        [true, false].include?(faltante.contabilidad_habilitada_snapshot) &&
        faltante.contabilidad_habilitada_snapshot == regularizacion.contabilidad_habilitada_snapshot
      raise Error, 'La regularización ya fue revertida o su saldo no puede verificarse.' if regularizacion.reversa.present?
      raise Error, 'El actor no coincide con el usuario autenticado.' if
        Thread.current[:current_user].present? && Thread.current[:current_user]['id'].to_s != actor.id.to_s
    end

    def snapshots_contables_regularizacion!(regularizacion)
      return { contabilidad: false, cuenta_inventario_id: nil, cuenta_cogs_id: nil,
        cuenta_comun_inventario: nil, entidad_type_inventario: nil, entidad_id_inventario: nil,
        cuenta_comun_cogs: nil, entidad_type_cogs: nil, entidad_id_cogs: nil } unless regularizacion.contabilidad_habilitada_snapshot == true

      posting = regularizacion.contabilizacion_automatica
      journal = regularizacion.cabeza_asiento_contable
      unless posting&.persisted? && posting.procesada_historicamente? && journal&.persisted? &&
          journal.estado && journal.is_validated && posting.cabeza_asiento_contable_id == journal.id
        raise Error, 'La regularización no tiene un asiento histórico activo y validado.'
      end
      lines = journal.detalles_asientos_contables.where(
        origen_type: 'MovimientoInventarioValorizado', origen_id: regularizacion.movimiento_wac_id
      ).to_a
      inventory = lines.select { |line| line.rol_contable == 'inventario' && line.valor_credito.to_d.positive? && line.valor_debito.nil? }
      cogs = lines.select { |line| line.rol_contable == 'costo_ventas' && line.valor_debito.to_d.positive? && line.valor_credito.nil? }
      unless inventory.one? && cogs.one? && inventory.first.valor_credito.to_d.round(6) == cogs.first.valor_debito.to_d.round(6) &&
          lines.length == 2 && inventory.first.valor_credito.to_d.positive? && inventory.first.valor_debito.nil? &&
          cogs.first.valor_debito.to_d.positive? && cogs.first.valor_credito.nil? &&
          [true, false].include?(inventory.first.cuenta_comun) && [true, false].include?(cogs.first.cuenta_comun) &&
          inventory.first.cuenta_contable_auxiliar_id == regularizacion.cuenta_contable_inventario_id &&
          cogs.first.cuenta_contable_auxiliar_id == regularizacion.cuenta_contable_costo_ventas_id
        raise Error, 'El asiento fuente debe contener exactamente inventario acreedor y COGS deudor con cuentas históricas coincidentes.'
      end
      validar_cuenta_historica!(regularizacion.cuenta_contable_inventario, grupo: 1, nombre: 'inventario')
      validar_cuenta_historica!(regularizacion.cuenta_contable_costo_ventas, grupo: 5, nombre: 'COGS')

      {
        contabilidad: true,
        cuenta_inventario_id: regularizacion.cuenta_contable_inventario_id,
        cuenta_cogs_id: regularizacion.cuenta_contable_costo_ventas_id,
        cuenta_comun_inventario: inventory.first.cuenta_comun == true,
        entidad_type_inventario: inventory.first.entidad_type,
        entidad_id_inventario: inventory.first.entidad_id,
        cuenta_comun_cogs: cogs.first.cuenta_comun == true,
        entidad_type_cogs: cogs.first.entidad_type,
        entidad_id_cogs: cogs.first.entidad_id
      }
    end

    def importes_asignacion_regularizada!(regularizacion, cantidad, exclude: nil)
      raise Error, 'El movimiento WAC fuente debe tener cantidades y valores positivos.' unless
        regularizacion.cantidad_base.to_d.positive? && regularizacion.valor_wac_snapshot.to_d.positive?
      anteriores = AsignacionFaltanteNotaCredito.where(tipo: 'asignacion', segmento: 'regularizado',
        asignacion_regularizacion_faltante_id: regularizacion.id).order(:id).to_a
      anteriores.reject! { |row| row.id == exclude.id } if exclude&.persisted?
      cantidad_previa = 0.to_d
      valor_wac_previo = 0.to_d
      valor_cogs_previo = 0.to_d
      anteriores.each do |fila|
        activa = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(fila)
        raise Error, 'Existe una asignación pendiente o con reversa inconsistente para esta regularización.' if activa.nil?
        next if activa.zero?
        raise Error, 'Una asignación NC parcialmente revertida requiere soporte de prorrateo explícito.' unless activa == fila.cantidad_base.to_d

        cantidad_previa += activa
        valor_wac_previo += fila.valor_wac_snapshot.to_d
        valor_cogs_previo += fila.valor_funcional_cogs_snapshot.to_d
      end
      acumulada = cantidad_previa + cantidad
      raise Error, 'La cantidad excede el saldo regularizado todavía disponible.' if acumulada > regularizacion.cantidad_base.to_d
      objetivo_wac = (regularizacion.valor_wac_snapshot.to_d * acumulada / regularizacion.cantidad_base.to_d)
        .round(LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
      valor_wac = objetivo_wac - valor_wac_previo
      contabilidad = regularizacion.contabilidad_habilitada_snapshot == true
      if contabilidad
        objetivo_cogs = (regularizacion.valor_funcional_contable_snapshot.to_d * acumulada / regularizacion.cantidad_base.to_d)
          .round(6, BigDecimal::ROUND_HALF_UP)
        valor_cogs = objetivo_cogs - valor_cogs_previo
        raise Error, 'El tramo COGS redondea a cero; no se puede crear una línea contable vacía.' unless valor_cogs.positive?
      else
        valor_cogs = 0.to_d
      end
      raise Error, 'El tramo WAC redondea a cero; no se puede crear un movimiento valorizado vacío.' unless valor_wac.positive?
      { valor_wac: valor_wac, valor_cogs: valor_cogs }
    end

    def snapshots_asignacion_regularizada(row)
      {
        contabilidad: row.contabilidad_habilitada_snapshot,
        cuenta_inventario_id: row.cuenta_contable_inventario_id,
        cuenta_cogs_id: row.cuenta_contable_costo_ventas_id,
        cuenta_comun_inventario: row.cuenta_comun_inventario_snapshot,
        entidad_type_inventario: row.entidad_type_inventario_snapshot,
        entidad_id_inventario: row.entidad_id_inventario_snapshot,
        cuenta_comun_cogs: row.cuenta_comun_cogs_snapshot,
        entidad_type_cogs: row.entidad_type_cogs_snapshot,
        entidad_id_cogs: row.entidad_id_cogs_snapshot
      }
    end

    def fingerprint_asignacion_regularizada(nota:, detalle:, faltante:, regularizacion:, cantidad:, actor:, importes:, snapshots:)
      Inventario::Ledger.fingerprint(
        evento: 'nota_credito_asignacion_regularizacion_faltante', nota_id: nota.id,
        detalle_factura_nota_id: detalle.id, faltante_id: faltante.id,
        regularizacion_id: regularizacion.id, cantidad_base: cantidad,
        fecha_efectiva: nota.fecha_equivalente.to_date, actor_id: actor.id,
        valor_wac: importes.fetch(:valor_wac), valor_cogs: importes.fetch(:valor_cogs),
        inventario_id: snapshots.fetch(:cuenta_inventario_id), cogs_id: snapshots.fetch(:cuenta_cogs_id),
        dimensiones: snapshots
      )
    end

    def validar_capacidad_regularizada!(regularizacion, cantidad, actual: nil)
      rows = AsignacionFaltanteNotaCredito.where(tipo: 'asignacion', segmento: 'regularizado',
        asignacion_regularizacion_faltante_id: regularizacion.id).order(:id).lock.to_a
      cantidad_activa = 0.to_d
      rows.each do |row|
        next if actual&.id == row.id
        net = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(row)
        raise Error, 'La capacidad de regularización está indeterminada por una asignación pendiente/reversa.' if net.nil?
        cantidad_activa += net
      end
      cantidad_activa += actual.cantidad_base.to_d if actual
      raise Error, 'La asignación excede la cantidad regularizada disponible.' if cantidad_activa > regularizacion.cantidad_base.to_d
    end

    def crear_asignacion_regularizada_pendiente!(nota:, detalle:, faltante:, regularizacion:, cantidad:, importes:, snapshots:, actor:, clave:, fingerprint:)
      AsignacionFaltanteNotaCredito.create!(
        nota: nota, detalle_factura_nota: detalle, faltante_inventario_valorizado: faltante,
        asignacion_regularizacion_faltante: regularizacion, fecha_efectiva: nota.fecha_equivalente.to_date,
        tipo: 'asignacion', segmento: 'regularizado', estado: 'pendiente', cantidad_base: cantidad,
        movimiento_fisico: nil, movimiento_wac: nil, costo_unitario_wac_snapshot: regularizacion.movimiento_wac.costo_unitario_funcional,
        valor_wac_snapshot: importes.fetch(:valor_wac), valor_funcional_cogs_snapshot: importes.fetch(:valor_cogs),
        contabilidad_habilitada_snapshot: snapshots.fetch(:contabilidad),
        cuenta_contable_inventario_id: snapshots.fetch(:cuenta_inventario_id),
        cuenta_contable_costo_ventas_id: snapshots.fetch(:cuenta_cogs_id),
        cuenta_comun_inventario_snapshot: snapshots.fetch(:cuenta_comun_inventario),
        entidad_type_inventario_snapshot: snapshots.fetch(:entidad_type_inventario),
        entidad_id_inventario_snapshot: snapshots.fetch(:entidad_id_inventario),
        cuenta_comun_cogs_snapshot: snapshots.fetch(:cuenta_comun_cogs),
        entidad_type_cogs_snapshot: snapshots.fetch(:entidad_type_cogs),
        entidad_id_cogs_snapshot: snapshots.fetch(:entidad_id_cogs),
        request_key: clave, request_fingerprint: fingerprint, user: actor
      )
    end

    def registrar_fisico_regularizado!(nota:, detalle:, asignacion:, actor:, request_key:)
      fingerprint = Inventario::Idempotency.fingerprint(asignacion_id: asignacion.id,
        nota_id: nota.id, detalle_id: detalle.id, cantidad: asignacion.cantidad_base.to_d,
        fecha: nota.fecha_equivalente.to_date, evento: AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO)
      response = MovimientosInventario.movimientos_de_inventario(
        { 'articulo_id' => detalle.articulo_id, 'cantidad' => asignacion.cantidad_base,
          'cantidad_en_unidades' => asignacion.cantidad_base, 'medida' => detalle.articulo.medida || 'Unidad',
          'motivo' => "Devolución de tramo regularizado por NC ##{nota.id}" },
        '+', nota.fecha_equivalente, TiposNotas.get_tipo(nota.tipo_factura_id), nota,
        origen: nota, detalle_origen: detalle,
        evento: AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO,
        asignacion_faltante_nota_credito: asignacion,
        request_key: request_key, request_fingerprint: fingerprint
      )
      raise Error, response.get_msgs.to_a.join(' ') unless response.status_valid
      response.get_data
    end

    def registrar_wac_regularizado!(nota:, detalle:, asignacion:, actor:, request_key:)
      LedgerValorizado.registrar!(articulo: detalle.articulo, origen: nota, origen_detalle: detalle,
        direccion: 'entrada', tipo: AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO,
        fecha_efectiva: nota.fecha_equivalente.to_date, cantidad_base: asignacion.cantidad_base,
        costo_unitario_funcional: asignacion.costo_unitario_wac_snapshot,
        valor_funcional_snapshot: asignacion.valor_wac_snapshot,
        asignacion_faltante_nota_credito: asignacion, actor: actor, request_key: request_key).movimiento
    end

    def asignacion_regularizada_exacta?(row, nota:, detalle:, faltante:, regularizacion:, cantidad:, importes:)
      row.persisted? && row.estado == 'sellada' && row.tipo == 'asignacion' && row.segmento == 'regularizado' &&
        row.nota_id == nota.id && row.detalle_factura_nota_id == detalle.id &&
        row.faltante_inventario_valorizado_id == faltante.id && row.asignacion_regularizacion_faltante_id == regularizacion.id &&
        row.cantidad_base.to_d == cantidad && row.valor_wac_snapshot.to_d == importes.fetch(:valor_wac) &&
        row.valor_funcional_cogs_snapshot.to_d == importes.fetch(:valor_cogs) &&
        row.movimiento_fisico&.asignacion_faltante_nota_credito_id == row.id &&
        row.movimiento_fisico.evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
        row.movimiento_fisico.origen_type == 'Nota' && row.movimiento_fisico.origen_id == nota.id &&
        row.movimiento_fisico.origen_detalle_type == 'DetalleFacturaNota' && row.movimiento_fisico.origen_detalle_id == detalle.id &&
        row.movimiento_fisico.cantidad_en_unidades.to_d == cantidad && row.movimiento_fisico.reversa_de_id.nil? &&
        row.movimiento_fisico.fecha_efectiva&.to_date == nota.fecha_equivalente.to_date &&
        row.movimiento_wac&.asignacion_faltante_nota_credito_id == row.id &&
        row.movimiento_wac.tipo == AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO &&
        row.movimiento_wac.origen_type == 'Nota' && row.movimiento_wac.origen_id == nota.id &&
        row.movimiento_wac.origen_detalle_type == 'DetalleFacturaNota' && row.movimiento_wac.origen_detalle_id == detalle.id &&
        row.movimiento_wac.cantidad_base.to_d == cantidad && row.movimiento_wac.valor_funcional.to_d == importes.fetch(:valor_wac) &&
        row.movimiento_wac.costo_unitario_funcional.to_d == row.costo_unitario_wac_snapshot.to_d &&
        row.movimiento_wac.reversa_de_id.nil? && row.movimiento_wac.fecha_efectiva&.to_date == nota.fecha_equivalente.to_date
    end

    def snapshot_pendiente_regularizado_coherente?(row, nota:, detalle:, faltante:, regularizacion:, cantidad:, importes:, snapshots:, actor:, fingerprint:)
      row.persisted? && row.estado == 'pendiente' && row.tipo == 'asignacion' && row.segmento == 'regularizado' &&
        row.nota_id == nota.id && row.detalle_factura_nota_id == detalle.id && row.faltante_inventario_valorizado_id == faltante.id &&
        row.asignacion_regularizacion_faltante_id == regularizacion.id && row.cantidad_base.to_d == cantidad &&
        row.fecha_efectiva.to_date == nota.fecha_equivalente.to_date && row.user_id == actor.id &&
        row.request_fingerprint == fingerprint && row.valor_wac_snapshot.to_d == importes.fetch(:valor_wac) &&
        row.valor_funcional_cogs_snapshot.to_d == importes.fetch(:valor_cogs) &&
        row.costo_unitario_wac_snapshot.to_d == regularizacion.movimiento_wac.costo_unitario_funcional.to_d &&
        row.contabilidad_habilitada_snapshot == snapshots.fetch(:contabilidad) &&
        row.cuenta_contable_inventario_id == snapshots.fetch(:cuenta_inventario_id) &&
        row.cuenta_contable_costo_ventas_id == snapshots.fetch(:cuenta_cogs_id) &&
        row.cuenta_comun_inventario_snapshot == snapshots.fetch(:cuenta_comun_inventario) &&
        row.entidad_type_inventario_snapshot == snapshots.fetch(:entidad_type_inventario) &&
        row.entidad_id_inventario_snapshot == snapshots.fetch(:entidad_id_inventario) &&
        row.cuenta_comun_cogs_snapshot == snapshots.fetch(:cuenta_comun_cogs) &&
        row.entidad_type_cogs_snapshot == snapshots.fetch(:entidad_type_cogs) &&
        row.entidad_id_cogs_snapshot == snapshots.fetch(:entidad_id_cogs)
    end

    def efectos_asignacion_regularizada?(row)
      row.movimiento_fisico_id.present? || row.movimiento_wac_id.present? ||
        MovimientosInventario.exists?(asignacion_faltante_nota_credito_id: row.id) ||
        MovimientoInventarioValorizado.exists?(asignacion_faltante_nota_credito_id: row.id)
    end

    def validar_reversion_regularizada!(nota:, detalle:, asignacion_nc:, regularizacion:, faltante:, articulo:,
      wac_original:, fisico_original:, actor:, fecha:, reversion_actual: nil, batch_sibling_ids: [])
      validar_nota_normal!(nota)
      raise Error, 'Solo se admite una nota de crédito normal activa.' unless nota.estado? && asignacion_nc.nota_id == nota.id
      raise Error, 'La asignación debe ser un tramo regularizado de esta línea y nota.' unless
        asignacion_nc.tipo == 'asignacion' && asignacion_nc.segmento == 'regularizado' &&
        asignacion_nc.detalle_factura_nota_id == detalle.id &&
        asignacion_nc.asignacion_regularizacion_faltante_id == regularizacion.id &&
        asignacion_nc.faltante_inventario_valorizado_id == faltante.id
      parcial_existente = ReversionAsignacionRegularizacionFaltante.lock.find_by(
        asignacion_faltante_nota_credito_id: asignacion_nc.id
      )
      raise Error, 'La asignación ya tiene una reversa total o una reversa parcial diferente.' if
        asignacion_nc.reversa.present? || (parcial_existente.present? && parcial_existente.id != reversion_actual&.id)
      if reversion_actual
        raise Error, 'La reversa pendiente no corresponde a la única asignación parcial de esta NC.' unless
          parcial_existente&.id == reversion_actual.id && reversion_actual.estado == 'pendiente'
      else
        raise Error, 'La asignación de NC no conserva una capacidad exacta disponible.' unless
          ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(asignacion_nc) == asignacion_nc.cantidad_base.to_d
      end
      raise Error, 'La reversa debe usar fecha igual o posterior a la fecha histórica de la nota.' if fecha < asignacion_nc.fecha_efectiva.to_date
      raise Error, 'El actor no coincide con el usuario autenticado.' if
        Thread.current[:current_user].present? && Thread.current[:current_user]['id'].to_s != actor.id.to_s

      wac_asignacion = asignacion_nc.movimiento_wac
      fisico_asignacion = asignacion_nc.movimiento_fisico
      coherente = regularizacion.tipo == 'regularizacion' && regularizacion.reversa.blank? &&
        regularizacion.faltante_inventario_valorizado_id == faltante.id &&
        asignacion_nc.estado == 'sellada' && wac_asignacion&.persisted? && fisico_asignacion&.persisted? &&
        wac_original.id == asignacion_nc.movimiento_wac_id && wac_original.tipo == 'asignacion_faltante_regularizada' &&
        wac_original.asignacion_faltante_nota_credito_id == asignacion_nc.id &&
        wac_original.direccion == 'entrada' && wac_original.reverso.blank? &&
        wac_original.articulo_id == articulo.id && wac_original.origen_type == 'Nota' && wac_original.origen_id == nota.id &&
        wac_original.origen_detalle_type == 'DetalleFacturaNota' && wac_original.origen_detalle_id == detalle.id &&
        wac_original.cantidad_base.to_d == asignacion_nc.cantidad_base.to_d &&
        wac_original.costo_unitario_funcional.to_d == asignacion_nc.costo_unitario_wac_snapshot.to_d &&
        wac_original.valor_funcional.to_d == asignacion_nc.valor_wac_snapshot.to_d &&
        fisico_original.id == asignacion_nc.movimiento_fisico_id &&
        fisico_original.asignacion_faltante_nota_credito_id == asignacion_nc.id &&
        fisico_original.evento == AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO &&
        fisico_original.articulo_id == articulo.id && fisico_original.reversa.blank? &&
        fisico_original.origen_type == 'Nota' && fisico_original.origen_id == nota.id &&
        fisico_original.origen_detalle_type == 'DetalleFacturaNota' && fisico_original.origen_detalle_id == detalle.id &&
        fisico_original.cantidad_en_unidades.to_d == asignacion_nc.cantidad_base.to_d &&
        OperadoresMovimiento.return_operador(fisico_original.accion) == '+' &&
        faltante.articulo_id == articulo.id && faltante.contabilidad_habilitada_snapshot == asignacion_nc.contabilidad_habilitada_snapshot &&
        detalle.articulo_id == articulo.id && detalle.factura_aplicada&.nota_id == nota.id
      raise Error, 'La fuente física/WAC no coincide exactamente con la asignación NC regularizada activa.' unless coherente
      raise Error, 'La reversa excede el tramo físico/WAC regularizado.' if asignacion_nc.cantidad_base.to_d > regularizacion.cantidad_base.to_d
      raise Error, 'La asignación WAC o el importe GL histórico debe ser positivo.' unless
        asignacion_nc.valor_wac_snapshot.to_d.positive? &&
        (!asignacion_nc.contabilidad_habilitada_snapshot || asignacion_nc.valor_funcional_cogs_snapshot.to_d.positive?)
      raise Error, 'El snapshot de costo no coincide con el movimiento WAC original de la asignación NC.' unless
        asignacion_nc.costo_unitario_wac_snapshot.to_d == wac_original.costo_unitario_funcional.to_d

      raise Error, 'La nota debe seguir activa al iniciar su reversa.' unless nota.estado?
      if batch_sibling_ids.present?
        validar_sufijo_hermanos_regularizados!(articulo: articulo, movimiento_fisico: fisico_original,
          movimiento_wac: wac_original, asignacion_nc: asignacion_nc, sibling_ids: batch_sibling_ids)
      else
        validar_sin_movimientos_posteriores!(articulo: articulo, movimiento_fisico: fisico_original, movimiento_wac: wac_original)
      end

      validar_cuenta_historica!(asignacion_nc.cuenta_contable_inventario, grupo: 1, nombre: 'inventario') if asignacion_nc.contabilidad_habilitada_snapshot
      validar_cuenta_historica!(asignacion_nc.cuenta_contable_costo_ventas, grupo: 5, nombre: 'COGS') if asignacion_nc.contabilidad_habilitada_snapshot
    end

    def crear_reversion_pendiente!(nota:, detalle:, asignacion_nc:, regularizacion:, actor:, fecha:, clave:, fingerprint:)
      ReversionAsignacionRegularizacionFaltante.create!(
        asignacion_regularizacion_faltante: regularizacion,
        asignacion_faltante_nota_credito: asignacion_nc,
        cantidad_base: asignacion_nc.cantidad_base,
        fecha_nota_snapshot: asignacion_nc.fecha_efectiva.to_date, fecha_efectiva: fecha,
        costo_unitario_funcional_snapshot: regularizacion.costo_unitario_funcional_snapshot,
        valor_wac_snapshot: asignacion_nc.valor_wac_snapshot,
        valor_funcional_cogs_snapshot: asignacion_nc.valor_funcional_cogs_snapshot,
        contabilidad_habilitada_snapshot: asignacion_nc.contabilidad_habilitada_snapshot,
        cuenta_contable_inventario: asignacion_nc.cuenta_contable_inventario,
        cuenta_contable_costo_ventas: asignacion_nc.cuenta_contable_costo_ventas,
        cuenta_comun_inventario_snapshot: asignacion_nc.cuenta_comun_inventario_snapshot,
        entidad_type_inventario_snapshot: asignacion_nc.entidad_type_inventario_snapshot,
        entidad_id_inventario_snapshot: asignacion_nc.entidad_id_inventario_snapshot,
        cuenta_comun_cogs_snapshot: asignacion_nc.cuenta_comun_cogs_snapshot,
        entidad_type_cogs_snapshot: asignacion_nc.entidad_type_cogs_snapshot,
        entidad_id_cogs_snapshot: asignacion_nc.entidad_id_cogs_snapshot,
        estado: 'pendiente', request_key: clave, request_fingerprint: fingerprint, user: actor
      )
    end

    def snapshot_pendiente_coherente?(reversion, nota:, detalle:, asignacion_nc:, regularizacion:, actor:, fecha:, fingerprint:)
      reversion.persisted? && reversion.estado == 'pendiente' &&
        reversion.asignacion_regularizacion_faltante_id == regularizacion.id &&
        reversion.asignacion_faltante_nota_credito_id == asignacion_nc.id &&
        reversion.nota_id == nota.id && reversion.detalle_factura_nota_id == detalle.id &&
        reversion.faltante_inventario_valorizado_id == asignacion_nc.faltante_inventario_valorizado_id &&
        reversion.segmento == 'regularizado' && reversion.cantidad_base.to_d == asignacion_nc.cantidad_base.to_d &&
        reversion.fecha_nota_snapshot.to_date == asignacion_nc.fecha_efectiva.to_date &&
        reversion.fecha_efectiva.to_date == fecha && reversion.user_id == actor.id &&
        reversion.request_fingerprint == fingerprint && reversion.cuenta_contable_inventario_id == asignacion_nc.cuenta_contable_inventario_id &&
        reversion.cuenta_contable_costo_ventas_id == asignacion_nc.cuenta_contable_costo_ventas_id &&
        reversion.cuenta_comun_inventario_snapshot == asignacion_nc.cuenta_comun_inventario_snapshot &&
        reversion.entidad_type_inventario_snapshot == asignacion_nc.entidad_type_inventario_snapshot &&
        reversion.entidad_id_inventario_snapshot == asignacion_nc.entidad_id_inventario_snapshot &&
        reversion.cuenta_comun_cogs_snapshot == asignacion_nc.cuenta_comun_cogs_snapshot &&
        reversion.entidad_type_cogs_snapshot == asignacion_nc.entidad_type_cogs_snapshot &&
        reversion.entidad_id_cogs_snapshot == asignacion_nc.entidad_id_cogs_snapshot
    end

    def efectos_parciales?(reversion)
      reversion.movimiento_fisico_id.present? || reversion.movimiento_wac_id.present? ||
        reversion.contabilizacion_automatica_id.present? || reversion.cabeza_asiento_contable_id.present? ||
        MovimientosInventario.exists?(reversion_asignacion_regularizacion_faltante_id: reversion.id) ||
        MovimientoInventarioValorizado.exists?(reversion_asignacion_regularizacion_faltante_id: reversion.id) ||
        ContabilizacionAutomatica.exists?(evento_key: EVENTO_REVERSA_REGULARIZACION_KEY,
          origen_type: 'ReversionAsignacionRegularizacionFaltante', origen_id: reversion.id)
    end

    def registrar_reversion_fisica_parcial!(nota:, detalle:, articulo:, reversion:, actor:, request_key:, fecha:)
      fingerprint = Inventario::Idempotency.fingerprint(reversion_id: reversion.id, nota_id: nota.id,
        detalle_id: detalle.id, articulo_id: articulo.id, cantidad: reversion.cantidad_base.to_d,
        fecha_efectiva: fecha, evento: 'regularizacion_faltante_reversa_parcial')
      response = MovimientosInventario.movimientos_de_inventario(
        { 'articulo_id' => articulo.id, 'cantidad' => reversion.cantidad_base,
          'cantidad_en_unidades' => reversion.cantidad_base, 'medida' => articulo.medida || 'Unidad',
          'motivo' => "Reversa parcial de regularización por nota ##{nota.id}" },
        '-', fecha.strftime('%d/%m/%Y'), 'movimiento', nota,
        origen: nota, detalle_origen: detalle, evento: 'regularizacion_faltante_reversa_parcial',
        request_key: request_key, request_fingerprint: fingerprint,
        reversion_asignacion_regularizacion_faltante: reversion
      )
      raise Error, response.get_msgs.to_a.join(' ').presence || 'No se pudo registrar la salida física compensatoria.' unless response.status_valid

      response.get_data
    end

    def registrar_reversion_wac_parcial!(nota:, detalle:, asignacion_nc:, reversion:, actor:, request_key:, fecha:)
      original = asignacion_nc.movimiento_wac
      LedgerValorizado.registrar!(
        articulo: detalle.articulo, origen: original.origen, origen_detalle: original.origen_detalle,
        direccion: 'salida', tipo: 'reversa_parcial_regularizacion', fecha_efectiva: fecha,
        cantidad_base: reversion.cantidad_base, costo_unitario_funcional: reversion.costo_unitario_funcional_snapshot,
        valor_funcional_snapshot: reversion.valor_wac_snapshot,
        reversion_asignacion_regularizacion_faltante: reversion,
        actor: actor, request_key: request_key
      ).movimiento
    end

    def evidencia_posting_reversa_nota!(nota:, asignacion_nc:)
      reversal = ContabilizacionAutomatica.find_by!(evento_key: 'nota_credito_venta_reversion', origen_type: 'Nota',
        origen_id: nota.id, revision: 1, estado: 'procesada')
      reversal_journal = reversal.cabeza_asiento_contable
      raise Error, 'El asiento inverso de la nota no contiene la inversión exacta de inventario/COGS de esta asignación.' unless
        ReversionAsignacionRegularizacionFaltante.posting_reversa_nota_exacta?(asignacion_nc, reversal)

      [reversal, reversal_journal]
    rescue ActiveRecord::RecordNotFound
      raise Error, 'Debe existir el asiento inverso ya procesado de NotaCreditoVenta antes de sellar la reversa de inventario.'
    end

    def validar_sin_movimientos_posteriores!(articulo:, movimiento_fisico:, movimiento_wac:)
      fisico_posterior = MovimientosInventario.where(articulo_id: articulo.id)
        .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id > :id)',
          fecha: movimiento_fisico.fecha_efectiva.to_date, id: movimiento_fisico.id).exists?
      wac_posterior = MovimientoInventarioValorizado.where(articulo_id: articulo.id)
        .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id > :id)',
          fecha: movimiento_wac.fecha_efectiva.to_date, id: movimiento_wac.id).exists?
      raise Error, 'No se puede anular el tramo: existen movimientos físicos o WAC posteriores que impiden probar una reversa exacta.' if fisico_posterior || wac_posterior
    end

    def validar_sufijo_hermanos_regularizados!(articulo:, movimiento_fisico:, movimiento_wac:, asignacion_nc:, sibling_ids:)
      siblings = AsignacionFaltanteNotaCredito.where(id: sibling_ids, tipo: 'asignacion', estado: 'sellada')
        .includes(:movimiento_fisico, :movimiento_wac, :reversion_regularizacion_parcial).lock.to_a
      raise Error, 'El lote de hermanos cambió o contiene asignaciones inválidas.' unless
        siblings.map(&:id).sort == Array(sibling_ids).map(&:to_i).uniq.sort &&
        siblings.all? { |row| row.nota_id == asignacion_nc.nota_id &&
          row.segmento.in?(%w[cubierto_wac regularizado]) &&
          row.faltante_inventario_valorizado.articulo_id == articulo.id }

      ids_fisicos = siblings.map(&:movimiento_fisico_id).compact.to_set
      ids_wac = siblings.map(&:movimiento_wac_id).compact.to_set
      actuales = siblings.index_by(&:id)
      later_physical = MovimientosInventario.where(articulo_id: articulo.id)
        .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id > :id)',
          fecha: movimiento_fisico.fecha_efectiva.to_date, id: movimiento_fisico.id).order(:id).lock.to_a
      later_wac = MovimientoInventarioValorizado.where(articulo_id: articulo.id)
        .where('fecha_efectiva > :fecha OR (fecha_efectiva = :fecha AND id > :id)',
          fecha: movimiento_wac.fecha_efectiva.to_date, id: movimiento_wac.id).order(:id).lock.to_a

      physical_ok = later_physical.all? do |row|
        if ids_fisicos.include?(row.id)
          sibling = actuales.values.find { |item| item.movimiento_fisico_id == row.id }
          sibling && movimiento_fisico_hermano_exacto?(sibling, row)
        else
          reversa_fisica_hermana_exacta?(row, siblings, ids_fisicos)
        end
      end
      wac_ok = later_wac.all? do |row|
        if ids_wac.include?(row.id)
          sibling = actuales.values.find { |item| item.movimiento_wac_id == row.id }
          sibling && movimiento_wac_hermano_exacto?(sibling, row)
        else
          reversa_wac_hermana_exacta?(row, siblings, ids_wac)
        end
      end
      raise Error, 'El sufijo tiene movimientos posteriores/intercalados que no son fuentes o reversas exactas del mismo lote.' unless physical_ok && wac_ok
    end

    def movimiento_fisico_hermano_exacto?(asignacion, movimiento)
      evento = asignacion.segmento == 'regularizado' ? AsignacionFaltanteNotaCredito::EVENTO_FISICO_REGULARIZADO : 'nota_credito_devolucion'
      movimiento.evento == evento &&
        movimiento.asignacion_faltante_nota_credito_id == asignacion.id &&
        movimiento.origen_type == 'Nota' && movimiento.origen_id == asignacion.nota_id &&
        movimiento.origen_detalle_type == 'DetalleFacturaNota' && movimiento.origen_detalle_id == asignacion.detalle_factura_nota_id &&
        OperadoresMovimiento.return_operador(movimiento.accion) == '+' && movimiento.reversa.blank? &&
        movimiento.articulo_id == asignacion.faltante_inventario_valorizado.articulo_id &&
        movimiento.cantidad_en_unidades.to_d == asignacion.cantidad_base.to_d
    end

    def movimiento_wac_hermano_exacto?(asignacion, movimiento)
      tipo = asignacion.segmento == 'regularizado' ? AsignacionFaltanteNotaCredito::TIPO_WAC_REGULARIZADO : 'devolucion_venta'
      movimiento.tipo == tipo && movimiento.direccion == 'entrada' &&
        (asignacion.segmento != 'regularizado' || movimiento.asignacion_faltante_nota_credito_id == asignacion.id) &&
        movimiento.origen_type == 'Nota' && movimiento.origen_id == asignacion.nota_id &&
        movimiento.origen_detalle_type == 'DetalleFacturaNota' && movimiento.origen_detalle_id == asignacion.detalle_factura_nota_id &&
        movimiento.articulo_id == asignacion.faltante_inventario_valorizado.articulo_id && movimiento.reverso.blank? &&
        movimiento.cantidad_base.to_d == asignacion.cantidad_base.to_d &&
        movimiento.valor_funcional.to_d == asignacion.valor_wac_snapshot.to_d
    end

    def reversa_fisica_hermana_exacta?(movimiento, siblings, ids_fisicos)
      sibling = siblings.find { |row| row.movimiento_fisico_id == movimiento.reversa_de_id ||
        row.reversion_regularizacion_parcial&.movimiento_fisico_id == movimiento.id }
      reversal = sibling&.reversion_regularizacion_parcial
      movement_source = sibling&.movimiento_fisico
      if reversal&.estado == 'sellada'
        reversal.exacta_para_asignacion_nc?(sibling)
      else
        expected_event = sibling&.segmento == 'regularizado' ? 'regularizacion_faltante_reversa_parcial' : 'nota_credito_anulacion'
        sibling && movement_source && ids_fisicos.include?(movement_source.id) &&
          movimiento.evento == expected_event && movimiento.reversa_de_id == movement_source.id &&
          OperadoresMovimiento.return_operador(movimiento.accion) == '-' &&
          movimiento.articulo_id == movement_source.articulo_id &&
          movimiento.cantidad_en_unidades.to_d == movement_source.cantidad_en_unidades.to_d &&
          movimiento.origen_type == 'Nota' && movimiento.origen_id == sibling.nota_id &&
          movimiento.origen_detalle_type == 'DetalleFacturaNota' && movimiento.origen_detalle_id == sibling.detalle_factura_nota_id
      end
    end

    def reversa_wac_hermana_exacta?(movimiento, siblings, ids_wac)
      sibling = siblings.find { |row| row.movimiento_wac_id == movimiento.reversa_de_id ||
        row.reversion_regularizacion_parcial&.movimiento_wac_id == movimiento.id }
      reversal = sibling&.reversion_regularizacion_parcial
      return reversal.exacta_para_asignacion_nc?(sibling) if reversal&.estado == 'sellada'

      source = sibling&.movimiento_wac
      movimiento.tipo == 'reversa' && source && ids_wac.include?(source.id) &&
        movimiento.reversa_de_id == source.id && LedgerValorizado.reversa_exacta?(source, movimiento)
    end

    def validar_cuenta_historica!(cuenta, grupo:, nombre:)
      control = cuenta&.cuenta_control
      unless cuenta&.estado? && cuenta.is_control == false && control&.estado? && control.is_control == true &&
          cuenta.cuenta_control_id == control.id && cuenta.grupo_cuenta&.grupo.to_i == grupo &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id
        raise Error, "La cuenta histórica de #{nombre} no existe, está inactiva o no pertenece al grupo #{grupo}."
      end
    end

    def ejecutar_contexto_reversion(actor)
      usuario_previo = Thread.current[:current_user]
      contexto_previo = Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY]
      lock_previo = Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY]
      Thread.current[:current_user] = actor.attributes if usuario_previo.blank?
      Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] = true
      Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] = true
      yield
    ensure
      Thread.current[:current_user] = usuario_previo
      Thread.current[ReversionAsignacionRegularizacionFaltante::CONTEXTO_OPERATIVO_KEY] = contexto_previo
      Thread.current[ReversionAsignacionRegularizacionFaltante::LOCK_GLOBAL_KEY] = lock_previo
    end

    def validar_nota_normal!(nota)
      credito_normal = TiposNotasId.credito&.to_i
      raise Error, 'La asignación de faltantes solo admite notas de crédito normales.' unless nota&.persisted? &&
        nota.tipo_factura_id.to_i == credito_normal && nota.serie.to_s != SerieFactura.electronica.to_s
    end

    def plan_linea!(nota:, detalle:, payload:)
      source = detalle.detalle_factura
      faltantes = FaltanteInventarioValorizado.where(
        tipo: 'faltante', origen_type: 'CabeceraFactura', origen_id: source&.cabecera_factura_id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: source&.id
      ).order(:id).lock.to_a
      return nil if faltantes.empty? && payload.blank?
      raise Error, 'El detalle de factura tiene más de un faltante origen; se requiere revisión.' if faltantes.length > 1
      raise Error, FaltanteInventarioValorizado::NOTA_CREDITO_BLOQUEADA_MESSAGE if faltantes.empty?
      if detalle.cantidad_en_unidades.to_d.zero? && payload.blank?
        return nil
      elsif detalle.cantidad_en_unidades.to_d.zero?
        raise Error, 'Una línea de ajuste de precio con cantidad cero no admite segmentos de faltantes.'
      end
      raise Error, 'La factura origen no tiene una salida WAC completa para el tramo cubierto.' unless faltantes.one?
      faltante = faltantes.first
      invoice = source&.cabecera_factura
      tiene_despachos = invoice&.is_adelantada? && invoice.evento_salida_factura_adelantada == 'al_conducir' ||
        (invoice && !invoice.is_adelantada? && AsignacionConduceFactura.exists?(detalle_factura_id: source.id))
      raise Error, 'La línea combina un faltante de inventario y despachos asignados; la separación entre ambos flujos aún no está soportada.' if tiene_despachos
      raise Error, 'Las asignaciones de faltante solo aceptan artículos inventariables.' unless MovimientoFisico.inventariable?(detalle.articulo)
      raise Error, 'El faltante original ya tiene una reversa pendiente o una identidad ambigua.' if faltante.reversas.any?(&:invalid?)
      raise Error, 'Las líneas de nota con faltante deben indicar todos sus segmentos.' unless payload.is_a?(Array) && payload.any?
      raise Error, 'La línea de nota debe tener unidades base positivas.' unless detalle.cantidad_en_unidades.to_d.positive? && source&.cantidad_en_unidades.to_d.positive?
      raise Error, 'La línea de nota ya tiene asignaciones de faltante; no se permite duplicar el payload.' if
        AsignacionFaltanteNotaCredito.where(nota_id: nota.id, detalle_factura_nota_id: detalle.id, tipo: 'asignacion').exists?

      segmentos = payload.map do |item|
        segmento = read(item, :segmento).to_s
        cantidad = decimal_cantidad!(read(item, :cantidad_base))
        regularizacion_id = read(item, :asignacion_regularizacion_faltante_id)
        regularizacion = regularizacion_id.present? ? AsignacionRegularizacionFaltante.lock.find_by(id: regularizacion_id) : nil
        raise Error, 'El segmento regularizado requiere seleccionar una asignación de regularización exacta.' if segmento == 'regularizado' && !regularizacion
        raise Error, 'Los otros segmentos no admiten una asignación de regularización.' if segmento != 'regularizado' && regularizacion_id.present?
        validar_regularizacion_elegible!(regularizacion, faltantes.first) if segmento == 'regularizado'
        if segmento == 'regularizado' && cantidad != regularizacion.cantidad_base.to_d
          raise Error, 'La devolución parcial de un tramo regularizado no está habilitada: primero debe implementarse una reversa física/WAC parcial append-only.'
        end
        { faltante: faltante, segmento: segmento, cantidad: cantidad, regularizacion: regularizacion }
      end
      raise Error, 'Cada segmento debe tener cantidad positiva.' unless segmentos.all? { |row| row[:cantidad].positive? }
      raise Error, 'No se puede mezclar más de un segmento de igual origen sin distinguir su clave idempotente.' unless
        segmentos.map { |row| [row[:segmento], row[:regularizacion]&.id] }.uniq.length == segmentos.length
      raise Error, 'La suma de los segmentos debe coincidir exactamente con las unidades devueltas de la línea.' unless
        segmentos.sum { |row| row[:cantidad] } == detalle.cantidad_en_unidades.to_d

      validar_capacidades!(nota: nota, detalle: detalle, faltante: faltante, segmentos: segmentos)
      segmentos
    end

    def validar_regularizacion_elegible!(regularizacion, faltante)
      # `valid?` is deliberately fail-closed while the regularization gate is
      # false. It has validations only (no writes/callback side effects), and
      # must run before any physical or WAC reversal is attempted.
      raise Error, 'La asignación de regularización no está activa.' unless
        regularizacion.persisted? && regularizacion.tipo == 'regularizacion' && regularizacion.reversa.blank?

      compra = regularizacion.movimiento_compra_valorizado
      fisico = regularizacion.movimiento_fisico
      wac = regularizacion.movimiento_wac
      fecha = regularizacion.fecha_efectiva&.to_date
      coherente = regularizacion.faltante_inventario_valorizado_id == faltante.id &&
        regularizacion.faltante_inventario_valorizado&.articulo_id == faltante.articulo_id &&
        compra&.persisted? && compra.tipo == 'compra' && compra.direccion == 'entrada' && compra.articulo_id == faltante.articulo_id &&
        fisico&.persisted? && fisico.reversa.blank? && fisico.articulo_id == faltante.articulo_id &&
        OperadoresMovimiento.return_operador(fisico.accion) == '-' && fisico.evento == 'regularizacion_faltante' &&
        fisico.cantidad_en_unidades.to_d == regularizacion.cantidad_base.to_d && fisico.fecha_efectiva&.to_date == fecha &&
        fisico.origen_type == compra.origen_type && fisico.origen_id == compra.origen_id &&
        fisico.origen_detalle_type == compra.origen_detalle_type && fisico.origen_detalle_id == compra.origen_detalle_id &&
        wac&.persisted? && wac.reverso.blank? && wac.tipo == 'regularizacion_faltante' && wac.direccion == 'salida' &&
        wac.articulo_id == faltante.articulo_id && wac.cantidad_base.to_d == regularizacion.cantidad_base.to_d &&
        wac.costo_unitario_funcional.to_d == regularizacion.costo_unitario_funcional_snapshot.to_d &&
        wac.valor_funcional.to_d == regularizacion.valor_wac_snapshot.to_d && wac.fecha_efectiva&.to_date == fecha &&
        wac.origen_type == compra.origen_type && wac.origen_id == compra.origen_id &&
        wac.origen_detalle_type == compra.origen_detalle_type && wac.origen_detalle_id == compra.origen_detalle_id
      raise Error, 'Los movimientos activos no coinciden exactamente con la regularización/faltante seleccionado.' unless coherente

      # This model's validation is intentionally unavailable until its own
      # operational gate is approved; do not bypass it for a note allocation.
      unless regularizacion.valid?
        detalle = regularizacion.errors.full_messages.to_sentence
        raise Error, detalle.presence || 'La asignación de regularización no está válida.'
      end
    end

    def validar_capacidades!(nota:, detalle:, faltante:, segmentos:)
      activos = AsignacionFaltanteNotaCredito.where(tipo: 'asignacion', faltante_inventario_valorizado_id: faltante.id)
        .includes(:reversa, :reversion_regularizacion_parcial).to_a
      cantidades_activas = activos.to_h do |row|
        raise Error, 'Existe una asignación NC no sellada o con identidad incoherente.' unless row.estado == 'sellada' && row.valid?
        cantidad = ReversionAsignacionRegularizacionFaltante.cantidad_neta_activa_nc(row)
        raise Error, 'Una reversa total/parcial previa está pendiente o es inconsistente; el saldo no puede verificarse.' if cantidad.nil?

        [row.id, cantidad]
      end
      cantidad_total_previa = cantidades_activas.values.sum(0.to_d)
      capacidad_linea = detalle.cantidad_en_unidades.to_d
      raise Error, 'La línea de nota supera la cantidad base de su factura origen.' if capacidad_linea > detalle.detalle_factura.cantidad_en_unidades.to_d

      cubierto_previo = activos.select { |row| row.segmento == 'cubierto_wac' }.sum { |row| cantidades_activas.fetch(row.id) }
      pendiente_previo = activos.select { |row| row.segmento == 'pendiente_no_entregado' }.sum { |row| cantidades_activas.fetch(row.id) }
      nuevas = segmentos.group_by { |row| [row[:segmento], row[:regularizacion]&.id] }
      nuevas.each do |(segmento, regularizacion_id), filas|
        cantidad = filas.sum { |row| row[:cantidad] }
        case segmento
        when 'cubierto_wac'
          limite = faltante.cantidad_cubierta_fisica_base.to_d - cubierto_previo
        when 'pendiente_no_entregado'
          reversadas = faltante.reversas.sum(:cantidad_faltante_base).to_d
          regularizaciones = AsignacionRegularizacionFaltante.where(faltante_inventario_valorizado_id: faltante.id)
            .includes(:reversa).to_a.reject(&:reversa).sum { |row| row.cantidad_base.to_d }
          limite = faltante.cantidad_faltante_base.to_d - reversadas - regularizaciones - pendiente_previo
        when 'regularizado'
          regularizacion = filas.first[:regularizacion]
          raise Error, 'La regularización no corresponde al faltante seleccionado.' unless regularizacion&.faltante_inventario_valorizado_id == faltante.id
          ya_devuelto = activos.select { |row| row.segmento == 'regularizado' && row.asignacion_regularizacion_faltante_id == regularizacion_id }
            .sum { |row| cantidades_activas.fetch(row.id) }
          limite = regularizacion.cantidad_base.to_d - ya_devuelto
        else
          raise Error, 'El tipo de segmento no está permitido.'
        end
        raise Error, 'Las cantidades solicitadas superan el saldo verificable del segmento.' if cantidad > limite
      end

      raise Error, 'La línea de nota ya excede la cantidad de salida/faltante disponible.' if cantidad_total_previa + capacidad_linea >
        faltante.cantidad_solicitada_base.to_d
    end

    def registrar_fisico!(nota:, detalle:, cantidad:, actor:, request_key:, reversa_de:)
      attrs = {
        'articulo_id' => detalle.articulo_id,
        'cantidad' => cantidad,
        'cantidad_en_unidades' => cantidad,
        'medida' => detalle.articulo.medida || 'Unidad',
        'motivo' => "Devolución asignada a faltante, nota ##{nota.id}"
      }
      fingerprint = Inventario::Idempotency.fingerprint(
        nota_id: nota.id, detalle_factura_nota_id: detalle.id, cantidad_base: cantidad,
        request_key: request_key, reversa_de_id: reversa_de&.id
      )
      response = MovimientosInventario.movimientos_de_inventario(
        attrs, '+', nota.fecha_equivalente, TiposNotas.get_tipo(nota.tipo_factura_id), nota,
        origen: nota, detalle_origen: detalle, reversa_de: reversa_de,
        evento: 'nota_credito_devolucion', request_key: request_key, request_fingerprint: fingerprint
      )
      raise Error, response.get_msgs.to_a.join(' ') unless response.status_valid
      response.get_data
    end

    def registrar_wac_cubierto!(nota:, detalle:, tramo:, actor:, request_key:)
      devolucion = DevolucionVentaValorizada.new
      origen, politica, cantidad_previa, valor_previo = devolucion.send(:contexto!, nota: nota, detalle: detalle)
      cantidad = tramo.fetch(:cantidad)
      acumulada = cantidad_previa + cantidad
      raise Error, 'La devolución cubierta supera la salida WAC original.' if acumulada > origen.cantidad_base.to_d
      fecha = nota.fecha_equivalente.to_date
      PeriodoFiscal.with_open_period_for!(fecha)
      devolucion.send(:validar_fecha_y_orden!, nota: nota, articulo_id: detalle.articulo_id, fecha: fecha)
      valor = if politica == 'revertir_costo_origen'
        devolucion.send(:valor_objetivo, origen, acumulada, valor_previo)
      else
        saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: detalle.articulo_id)
        devolucion.send(:validar_promedio_vigente!, articulo_id: detalle.articulo_id, saldo: saldo)
        (cantidad * saldo.costo_promedio_funcional.to_d).round(LedgerValorizado::DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
      end
      raise Error, 'La devolución WAC cubierta debe tener valor positivo.' unless valor.positive?
      costo = (valor / cantidad).round(LedgerValorizado::DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
      LedgerValorizado.registrar!(articulo: detalle.articulo, origen: nota, origen_detalle: detalle,
        direccion: 'entrada', tipo: 'devolucion_venta', fecha_efectiva: fecha,
        cantidad_base: cantidad, costo_unitario_funcional: costo, movimiento_venta_origen: origen,
        actor: actor, request_key: request_key).movimiento
    end

    def crear_asignacion!(nota:, detalle:, faltante:, tramo:, actor:, movimiento_fisico:, movimiento_wac:, valor_wac:, request_key:)
      segmento = tramo.fetch(:segmento)
      contabilidad = faltante.contabilidad_habilitada_snapshot
      raise Error, 'El snapshot contable del faltante es ambiguo.' unless [true, false].include?(contabilidad)
      cuenta_inventario, cuenta_cogs, valor_cogs = if segmento == 'pendiente_no_entregado' || !contabilidad
        [nil, nil, BigDecimal('0')]
      elsif segmento == 'cubierto_wac'
        [cuenta_inventario_historica!(detalle), CuentaContable.find_by(id: faltante.cuenta_contable_costo_ventas_id), cogs_cubierto!(detalle, faltante, tramo.fetch(:cantidad))]
      else
        regularizacion = tramo.fetch(:regularizacion)
        [CuentaContable.find_by(id: regularizacion.cuenta_contable_inventario_id),
          CuentaContable.find_by(id: regularizacion.cuenta_contable_costo_ventas_id),
          cogs_regularizado!(regularizacion, tramo.fetch(:cantidad))]
      end
      if contabilidad && segmento != 'pendiente_no_entregado'
        raise Error, 'Las cuentas históricas de inventario/COGS están ausentes o inactivas.' unless
          cuenta_inventario&.estado? && cuenta_inventario.is_control == false && cuenta_inventario.grupo_cuenta&.grupo == 1 &&
          cuenta_cogs&.estado? && cuenta_cogs.is_control == false && cuenta_cogs.grupo_cuenta&.grupo == 5
      end
      row = AsignacionFaltanteNotaCredito.new(
        nota: nota, detalle_factura_nota: detalle, faltante_inventario_valorizado: faltante,
        asignacion_regularizacion_faltante: tramo[:regularizacion], fecha_efectiva: nota.fecha_equivalente.to_date,
        tipo: 'asignacion', segmento: segmento, cantidad_base: tramo.fetch(:cantidad),
        movimiento_fisico: movimiento_fisico, movimiento_wac: movimiento_wac,
        valor_wac_snapshot: valor_wac, valor_funcional_cogs_snapshot: valor_cogs,
        contabilidad_habilitada_snapshot: contabilidad,
        cuenta_contable_inventario: cuenta_inventario, cuenta_contable_costo_ventas: cuenta_cogs,
        **dimensiones_contables_tramo(segmento: segmento, detalle: detalle, faltante: faltante,
          regularizacion: tramo[:regularizacion], contabilidad: contabilidad),
        request_key: request_key, request_fingerprint: Inventario::Idempotency.fingerprint(
          nota_id: nota.id, detalle_id: detalle.id, faltante_id: faltante.id, segmento: segmento,
          cantidad: tramo.fetch(:cantidad), regularizacion_id: tramo[:regularizacion]&.id
        ), user: actor
      )
      row.save!
      row
    end

    def cuenta_inventario_historica!(detalle)
      evento = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_costo_ventas', origen_type: 'CabeceraFactura',
        origen_id: detalle.detalle_factura.cabecera_factura_id, revision: 1, estado: 'procesada')
      asiento = evento&.cabeza_asiento_contable
      lines = asiento&.detalles_asientos_contables&.where(rol_contable: 'inventario',
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.detalle_factura_id)&.to_a || []
      raise Error, 'No existe una cuenta de inventario histórica única para la línea de factura.' unless lines.one?
      CuentaContable.find_by(id: lines.first.cuenta_contable_auxiliar_id)
    end

    def dimensiones_contables_tramo(segmento:, detalle:, faltante:, regularizacion:, contabilidad:)
      empty = {
        cuenta_comun_inventario_snapshot: nil, entidad_type_inventario_snapshot: nil,
        entidad_id_inventario_snapshot: nil, cuenta_comun_cogs_snapshot: nil,
        entidad_type_cogs_snapshot: nil, entidad_id_cogs_snapshot: nil
      }
      return empty if !contabilidad || segmento == 'pendiente_no_entregado'

      if segmento == 'regularizado'
        snapshot = snapshots_contables_regularizacion!(regularizacion)
        return empty.merge(
          cuenta_comun_inventario_snapshot: snapshot[:cuenta_comun_inventario],
          entidad_type_inventario_snapshot: snapshot[:entidad_type_inventario],
          entidad_id_inventario_snapshot: snapshot[:entidad_id_inventario],
          cuenta_comun_cogs_snapshot: snapshot[:cuenta_comun_cogs],
          entidad_type_cogs_snapshot: snapshot[:entidad_type_cogs],
          entidad_id_cogs_snapshot: snapshot[:entidad_id_cogs]
        )
      end

      invoice = detalle.detalle_factura&.cabecera_factura
      event = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_costo_ventas',
        origen_type: 'CabeceraFactura', origen_id: invoice&.id, revision: 1, estado: 'procesada')
      journal = event&.cabeza_asiento_contable
      unless event&.procesada_historicamente? && journal&.persisted? && journal.estado && journal.is_validated
        raise Error, 'No se puede congelar la dimensión de cuenta del asiento COGS histórico de la factura.'
      end
      lines = journal.detalles_asientos_contables.where(origen_detalle_type: 'DetalleFactura',
        origen_detalle_id: detalle.detalle_factura_id).to_a
      inventory = lines.select { |line| line.rol_contable == 'inventario' }
      cogs = lines.select { |line| line.rol_contable == 'costo_ventas' }
      raise Error, 'El asiento original debe conservar exactamente una línea histórica de inventario y COGS.' unless
        inventory.one? && cogs.one? && [true, false].include?(inventory.first.cuenta_comun) &&
        [true, false].include?(cogs.first.cuenta_comun)

      empty.merge(
        cuenta_comun_inventario_snapshot: inventory.first.cuenta_comun == true,
        entidad_type_inventario_snapshot: inventory.first.entidad_type,
        entidad_id_inventario_snapshot: inventory.first.entidad_id,
        cuenta_comun_cogs_snapshot: cogs.first.cuenta_comun == true,
        entidad_type_cogs_snapshot: cogs.first.entidad_type,
        entidad_id_cogs_snapshot: cogs.first.entidad_id
      )
    end

    def cogs_cubierto!(detalle, faltante, cantidad)
      original = MovimientoInventarioValorizado.where(origen_type: 'CabeceraFactura',
        origen_id: detalle.detalle_factura.cabecera_factura_id, origen_detalle_type: 'DetalleFactura',
        origen_detalle_id: detalle.detalle_factura_id, articulo_id: detalle.articulo_id,
        tipo: 'venta', direccion: 'salida', reversa_de_id: nil).order(:id).lock.to_a
      raise Error, 'La salida WAC histórica no es única para prorratear COGS.' unless original.one?
      event = ContabilizacionAutomatica.find_by(evento_key: 'factura_venta_costo_ventas',
        origen_type: 'CabeceraFactura', origen_id: detalle.detalle_factura.cabecera_factura_id,
        revision: 1, estado: 'procesada')
      lines = event&.cabeza_asiento_contable&.detalles_asientos_contables&.where(
        rol_contable: 'costo_ventas', origen_detalle_type: 'DetalleFactura', origen_detalle_id: detalle.detalle_factura_id
      )&.to_a || []
      raise Error, 'El COGS histórico de factura no tiene una línea única para el faltante.' unless lines.one?
      previous = AsignacionFaltanteNotaCredito.where(tipo: 'asignacion', faltante_inventario_valorizado_id: faltante.id,
        segmento: 'cubierto_wac').includes(:reversa).to_a.reject(&:reversa)
      q_prev = previous.sum { |row| row.cantidad_base.to_d }
      gl_prev = previous.sum { |row| row.valor_funcional_cogs_snapshot.to_d }
      target = (lines.first.valor_debito.to_d * (q_prev + cantidad) / original.first.cantidad_base.to_d)
        .round(6, BigDecimal::ROUND_HALF_UP)
      target - gl_prev
    end

    def cogs_regularizado!(regularizacion, cantidad)
      anteriores = AsignacionFaltanteNotaCredito.where(tipo: 'asignacion', segmento: 'regularizado',
        asignacion_regularizacion_faltante_id: regularizacion.id).includes(:reversa).to_a.reject(&:reversa)
      q_prev = anteriores.sum { |row| row.cantidad_base.to_d }
      gl_prev = anteriores.sum { |row| row.valor_funcional_cogs_snapshot.to_d }
      target = (regularizacion.valor_funcional_contable_snapshot.to_d * (q_prev + cantidad) /
        regularizacion.cantidad_base.to_d).round(6, BigDecimal::ROUND_HALF_UP)
      target - gl_prev
    end

    def decimal_cantidad!(value)
      cantidad = BigDecimal(value.to_s)
      raise Error, 'La cantidad del segmento debe ser decimal finito y positivo.' unless cantidad.finite? && cantidad.positive?
      cantidad.round(12, BigDecimal::ROUND_HALF_UP)
    rescue ArgumentError, TypeError, FloatDomainError
      raise Error, 'La cantidad del segmento no es un decimal válido.'
    end

    def read(value, key)
      return nil unless value.respond_to?(:key?)
      value.key?(key) ? value[key] : value[key.to_s]
    end
  end
end
