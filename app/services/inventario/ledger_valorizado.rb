require 'bigdecimal'

module Inventario
  class LedgerValorizado
    DECIMALES_CANTIDAD = 12
    DECIMALES_COSTO = 10
    DECIMALES_COSTO_MOVIMIENTO = 27
    DECIMALES_VALOR = 8
    DECIMALES_PROMEDIO = 12
    DIGITOS_ENTEROS_CANTIDAD = 18
    DIGITOS_ENTEROS_COSTO = 14
    DIGITOS_ENTEROS_VALOR = 16
    TIPOS = %w[apertura compra reversa].freeze

    class Error < StandardError; end
    Resultado = Struct.new(:movimiento, :saldo, keyword_init: true)

    def self.registrar!(articulo:, origen:, origen_detalle:, direccion:, tipo:, fecha_efectiva:,
      cantidad_base:, actor:, request_key:, costo_unitario_funcional: nil,
      reversa_de: nil, apertura_inventario_detalle: nil)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        validar_fuentes!(articulo, origen, origen_detalle, actor)
        request_key = validar_key!(request_key)
        fecha = parsear_fecha(fecha_efectiva)
        tipo = tipo.to_s
        direccion = direccion.to_s
        validar_tipo!(tipo, direccion, origen, origen_detalle, articulo, apertura_inventario_detalle, reversa_de)
        cantidad = decimal_no_negativo(cantidad_base, 'La cantidad base no es válida.')
        validar_precision!(cantidad, DECIMALES_CANTIDAD, DIGITOS_ENTEROS_CANTIDAD, 'La cantidad base')
        costo = costo_unitario_funcional.nil? ? nil : decimal_no_negativo(costo_unitario_funcional, 'El costo unitario funcional no es válido.')
        decimales_costo = %w[compra reversa].include?(tipo) ? DECIMALES_COSTO_MOVIMIENTO : DECIMALES_COSTO
        validar_precision!(costo, decimales_costo, DIGITOS_ENTEROS_COSTO, 'El costo unitario funcional') if costo
        if reversa_de && (reversa_de.cantidad_base.to_d != cantidad || reversa_de.costo_unitario_funcional.to_d != costo)
          raise Error, 'Cantidad y costo de la reversa deben coincidir exactamente con el movimiento original.'
        end
        validar_cantidad!(cantidad, tipo)

        fingerprint = fingerprint_for(origen, origen_detalle, articulo, fecha, tipo, direccion, cantidad, costo, reversa_de, actor)
        existente = Inventario::Ledger.buscar_reintento!(request_key: request_key, fingerprint: fingerprint)
        if existente
          saldo_existente = SaldoInventarioValorizado.find_by!(articulo_id: articulo.id)
          next Resultado.new(movimiento: existente, saldo: saldo_existente)
        end

        PeriodoFiscal.with_open_period_for!(fecha)
        saldo = SaldoInventarioValorizado.lock.find_by(articulo_id: articulo.id)
        if tipo == 'apertura'
          if saldo || MovimientoInventarioValorizado.where(articulo_id: articulo.id).exists?
            raise Error, 'El artículo ya tiene saldo valorizado o movimientos; no se puede registrar otra apertura.'
          end
          saldo = SaldoInventarioValorizado.new(articulo: articulo, cantidad_base: 0, valor_funcional: 0, costo_promedio_funcional: 0)
        else
          raise Error, 'El artículo no tiene saldo valorizado inicial aprobado.' unless saldo
          if tipo == 'compra' && !apertura_aprobada_para?(articulo)
            raise Error, 'El artículo no tiene una apertura inicial aprobada vinculada al saldo valorizado; apruebe la apertura antes de registrar la compra.'
          end
          validar_saldo_existente!(saldo)
        end

        ultimo = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(fecha_efectiva: :desc, id: :desc).first
        if ultimo && fecha < ultimo.fecha_efectiva
          raise Error, 'No se permiten movimientos valorizados retroactivos; primero debe definirse una política de reproceso.'
        end

        resultado_saldo = calcular_saldo!(saldo, tipo, direccion, cantidad, costo, reversa_de)
        if tipo == 'apertura'
          detalle = apertura_inventario_detalle
          consistente = detalle.cantidad_base.to_d == cantidad &&
            detalle.costo_unitario_funcional.to_d == resultado_saldo.fetch(:costo_movimiento) &&
            detalle.valor_funcional.to_d == resultado_saldo.fetch(:valor_movimiento)
          raise Error, 'La cantidad o el costo no coincide con el detalle aprobado de apertura.' unless consistente
        end
        saldo.assign_attributes(
          cantidad_base: resultado_saldo.fetch(:cantidad_base),
          valor_funcional: resultado_saldo.fetch(:valor_funcional),
          costo_promedio_funcional: resultado_saldo.fetch(:costo_promedio_funcional)
        )
        saldo.save!

        movimiento = MovimientoInventarioValorizado.create!(
          articulo: articulo,
          apertura_inventario_detalle: apertura_inventario_detalle,
          origen: origen,
          origen_detalle: origen_detalle,
          reversa_de: reversa_de,
          fecha_efectiva: fecha,
          tipo: tipo,
          direccion: direccion,
          cantidad_base: cantidad,
          costo_unitario_funcional: resultado_saldo.fetch(:costo_movimiento),
          valor_funcional: resultado_saldo.fetch(:valor_movimiento),
          user: actor,
          request_key: request_key,
          request_fingerprint: fingerprint
        )
        Resultado.new(movimiento: movimiento, saldo: saldo)
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    rescue Inventario::Ledger::Error => error
      raise Error, error.message
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.revertir!(movimiento:, fecha_efectiva:, actor:, request_key:)
      MovimientoInventarioValorizado.transaction do
        Inventario::Ledger.lock!
        raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
        original = MovimientoInventarioValorizado.lock.find(movimiento.id)
        raise Error, 'No se puede revertir una reversa; no se permiten reversas encadenadas.' if original.tipo == 'reversa'
        if original.tipo == 'apertura' && original.cantidad_base.to_d.zero?
          raise Error, 'La apertura no tiene cantidad ni valor que se deban revertir.'
        end
        request_key = validar_key!(request_key)
        fecha = parsear_fecha(fecha_efectiva)
        direccion = original.direccion == 'entrada' ? 'salida' : 'entrada'
        fingerprint = fingerprint_for(
          original.origen, original.origen_detalle, original.articulo, fecha, 'reversa', direccion,
          BigDecimal(original.cantidad_base.to_s), BigDecimal(original.costo_unitario_funcional.to_s), original, actor
        )
        existente = Inventario::Ledger.buscar_reintento!(request_key: request_key, fingerprint: fingerprint)
        if existente
          saldo_existente = SaldoInventarioValorizado.find_by!(articulo_id: original.articulo_id)
          next Resultado.new(movimiento: existente, saldo: saldo_existente)
        end

        PeriodoFiscal.with_open_period_for!(fecha)
        raise Error, 'El movimiento ya tiene una reversa.' if original.reverso.present?
        raise Error, 'La fecha de reversa no puede ser anterior al movimiento.' if fecha < original.fecha_efectiva
        ultimo = MovimientoInventarioValorizado.where(articulo_id: original.articulo_id).order(fecha_efectiva: :desc, id: :desc).first
        unless ultimo&.id == original.id
          raise Error, 'Solo se puede revertir el último movimiento valorizado del artículo; los reprocesos retroactivos aún no están habilitados.'
        end

        registrar!(
          articulo: original.articulo,
          origen: original.origen,
          origen_detalle: original.origen_detalle,
          direccion: direccion,
          tipo: 'reversa',
          fecha_efectiva: fecha,
          cantidad_base: original.cantidad_base,
          costo_unitario_funcional: original.costo_unitario_funcional,
          actor: actor,
          request_key: request_key,
          reversa_de: original
        )
      end
    rescue PeriodoFiscal::PeriodoCerradoError => error
      raise Error, error.message
    rescue Inventario::Ledger::Error => error
      raise Error, error.message
    rescue ActiveRecord::RecordInvalid => error
      raise Error, error.record.errors.full_messages.to_sentence
    end

    def self.calcular_saldo!(saldo, tipo, direccion, cantidad, costo, reversa_de)
      cantidad_actual = BigDecimal(saldo.cantidad_base.to_s)
      valor_actual = BigDecimal(saldo.valor_funcional.to_s)
      promedio_actual = BigDecimal(saldo.costo_promedio_funcional.to_s)

      if reversa_de
        unless reversa_de.articulo_id == saldo.articulo_id && reversa_de.cantidad_base.to_d == cantidad
          raise Error, 'La reversa debe coincidir con el artículo y cantidad del movimiento original.'
        end
        valor_movimiento = BigDecimal(reversa_de.valor_funcional.to_s)
        costo_movimiento = BigDecimal(reversa_de.costo_unitario_funcional.to_s)
      elsif direccion == 'entrada'
        if cantidad.positive? && (costo.nil? || !costo.positive?)
          raise Error, 'El costo unitario debe ser mayor que cero para una entrada valorizada.'
        end
        if cantidad.zero? && (tipo != 'apertura' || costo.nil? || !costo.zero?)
          raise Error, 'Una entrada sin cantidad solo se permite para una apertura con costo cero.'
        end
        costo_movimiento = costo || BigDecimal('0')
        valor_movimiento = (cantidad * costo_movimiento).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        if cantidad.positive? && !valor_movimiento.positive?
          raise Error, 'La entrada produce un valor funcional menor a la precisión contable permitida.'
        end
      else
        raise Error, 'No se puede valorar una salida sin saldo positivo.' unless cantidad.positive? && cantidad_actual.positive? && promedio_actual.positive?
        raise Error, 'La cantidad de salida supera el saldo valorizado disponible.' if cantidad > cantidad_actual
        raise Error, 'No se acepta costo enviado para una salida; el costo debe derivarse del promedio vigente.' if costo.present? && tipo != 'reversa'
        valor_movimiento = cantidad == cantidad_actual ? valor_actual : (cantidad * promedio_actual).round(DECIMALES_VALOR, BigDecimal::ROUND_HALF_UP)
        costo_movimiento = (valor_movimiento / cantidad).round(DECIMALES_COSTO_MOVIMIENTO, BigDecimal::ROUND_HALF_UP)
      end
      validar_precision!(costo_movimiento, DECIMALES_COSTO_MOVIMIENTO, DIGITOS_ENTEROS_COSTO, 'El costo unitario del movimiento')

      if direccion == 'entrada'
        cantidad_nueva = cantidad_actual + cantidad
        valor_nuevo = valor_actual + valor_movimiento
      else
        cantidad_nueva = cantidad_actual - cantidad
        valor_nuevo = valor_actual - valor_movimiento
        raise Error, 'La salida excede el valor funcional del saldo valorizado.' if valor_nuevo.negative?
      end

      if cantidad_nueva.zero?
        valor_nuevo = BigDecimal('0')
        promedio_nuevo = BigDecimal('0')
      else
        raise Error, 'El saldo valorizado no puede quedar con valor cero y cantidad positiva.' unless valor_nuevo.positive?
        promedio_nuevo = (valor_nuevo / cantidad_nueva).round(DECIMALES_PROMEDIO, BigDecimal::ROUND_HALF_UP)
      end

      validar_precision!(cantidad_nueva, DECIMALES_CANTIDAD, DIGITOS_ENTEROS_CANTIDAD, 'El saldo de cantidad')
      validar_precision!(valor_nuevo, DECIMALES_VALOR, DIGITOS_ENTEROS_VALOR, 'El saldo de valor')
      {
        cantidad_base: cantidad_nueva,
        valor_funcional: valor_nuevo,
        costo_promedio_funcional: promedio_nuevo,
        valor_movimiento: valor_movimiento,
        costo_movimiento: costo_movimiento
      }
    end
    private_class_method :calcular_saldo!

    def self.validar_saldo_existente!(saldo)
      return unless saldo.cantidad_base.to_d.positive?
      return if saldo.valor_funcional.to_d.positive? && saldo.costo_promedio_funcional.to_d.positive?

      raise Error, 'El saldo valorizado existente tiene cantidad sin valor o costo promedio válido; debe corregirse antes de registrar movimientos.'
    end
    private_class_method :validar_saldo_existente!

    def self.validar_fuentes!(articulo, origen, origen_detalle, actor)
      raise Error, 'El artículo debe estar registrado.' unless articulo&.persisted?
      raise Error, 'El origen y su detalle deben estar registrados.' unless origen&.persisted? && origen_detalle&.persisted?
      raise Error, 'El usuario debe estar autenticado.' unless actor&.persisted?
      if origen_detalle.respond_to?(:articulo_id) && origen_detalle.articulo_id != articulo.id
        raise Error, 'El detalle origen no corresponde al artículo indicado.'
      end
    end
    private_class_method :validar_fuentes!

    def self.validar_tipo!(tipo, direccion, origen, origen_detalle, articulo, apertura_detalle, reversa_de)
      raise Error, 'El tipo de movimiento valorizado no es válido.' unless TIPOS.include?(tipo)
      raise Error, 'La dirección del movimiento valorizado no es válida.' unless %w[entrada salida].include?(direccion)
      if tipo == 'apertura'
        consistente = direccion == 'entrada' && origen.is_a?(AperturaInventario) &&
          origen_detalle.is_a?(AperturaInventarioDetalle) &&
          origen_detalle.apertura_inventario_id == origen.id &&
          origen_detalle.articulo_id == articulo.id && apertura_detalle&.id == origen_detalle.id && reversa_de.nil?
        raise Error, 'La identidad del movimiento de apertura no coincide con su detalle y artículo.' unless consistente
      elsif tipo == 'compra'
        consistente = direccion == 'entrada' && origen.is_a?(CabeceraFactura) &&
          origen.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
          origen_detalle.is_a?(DetalleFactura) && origen_detalle.cabecera_factura_id == origen.id &&
          origen_detalle.articulo_id == articulo.id && apertura_detalle.nil? && reversa_de.nil?
        raise Error, 'La identidad del movimiento valorizado de compra no coincide con su factura y línea.' unless consistente
      elsif tipo == 'reversa'
        consistente = reversa_de&.persisted? && reversa_de.articulo_id == articulo.id &&
          reversa_de.tipo != 'reversa' &&
          reversa_de.origen_type == origen.class.name && reversa_de.origen_id == origen.id &&
          reversa_de.origen_detalle_type == origen_detalle.class.name && reversa_de.origen_detalle_id == origen_detalle.id &&
          reversa_de.direccion != direccion && reversa_de.reverso.blank? && apertura_detalle.nil?
        raise Error, 'La reversa debe usar el origen, detalle y artículo del movimiento original y dirección inversa.' unless consistente
      elsif apertura_detalle.present?
        raise Error, 'El detalle de apertura solo puede pertenecer a un movimiento de apertura.'
      end
      raise Error, 'La reversa debe usar el tipo reversa y referir el movimiento original.' if tipo == 'reversa' && reversa_de.blank?
      raise Error, 'Solo un movimiento de reversa puede referir un movimiento anterior.' if tipo != 'reversa' && reversa_de.present?
    end
    private_class_method :validar_tipo!

    def self.apertura_aprobada_para?(articulo)
      MovimientoInventarioValorizado.joins(
        'INNER JOIN apertura_inventario_detalles ON apertura_inventario_detalles.id = movimientos_inventario_valorizados.apertura_inventario_detalle_id',
        'INNER JOIN apertura_inventarios ON apertura_inventarios.id = apertura_inventario_detalles.apertura_inventario_id'
      ).where(
        movimientos_inventario_valorizados: { articulo_id: articulo.id },
        tipo: 'apertura',
        direccion: 'entrada',
        apertura_inventario_detalles: { articulo_id: articulo.id },
        apertura_inventarios: { estado: 'aprobada' }
      ).exists?
    end
    private_class_method :apertura_aprobada_para?

    def self.validar_cantidad!(cantidad, tipo)
      raise Error, 'La cantidad del movimiento valorizado debe ser mayor que cero.' if cantidad.zero? && tipo != 'apertura'
    end
    private_class_method :validar_cantidad!

    def self.validar_key!(key)
      text = key.to_s.strip
      raise Error, 'La clave del movimiento valorizado es obligatoria.' if text.empty? || text.length > 128
      text
    end
    private_class_method :validar_key!

    def self.parsear_fecha(value)
      fecha = value.is_a?(Date) ? value : Date.iso8601(value.to_s)
      raise Error, 'La fecha efectiva del movimiento valorizado no es válida.' unless fecha
      fecha
    rescue ArgumentError, TypeError, Date::Error
      raise Error, 'La fecha efectiva del movimiento valorizado no es válida.'
    end
    private_class_method :parsear_fecha

    def self.fingerprint_for(origen, origen_detalle, articulo, fecha, tipo, direccion, cantidad, costo, reversa_de, actor)
      Inventario::Ledger.fingerprint({
        source_type: origen.class.name,
        source_id: origen.id,
        source_detail_type: origen_detalle.class.name,
        source_detail_id: origen_detalle.id,
        articulo_id: articulo.id,
        fecha_efectiva: fecha,
        tipo: tipo,
        direccion: direccion,
        cantidad_base: cantidad,
        costo_unitario_funcional: costo,
        reversa_de_id: reversa_de&.id,
        actor_id: actor&.id
      })
    end
    private_class_method :fingerprint_for

    def self.decimal_no_negativo(value, message)
      number = BigDecimal(value.to_s)
      raise Error, message unless number.finite? && number >= 0
      number
    rescue ArgumentError, TypeError
      raise Error, message
    end
    private_class_method :decimal_no_negativo

    def self.validar_precision!(number, decimals, integer_digits, label)
      return if number.nil?
      if number.round(decimals, BigDecimal::ROUND_HALF_UP) != number || number.abs >= BigDecimal("1e#{integer_digits}")
        raise Error, "#{label} excede el rango o precisión permitida."
      end
    end
    private_class_method :validar_precision!
  end
end
