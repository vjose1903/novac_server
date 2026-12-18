require 'bigdecimal'

module Contabilidad
  class RegistrarNotaCreditoCompra
    class Error < StandardError; end
    LOCK_GLOBAL = 'cxp-fx-transactions'.freeze
    LOCK_PREFIX = 'cxp-fx-factura'.freeze

    def self.call(params:, actor:)
      new(params: params, actor: actor).call
    end

    def initialize(params:, actor:)
      @params = params.to_unsafe_h.deep_symbolize_keys
      @actor = actor
    end

    def call
      key = Inventario::Idempotency.key_from(@params)
      raise Error, 'Esta acción requiere una sesión autorizada.' unless @actor

      payload = {
        cabecera_factura_id: @params[:cabecera_factura_id],
        suplidor_id: @params[:suplidor_id],
        numero_documento: @params[:numero_documento].to_s.strip,
        tipo_documento: @params[:tipo_documento].to_s,
        fecha_documento: @params[:fecha_documento].to_s,
        fecha_equivalente: @params[:fecha_equivalente].to_s,
        importe_divisa: @params[:importe_divisa].to_s,
        descripcion: @params[:descripcion].to_s.strip,
        actor_id: @actor.id
      }
      payload[:tasa_documento_suplidor] = @params[:tasa_documento_suplidor].to_s if @params[:tasa_documento_suplidor].present?
      payload[:detalles] = detalle_fingerprint_payload unless @params[:detalles].nil?
      fingerprint = Inventario::Idempotency.fingerprint(payload)

      NotaCreditoCompra.transaction do
        AdvisoryLock.acquire!("nota-credito-compra-request:#{key}")
        existing = NotaCreditoCompra.lock.find_by(idempotency_key: key)
        if existing
          raise Error, 'La clave de idempotencia ya se utilizó con otros datos.' unless existing.request_fingerprint == fingerprint
          next existing
        end

        AdvisoryLock.acquire!(LOCK_GLOBAL)
        invoice = CabeceraFactura.lock.find_by(id: @params[:cabecera_factura_id])
        raise Error, 'No se encontró la factura de compra seleccionada.' unless invoice
        AdvisoryLock.acquire!("#{LOCK_PREFIX}:#{invoice.id}")
        supplier = Suplidor.find_by(id: @params[:suplidor_id])
        validar_factura!(invoice, supplier)
        numero_normalizado = normalizar_numero(payload[:numero_documento])
        raise Error, 'El número de documento es obligatorio.' if numero_normalizado.blank?
        AdvisoryLock.acquire!("nota-credito-compra-documento:#{supplier.id}:#{numero_normalizado}")
        if NotaCreditoCompraReservaDocumento.exists?(suplidor_id: supplier.id, numero_documento_normalizado: numero_normalizado)
          raise Error, 'Ya existe una captura activa de ese documento para el suplidor.'
        end

        date = Date.iso8601(@params[:fecha_equivalente].to_s)
        PeriodoFiscal.with_open_period_for!(date)
        local = invoice.divisa&.is_principal?
        if local
          NotaCreditoCompraLocal.validar_origen!(invoice, fecha: date)
          source = nil
        else
          source = PartidaCuentaPagarDivisa.where(cabecera_factura_id: invoice.id, evento: 'factura').order(:id).last
          asiento = source&.detalle_asiento_contable&.cabeza_asiento_contable
          raise Error, 'La factura no tiene una partida CxP FX histórica contabilizada y validada.' unless
            source && asiento&.estado? && asiento.is_validated?
        end

        line_details, detail_amount = prepare_detail_rows(invoice: invoice)
        amount = detail_amount || decimal!(@params[:importe_divisa], 'El importe de la nota')
        if detail_amount && @params[:importe_divisa].present? &&
            decimal!(@params[:importe_divisa], 'El importe de la nota').round(6, BigDecimal::ROUND_HALF_UP) != detail_amount
          raise Error, 'El importe indicado no coincide con el total derivado del desglose.'
        end
        if local && invoice.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
          disponible = NotaCreditoCompraLocal.saldo_disponible_recepcion!(invoice)
          available_fx, available_functional = [disponible, disponible]
        else
          available_fx, available_functional = local ? [invoice.balance.to_d, invoice.balance.to_d] : saldo_disponible(invoice, source)
        end
        raise Error, 'El importe debe ser mayor que cero.' unless amount.positive?
        raise Error, 'El importe de la nota excede el saldo FX disponible de la factura.' if amount > available_fx
        tasa = local ? 1.to_d : source.tasa_aplicada
        carrying = amount == available_fx ? available_functional : (amount * tasa).round(6, BigDecimal::ROUND_HALF_UP)
        raise Error, 'El importe funcional calculado no es válido para el saldo de la factura.' unless carrying.positive? && carrying <= available_functional
        supplier_rate = optional_rate!(@params[:tasa_documento_suplidor])

        nota = NotaCreditoCompra.create!(
          cabecera_factura: invoice, suplidor: supplier, user: @actor,
          divisa: local ? invoice.divisa : source.divisa, tasa_cambio: local ? invoice.tasa_cambio : source.tasa_cambio,
          numero_documento: payload[:numero_documento], tipo_documento: payload[:tipo_documento],
          divisa_codigo_snapshot: local ? invoice.divisa_codigo_snapshot : source.divisa_codigo_snapshot, estado: 'pendiente_contabilizar',
          idempotency_key: key, request_fingerprint: fingerprint,
          fecha_documento: Date.iso8601(payload[:fecha_documento]), fecha_equivalente: date,
          importe_divisa: amount, tasa_factura_snapshot: tasa,
          tasa_documento_suplidor_snapshot: supplier_rate,
          importe_funcional_estimado: carrying, descripcion: payload[:descripcion].presence
        )
        line_details.each { |attributes| nota.detalles.create!(attributes) }
        NotaCreditoCompraReservaDocumento.create!(
          nota_credito_compra: nota, suplidor: supplier,
          numero_documento: payload[:numero_documento],
          numero_documento_normalizado: numero_normalizado
        )
        nota
      end
    rescue NotaCreditoCompraLocal::Error, Inventario::Idempotency::Error, ArgumentError, ActiveRecord::RecordInvalid,
      ActiveRecord::RecordNotUnique, PeriodoFiscal::PeriodoCerradoError => error
      raise Error, 'Ya existe una nota de crédito con ese número para el suplidor.' if error.is_a?(ActiveRecord::RecordNotUnique)
      raise Error, error.respond_to?(:record) && error.record ? error.record.errors.full_messages.to_sentence : error.message
    end

    private

    def validar_factura!(invoice, supplier)
      raise Error, 'Solo se pueden registrar notas FX para facturas de compra a crédito.' unless
        invoice.tipo.to_s.casecmp('compra').zero? && invoice.condicion.to_s.downcase == 'crédito'
      raise Error, 'La factura debe estar activa.' unless invoice.estado?
      raise Error, 'La factura no corresponde al suplidor seleccionado.' unless supplier && invoice.suplidor_id == supplier.id
      raise Error, 'La factura debe conservar su divisa.' unless invoice.divisa
    end

    def saldo_disponible(invoice, source)
      contabilizadas = ContabilizacionAutomatica.where(origen_type: 'NotaCreditoCompra',
        evento_key: %w[nota_credito_compra_fx nota_credito_compra_local], estado: 'procesada').select(:origen_id)
      pending_notes = NotaCreditoCompra.no_dispuestas.where(cabecera_factura_id: invoice.id, estado: 'pendiente_contabilizar')
        .where.not(id: contabilizadas).where.not(id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id))
      movimientos = PartidaCuentaPagarDivisa.where(cabecera_factura_id: invoice.id)
        .where.not(id: source.id).order(:fecha_operacion, :id).lock.to_a
      saldo_fx, saldo_funcional = movimientos.reduce(
        [decimal!(source.importe_divisa, 'El saldo FX inicial'), decimal!(source.importe_funcional, 'El saldo funcional inicial')]
      ) do |(fx, funcional), partida|
        signo = partida.lado == 'credito' ? BigDecimal('1') : BigDecimal('-1')
        [
          fx + signo * decimal!(partida.importe_divisa, 'El movimiento CxP FX'),
          funcional + signo * decimal!(partida.importe_funcional, 'El movimiento funcional CxP FX')
        ]
      end
      saldo_fx = saldo_fx.round(6, BigDecimal::ROUND_HALF_UP)
      saldo_funcional = saldo_funcional.round(6, BigDecimal::ROUND_HALF_UP)
      balance_operativo = decimal!(invoice.balance, 'El balance operativo de la factura').round(6, BigDecimal::ROUND_HALF_UP)
      raise Error, 'El balance operativo de la factura no coincide con el subledger CxP FX.' unless balance_operativo == saldo_fx

      reservado_fx = pending_notes.sum(:importe_divisa).to_d.round(6, BigDecimal::ROUND_HALF_UP)
      reservado_funcional = pending_notes.sum(:importe_funcional_estimado).to_d.round(6, BigDecimal::ROUND_HALF_UP)
      disponible_fx = (saldo_fx - reservado_fx).round(6, BigDecimal::ROUND_HALF_UP)
      disponible_funcional = (saldo_funcional - reservado_funcional).round(6, BigDecimal::ROUND_HALF_UP)
      unless disponible_fx.positive? && disponible_funcional.positive?
        raise Error, 'La factura no conserva saldo CxP FX disponible para otra nota de crédito.'
      end

      [disponible_fx, disponible_funcional]
    end

    def decimal!(value, label)
      amount = BigDecimal(value.to_s)
      raise Error, "#{label} debe ser un número finito válido." unless amount.finite?
      amount
    rescue ArgumentError
      raise Error, "#{label} debe ser un número finito válido."
    end

    def normalizar_numero(value)
      value.to_s.gsub(/\s+/, '').upcase
    end

    def detalle_fingerprint_payload
      detalles = @params[:detalles]
      return [] if detalles.nil?
      raise Error, 'El detalle de la nota debe ser una lista de líneas.' unless detalles.is_a?(Array)

      detalles.map do |detalle|
        raise Error, 'Cada detalle de la nota debe ser un objeto.' unless detalle.respond_to?(:[])

        {
          detalle_factura_id: detalle[:detalle_factura_id].to_s,
          naturaleza: detalle[:naturaleza].to_s,
          cantidad_documento: detalle[:cantidad_documento].to_s,
          importe_base: detalle[:importe_base].to_s,
          importe_descuento: detalle[:importe_descuento].to_s,
          importe_itbis: detalle[:importe_itbis].to_s,
          importe_otros: detalle[:importe_otros].to_s
        }
      end.sort_by { |item| item[:detalle_factura_id] }
    end

    def prepare_detail_rows(invoice:)
      inputs = detalle_fingerprint_payload
      if inputs.empty? && invoice.detalle_facturas.joins(:asignacion_recepcion_compra).exists?
        raise Error, 'La nota desde recepción requiere el desglose completo por línea.'
      end
      return [[], nil] if inputs.empty? # Compatibilidad con clientes previos; queda sin detalle y no será posteable.

      notas_sin_detalle = NotaCreditoCompra.no_dispuestas
        .where(cabecera_factura_id: invoice.id)
        .where.missing(:detalles)
      raise Error, 'Hay capturas previas sin desglose por línea; dispónlas o resuélvelas antes de asignar créditos por línea.' if notas_sin_detalle.exists?

      ids = inputs.map { |item| Integer(item[:detalle_factura_id], 10) }
      raise Error, 'No repitas una línea de la factura dentro de la misma nota.' unless ids.uniq.length == ids.length

      lines = DetalleFactura.where(id: ids).order(:id).lock.to_a
      raise Error, 'Una o más líneas ya no existen en la factura original.' unless lines.length == ids.length
      lines_by_id = lines.index_by(&:id)
      allocations = active_detail_allocations(ids)
      wac_by_detail = source_wac_movements(invoice, ids)

      prepared = inputs.map do |input|
        line_id = Integer(input[:detalle_factura_id], 10)
        source = lines_by_id.fetch(line_id)
        raise Error, 'Cada línea debe pertenecer a la factura seleccionada.' unless source.cabecera_factura_id == invoice.id

        nature = input[:naturaleza]
        raise Error, 'Selecciona si el crédito corresponde a devolución física o ajuste no físico.' unless DetalleNotaCreditoCompra::NATURALEZAS.include?(nature)
        if source.asignacion_recepcion_compra && nature != 'devolucion_fisica'
          raise Error, 'La compra desde recepción solo admite devolución física con inventario histórico.'
        end

        original_total = decimal_snapshot!(source.total_divisa_decimal, 'total FX histórico de la línea')
        original_tax = decimal_snapshot!(source.itbis_divisa_decimal, 'ITBIS FX histórico de la línea')
        original_discount = decimal_snapshot!(source.descuento_divisa_decimal, 'descuento FX histórico de la línea')
        original_total_functional = decimal_snapshot!(source.total_funcional_decimal, 'total funcional histórico de la línea')
        original_tax_functional = decimal_snapshot!(source.itbis_funcional_decimal, 'ITBIS funcional histórico de la línea')
        original_discount_functional = decimal_snapshot!(source.descuento_funcional_decimal, 'descuento funcional histórico de la línea')
        original_base = original_total - original_tax + original_discount
        used = allocations.fetch(line_id, {})
        raise Error, "La línea #{line_id} no conserva snapshots FX históricos válidos." unless
          original_total.positive? && original_tax >= 0 && original_discount >= 0 && original_base.positive? &&
            original_total_functional.positive? && original_tax_functional >= 0 && original_discount_functional >= 0

        base = money!(input[:importe_base], "base acreditada de la línea #{line_id}")
        discount = money!(input[:importe_descuento], "descuento acreditado de la línea #{line_id}")
        tax = money!(input[:importe_itbis], "ITBIS acreditado de la línea #{line_id}")
        other = money!(input[:importe_otros], "otros importes de la línea #{line_id}")
        commercial_quantity, base_quantity = captured_quantities!(input, nature, source, used, line_id)
        cargo = cargo_devolucion!(invoice: invoice, source: source, nature: nature, recuperado: other,
          cantidad_base: base_quantity, used: used)
        if nature == 'devolucion_fisica' && cargo.nil? && other.positive?
          raise Error, 'La línea no conserva cargos capitalizados que puedan acreditarse en una devolución física.'
        end
        raise Error, 'Los importes acreditados no pueden ser negativos.' if [base, discount, tax, other].any?(&:negative?)
        raise Error, 'La base acreditada debe ser mayor que cero.' unless base.positive?
        raise Error, 'El descuento no puede superar la base acreditada.' if discount > base
        raise Error, 'No se puede acreditar más base, descuento o ITBIS que los registrados en la línea original.' if
          base > original_base || discount > original_discount || tax > original_tax
        total = base - discount + tax + other
        if source.asignacion_recepcion_compra && (!original_tax.zero? || !original_discount.zero? ||
            !source.cargo_indirecto_asignado_divisa.to_d.zero? || !discount.zero? || !tax.zero? || !other.zero?)
          raise Error, 'La devolución desde recepción no admite impuestos, descuentos ni cargos.'
        end
        raise Error, "La línea #{line_id} debe tener un importe neto positivo." unless total.positive?
        raise Error, "El crédito acumulado excede el importe disponible de la línea #{line_id}." if
          total + used.fetch(:total, 0.to_d) > original_total + used.fetch(:cargo_asignado, 0.to_d) + cargo.to_d
        raise Error, "El crédito acumulado excede la base disponible de la línea #{line_id}." if
          base + used.fetch(:base, 0.to_d) > original_base
        raise Error, "El descuento acumulado excede el descuento de la línea #{line_id}." if
          discount + used.fetch(:discount, 0.to_d) > original_discount
        raise Error, "El ITBIS acumulado excede el ITBIS de la línea #{line_id}." if
          tax + used.fetch(:tax, 0.to_d) > original_tax

        if nature == 'devolucion_fisica'
          original_quantity_base = decimal_snapshot!(source.cantidad_en_unidades, 'cantidad base original')
          returned_quantity_before = used.fetch(:quantity_base, 0.to_d)
          returned_quantity_after = returned_quantity_before + base_quantity
          if source.asignacion_recepcion_compra
            esperado = prorated_amount(original_base, returned_quantity_after, original_quantity_base) - used.fetch(:return_base, 0.to_d)
            raise Error, 'La devolución desde recepción debe acreditar el importe proporcional histórico exacto.' unless base == esperado
          end
          if cargo
            { base: [base, original_base, :return_base], discount: [discount, original_discount, :return_discount],
              tax: [tax, original_tax, :return_tax] }.each_value do |actual, original, clave|
              esperado = prorated_amount(original, returned_quantity_after, original_quantity_base) - used.fetch(clave, 0.to_d)
              raise Error, 'La devolución con cargo capitalizado debe acreditar la proporción comercial histórica exacta.' unless actual == esperado
            end
          end
          validate_physical_return_proration!(
            line_id: line_id,
            base: base,
            discount: discount,
            tax: tax,
            total: total,
            original_base: original_base,
            original_discount: original_discount,
            original_tax: original_tax,
            original_total: original_total + source.cargo_indirecto_asignado_divisa.to_d,
            returned_quantity_before: returned_quantity_before,
            returned_quantity_after: returned_quantity_after,
            original_quantity_base: original_quantity_base,
            used: used
          )
        end
        wac = wac_by_detail[line_id]
        raise Error, "La línea #{line_id} tiene varios movimientos WAC de origen y no se puede fijar una referencia única." if wac_by_detail.key?(line_id) && wac.nil?
        if nature == 'devolucion_fisica' && !wac
          raise Error, "La línea #{line_id} no tiene un snapshot WAC exacto enlazado. No cambies la naturaleza: resuelve primero la referencia de inventario de origen."
        end
        if wac && wac.cantidad_base.to_d != decimal_snapshot!(source.cantidad_en_unidades, 'cantidad base original')
          raise Error, "La cantidad del movimiento WAC de origen no coincide con la línea #{line_id}."
        end
        attributes = {
          detalle_factura: source,
          naturaleza: nature,
          codigo_origen_snapshot: source.codigo,
          descripcion_origen_snapshot: source.codigo.presence || "Línea de factura ##{source.id}",
          unidad_origen_snapshot: source.unidad.to_s,
          cantidad_documento: commercial_quantity,
          cantidad_base: base_quantity,
          cantidad_origen_snapshot: decimal_snapshot!(source.cantidad, 'cantidad comercial original'),
          cantidad_base_origen_snapshot: decimal_snapshot!(source.cantidad_en_unidades, 'cantidad base original'),
          importe_base_origen_snapshot: original_base,
          importe_descuento_origen_snapshot: original_discount,
          importe_itbis_origen_snapshot: original_tax,
          importe_total_origen_snapshot: original_total,
          importe_total_funcional_origen_snapshot: original_total_functional,
          importe_itbis_funcional_origen_snapshot: original_tax_functional,
          importe_descuento_funcional_origen_snapshot: original_discount_functional,
          calcular_itbis_snapshot: source.calcular_itbis_snapshot,
          importe_base: base,
          importe_descuento: discount,
          importe_itbis: tax,
          importe_otros: other,
          cargo_indirecto_origen_divisa_snapshot: cargo,
          importe_total: total,
          divisa_codigo_snapshot: invoice.divisa_codigo_snapshot,
          tasa_factura_snapshot: invoice.tasa_aplicada,
          movimiento_inventario_valorizado: wac,
          cantidad_wac_origen_snapshot: wac&.cantidad_base,
          costo_unitario_wac_funcional_snapshot: wac&.costo_unitario_funcional,
          valor_wac_funcional_snapshot: wac&.valor_funcional
        }
        attributes
      end

      total_detalle = prepared.sum { |item| item[:importe_total] }.round(6, BigDecimal::ROUND_HALF_UP)
      [prepared, total_detalle]
    rescue ArgumentError, TypeError
      raise Error, 'Una línea de detalle contiene un identificador o número inválido.'
    end

    def validate_physical_return_proration!(line_id:, base:, discount:, tax:, total:, original_base:, original_discount:, original_tax:, original_total:, returned_quantity_before:, returned_quantity_after:, original_quantity_base:, used:)
      limits = {
        base: [base, original_base, used.fetch(:return_base, 0.to_d), 'base'],
        discount: [discount, original_discount, used.fetch(:return_discount, 0.to_d), 'descuento'],
        tax: [tax, original_tax, used.fetch(:return_tax, 0.to_d), 'ITBIS'],
        total: [total, original_total, used.fetch(:return_total, 0.to_d), 'total']
      }
      limits.each_value do |amount, original_amount, previously_credited, label|
        cumulative_limit = prorated_amount(original_amount, returned_quantity_after, original_quantity_base)
        current_limit = cumulative_limit - previously_credited
        raise Error, "El importe de #{label} de la devolución física de la línea #{line_id} excede la proporción de cantidad devuelta." if
          amount > current_limit
      end
    end

    def prorated_amount(original_amount, quantity, original_quantity)
      (original_amount * quantity / original_quantity).round(6, BigDecimal::ROUND_HALF_UP)
    end

    def captured_quantities!(input, nature, source, used, line_id)
      value = input[:cantidad_documento]
      if nature == 'ajuste_no_fisico'
        raise Error, "El ajuste no físico de la línea #{line_id} no debe incluir cantidad." if value.present?
        return [nil, nil]
      end

      quantity = quantity!(value, "cantidad devuelta de la línea #{line_id}")
      original_quantity = decimal_snapshot!(source.cantidad, 'cantidad comercial original')
      original_base = decimal_snapshot!(source.cantidad_en_unidades, 'cantidad base original')
      raise Error, "La línea #{line_id} no conserva cantidades históricas para validar la devolución." unless original_quantity.positive? && original_base.positive?
      quantity_base = (quantity * original_base / original_quantity).round(12, BigDecimal::ROUND_HALF_UP)
      used_commercial = used.fetch(:quantity, 0.to_d)
      used_base = used.fetch(:quantity_base, 0.to_d)
      raise Error, "La cantidad devuelta acumulada excede la línea #{line_id}." if
        quantity + used_commercial > original_quantity || quantity_base + used_base > original_base

      [quantity, quantity_base]
    end

    def active_detail_allocations(ids)
      disposed = DisposicionNotaCreditoCompra.select(:nota_credito_compra_id)
      DetalleNotaCreditoCompra.joins(:nota_credito_compra)
        .where(detalle_factura_id: ids)
        .where.not(notas_credito_compras: { id: disposed })
        .where.not(notas_credito_compras: { id: ReversionNotaCreditoCompra.select(:nota_credito_compra_id) })
        .group_by(&:detalle_factura_id)
        .transform_values do |rows|
          {
            total: rows.sum(&:importe_total), base: rows.sum(&:importe_base),
            discount: rows.sum(&:importe_descuento), tax: rows.sum(&:importe_itbis),
            quantity: rows.sum { |row| row.naturaleza == 'devolucion_fisica' ? row.cantidad_documento.to_d : 0.to_d },
            quantity_base: rows.sum { |row| row.naturaleza == 'devolucion_fisica' ? row.cantidad_base.to_d : 0.to_d },
            return_total: rows.sum { |row| row.naturaleza == 'devolucion_fisica' ? row.importe_total.to_d : 0.to_d },
            return_base: rows.sum { |row| row.naturaleza == 'devolucion_fisica' ? row.importe_base.to_d : 0.to_d },
            return_discount: rows.sum { |row| row.naturaleza == 'devolucion_fisica' ? row.importe_descuento.to_d : 0.to_d },
            return_tax: rows.sum { |row| row.naturaleza == 'devolucion_fisica' ? row.importe_itbis.to_d : 0.to_d },
            cargo_asignado: rows.sum { |row| row.cargo_indirecto_origen_divisa_snapshot.to_d }
          }
        end
    end

    def cargo_devolucion!(invoice:, source:, nature:, recuperado:, cantidad_base:, used:)
      return nil unless invoice.cargos_indirectos_politica_snapshot == 'capitalizar_prorrateados' && invoice.cargo_indirecto_total_divisa.to_d.positive?

      if source.es_cargo_indirecto?
        raise Error, 'El crédito directo del servicio capitalizado requiere un ajuste de costo independiente.'
      end
      asignado = source.cargo_indirecto_asignado_divisa.to_d
      raise Error, 'La línea no tiene un cargo capitalizado recuperable.' if asignado.zero? && recuperado.positive?
      return nil unless asignado.positive?
      if nature != 'devolucion_fisica'
        raise Error, 'El crédito del cargo capitalizado requiere una devolución física identificada.' if recuperado.positive?
        return nil
      end
      cantidad_original = decimal_snapshot!(source.cantidad_en_unidades, 'cantidad base original del cargo')
      raise Error, 'La línea no conserva una cantidad válida para distribuir el cargo.' unless cantidad_original.positive?
      acumulado = used.fetch(:quantity_base, 0.to_d) + cantidad_base
      porcion = prorated_amount(asignado, acumulado, cantidad_original) - used.fetch(:cargo_asignado, 0.to_d)
      raise Error, 'El cargo recuperado supera la porción histórica de esta devolución.' if porcion.negative? || recuperado > porcion
      porcion
    end

    def source_wac_movements(invoice, ids)
      asignaciones = AsignacionRecepcionCompra.where(detalle_factura_id: ids).includes(:recepcion_compra_detalle).to_a
      if asignaciones.any?
        raise Error, 'La factura desde recepción debe conservar todas sus asignaciones.' unless
          asignaciones.length == ids.length && invoice.detalle_facturas.joins(:asignacion_recepcion_compra).count == invoice.detalle_facturas.count
        fuentes = MovimientoInventarioValorizado.where(tipo: 'recepcion_compra', direccion: 'entrada', reversa_de_id: nil,
          origen_type: 'RecepcionCompra', origen_detalle_type: 'RecepcionCompraDetalle',
          origen_detalle_id: asignaciones.map(&:recepcion_compra_detalle_id)).order(:id).lock.to_a.group_by(&:origen_detalle_id)
        return asignaciones.to_h do |asignacion|
          filas = fuentes.fetch(asignacion.recepcion_compra_detalle_id, [])
          fuente = filas.one? ? filas.first : nil
          detalle = asignacion.detalle_factura
          raise Error, 'La recepción no conserva su WAC histórico exacto.' unless Inventario::FuenteDevolucionCompra.valida?(detalle, fuente)
          [detalle.id, fuente]
        end
      end

      MovimientoInventarioValorizado.where(
        origen_type: 'CabeceraFactura', origen_id: invoice.id,
        origen_detalle_type: 'DetalleFactura', origen_detalle_id: ids,
        tipo: 'compra', direccion: 'entrada', reversa_de_id: nil
      ).order(:id).lock.to_a.group_by(&:origen_detalle_id).transform_values do |rows|
        rows.one? ? rows.first : nil
      end
    end

    def decimal_snapshot!(value, label)
      raise Error, "Falta el snapshot de #{label}; no se usará el artículo actual." if value.nil?

      number = BigDecimal(value.to_s)
      raise Error, "El snapshot de #{label} no es válido." unless number.finite?
      number
    rescue ArgumentError, TypeError
      raise Error, "El snapshot de #{label} no es válido."
    end

    def money!(value, label)
      raise Error, "Indica el importe de #{label}." if value.nil? || value.to_s.strip.empty?

      number = BigDecimal(value.to_s)
      raise Error, "El importe de #{label} no es válido." unless number.finite? && number.round(6, BigDecimal::ROUND_HALF_UP) == number
      number
    rescue ArgumentError, TypeError
      raise Error, "El importe de #{label} no es válido."
    end

    def quantity!(value, label)
      raise Error, "Indica la #{label}." if value.nil? || value.to_s.strip.empty?

      number = BigDecimal(value.to_s)
      raise Error, "La #{label} debe ser mayor que cero y válida." unless number.finite? && number.positive? && number.round(12, BigDecimal::ROUND_HALF_UP) == number
      number
    rescue ArgumentError, TypeError
      raise Error, "La #{label} debe ser mayor que cero y válida."
    end

    def optional_rate!(value)
      return nil if value.nil? || value.to_s.strip.empty?

      rate = BigDecimal(value.to_s)
      raise Error, 'La tasa indicada por el suplidor debe ser mayor que cero y válida.' unless
        rate.finite? && rate.positive? && rate.round(10, BigDecimal::ROUND_HALF_UP) == rate
      rate
    rescue ArgumentError, TypeError
      raise Error, 'La tasa indicada por el suplidor debe ser mayor que cero y válida.'
    end
  end
end
