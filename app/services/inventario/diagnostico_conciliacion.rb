require 'bigdecimal'

module Inventario
  class DiagnosticoConciliacion
    PAGINA_POR_DEFECTO = 1
    LIMITE_PAGINA = 1_000_000
    REGISTROS_POR_DEFECTO = 50
    LIMITE_REGISTROS = 100

    class Error < StandardError; end

    def listar(articulo_id: nil, page: nil, per_page: nil, q: nil)
      pagina, por_pagina = paginacion(page, per_page)
      return detalle_articulo(articulo_id, pagina, por_pagina) if articulo_id.present?

      listar_articulos(pagina, por_pagina, q)
    end

    private

    def listar_articulos(pagina, por_pagina, busqueda)
      articulos = articulos_inventariables
      articulos = articulos.where('articulos.nombre ILIKE ?', "%#{Articulo.sanitize_sql_like(busqueda.to_s.strip)}%") if busqueda.present?
      total = articulos.count(:id)
      offset = (pagina - 1) * por_pagina
      registros = if offset >= total
        []
      else
        articulos.order(:id).offset(offset).limit(por_pagina).to_a
      end
      ids = registros.map(&:id)

      existencias_valorizadas = SaldoInventarioValorizado.where(articulo_id: ids).index_by(&:articulo_id)
      conteos_fisicos = MovimientosInventario.where(articulo_id: ids).group(:articulo_id).count
      conteos_valorizados = MovimientoInventarioValorizado.where(articulo_id: ids).group(:articulo_id).count

      {
        articulos: registros.map do |articulo|
          resumen_articulo(
            articulo,
            existencias_valorizadas[articulo.id],
            conteos_fisicos[articulo.id] || 0,
            conteos_valorizados[articulo.id] || 0
          )
        end,
        paginacion: metadatos_paginacion(pagina, por_pagina, total),
        diagnosticos: diagnosticos_generales
      }
    end

    def detalle_articulo(articulo_id, pagina, por_pagina)
      articulo = articulos_inventariables.find_by(id: articulo_id)
      raise Error, 'No se encontró un artículo inventariable con ese ID.' unless articulo

      saldo = SaldoInventarioValorizado.find_by(articulo_id: articulo.id)
      fisicos = MovimientosInventario.where(articulo_id: articulo.id).order(id: :desc)
      valorizados = MovimientoInventarioValorizado.where(articulo_id: articulo.id).order(id: :desc)
      total_fisicos = fisicos.count
      total_valorizados = valorizados.count
      offset = (pagina - 1) * por_pagina
      fisicos_pagina = offset >= total_fisicos ? [] : fisicos.offset(offset).limit(por_pagina).to_a
      valorizados_pagina = offset >= total_valorizados ? [] : valorizados.offset(offset).limit(por_pagina).to_a
      vinculos_fisicos = contrapartes_valorizadas(articulo.id, fisicos_pagina)
      vinculos_valorizados = contrapartes_fisicas(articulo.id, valorizados_pagina)
      facturas = facturas_con_detalles(fisicos_pagina)

      {
        articulo: resumen_articulo(articulo, saldo, total_fisicos, total_valorizados),
        movimientos_fisicos: {
          registros: fisicos_pagina.map do |movimiento|
            serializar_movimiento_fisico(movimiento, vinculos_fisicos, facturas, articulo.id)
          end,
          paginacion: metadatos_paginacion(pagina, por_pagina, total_fisicos)
        },
        movimientos_valorizados: {
          registros: valorizados_pagina.map do |movimiento|
            serializar_movimiento_valorizado(movimiento, vinculos_valorizados)
          end,
          paginacion: metadatos_paginacion(pagina, por_pagina, total_valorizados)
        },
        diagnosticos: diagnosticos_generales
      }
    rescue ActiveRecord::RecordNotFound
      raise Error, 'No se encontró un artículo inventariable con ese ID.'
    end

    def resumen_articulo(articulo, saldo, total_fisicos, total_valorizados)
      saldo_valorizado = if saldo
        {
          cantidad_base: saldo.cantidad_base,
          valor_funcional: saldo.valor_funcional,
          costo_promedio_funcional: saldo.costo_promedio_funcional,
          estado: 'disponible'
        }
      else
        {
          cantidad_base: nil,
          valor_funcional: nil,
          costo_promedio_funcional: nil,
          estado: 'no_verificable',
          causa: 'No existe un saldo valorizado registrado para el artículo.'
        }
      end

      {
        articulo_id: articulo.id,
        nombre: articulo.nombre,
        estado: articulo.estado,
        saldo_fisico: articulo.existencia,
        saldo_valorizado: saldo_valorizado,
        total_movimientos_fisicos: total_fisicos,
        total_movimientos_valorizados: total_valorizados
      }
    end

    def serializar_movimiento_fisico(movimiento, vinculos, facturas, articulo_id)
      clave = clave_movimiento_fisico(movimiento)
      vinculo = vinculos[:unicos][clave]
      vinculo ||= contraparte_reversa_fisica(movimiento, articulo_id) if movimiento.reversa_de_id.present?
      estado, causa = if legado?(movimiento)
        ['legado', 'El movimiento fue marcado como histórico; no se reconstruye su documento origen.']
      elsif vinculo
        ['vinculado', nil]
      elsif movimiento.reversa_de_id.present?
        ['no_verificable', 'No se pudo verificar que ambas reversas apunten a movimientos originales emparejados entre sí.']
      elsif vinculos[:ambiguos][clave]
        ['no_verificable', 'Hay más de una contraparte posible con la misma identidad; no se elige una automáticamente.']
      elsif compra_fisica?(movimiento, facturas, articulo_id)
        ['sin_contraparte_valorizada', 'La entrada física de compra tiene identidad de origen, pero no existe movimiento valorizado coincidente.']
      elsif venta_fisica?(movimiento, facturas, articulo_id)
        ['sin_contraparte_valorizada', 'La salida física de venta tiene identidad de origen, pero no existe movimiento valorizado coincidente.']
      elsif identidad_completa?(movimiento)
        ['no_verificable', 'No existe contraparte valorizada exacta; el evento no pertenece a un flujo con conciliación automática verificable.']
      else
        ['no_verificable', 'El movimiento no conserva identidad estructurada suficiente para buscar una contraparte exacta.']
      end

      {
        id: movimiento.id,
        accion: movimiento.accion,
        evento: movimiento.evento,
        cantidad_base: movimiento.cantidad_en_unidades,
        fecha_efectiva: movimiento.fecha_efectiva,
        origen_type: movimiento.origen_type,
        origen_id: movimiento.origen_id,
        origen_detalle_type: movimiento.origen_detalle_type,
        origen_detalle_id: movimiento.origen_detalle_id,
        reversa_de_id: movimiento.reversa_de_id,
        estado_vinculo: estado,
        movimiento_valorizado_id: vinculo&.id,
        causa: causa
      }
    end

    def serializar_movimiento_valorizado(movimiento, vinculos)
      clave = clave_movimiento_valorizado(movimiento)
      vinculo = vinculos[:unicos][clave]
      vinculo ||= contraparte_reversa_valorizada(movimiento, movimiento.articulo_id) if movimiento.reversa_de_id.present?
      estado, causa = if vinculo
        ['vinculado', nil]
      elsif movimiento.reversa_de_id.present?
        ['no_verificable', 'No se pudo verificar que ambas reversas apunten a movimientos originales emparejados entre sí.']
      elsif vinculos[:ambiguos][clave]
        ['no_verificable', 'Hay más de una contraparte posible con la misma identidad; no se elige una automáticamente.']
      elsif identidad_completa?(movimiento)
        ['no_verificable', 'No existe contraparte física con identidad, dirección y cantidad exactas.']
      else
        ['no_verificable', 'El movimiento valorizado no conserva identidad suficiente para conciliarlo con un movimiento físico.']
      end

      {
        id: movimiento.id,
        tipo: movimiento.tipo,
        direccion: movimiento.direccion,
        cantidad_base: movimiento.cantidad_base,
        costo_unitario_funcional: movimiento.costo_unitario_funcional,
        valor_funcional: movimiento.valor_funcional,
        fecha_efectiva: movimiento.fecha_efectiva,
        origen_type: movimiento.origen_type,
        origen_id: movimiento.origen_id,
        origen_detalle_type: movimiento.origen_detalle_type,
        origen_detalle_id: movimiento.origen_detalle_id,
        reversa_de_id: movimiento.reversa_de_id,
        estado_vinculo: estado,
        movimiento_fisico_id: vinculo&.id,
        causa: causa
      }
    end

    def contraparte_reversa_fisica(movimiento, articulo_id)
      original_fisico = MovimientosInventario.find_by(id: movimiento.reversa_de_id, articulo_id: articulo_id)
      return nil unless original_fisico && original_fisico.reversa_de_id.nil? &&
        original_fisico.origen_type == movimiento.origen_type && original_fisico.origen_id == movimiento.origen_id &&
        original_fisico.origen_detalle_type == movimiento.origen_detalle_type && original_fisico.origen_detalle_id == movimiento.origen_detalle_id &&
        original_fisico.cantidad_en_unidades.to_d == movimiento.cantidad_en_unidades.to_d &&
        OperadoresMovimiento.return_operador(original_fisico.accion) != OperadoresMovimiento.return_operador(movimiento.accion)

      pareja_original = buscar_pareja_original_unica(
        articulo_id: articulo_id,
        origen_type: original_fisico.origen_type,
        origen_id: original_fisico.origen_id,
        detalle_type: original_fisico.origen_detalle_type,
        detalle_id: original_fisico.origen_detalle_id,
        cantidad: original_fisico.cantidad_en_unidades,
        accion_fisica: OperadoresMovimiento.return_operador(original_fisico.accion)
      )
      return nil unless pareja_original && pareja_original[:fisico].id == original_fisico.id

      original_valorizado = pareja_original[:valorizado]

      candidatas = MovimientoInventarioValorizado.where(
        articulo_id: articulo_id,
        reversa_de_id: original_valorizado.id
      ).limit(2).to_a
      return nil unless candidatas.length == 1

      candidata = candidatas.first
      return nil unless candidata.tipo == 'reversa' &&
        candidata.origen_type == movimiento.origen_type && candidata.origen_id == movimiento.origen_id &&
        candidata.origen_detalle_type == movimiento.origen_detalle_type && candidata.origen_detalle_id == movimiento.origen_detalle_id &&
        candidata.cantidad_base.to_d == movimiento.cantidad_en_unidades.to_d &&
        candidata.direccion == (original_valorizado.direccion == 'entrada' ? 'salida' : 'entrada')

      candidata
    end

    def contraparte_reversa_valorizada(movimiento, articulo_id)
      original_valorizado = MovimientoInventarioValorizado.find_by(id: movimiento.reversa_de_id, articulo_id: articulo_id)
      return nil unless original_valorizado && original_valorizado.reversa_de_id.nil? &&
        original_valorizado.origen_type == movimiento.origen_type && original_valorizado.origen_id == movimiento.origen_id &&
        original_valorizado.origen_detalle_type == movimiento.origen_detalle_type && original_valorizado.origen_detalle_id == movimiento.origen_detalle_id &&
        original_valorizado.cantidad_base.to_d == movimiento.cantidad_base.to_d && original_valorizado.direccion != movimiento.direccion

      pareja_original = buscar_pareja_original_unica(
        articulo_id: articulo_id,
        origen_type: original_valorizado.origen_type,
        origen_id: original_valorizado.origen_id,
        detalle_type: original_valorizado.origen_detalle_type,
        detalle_id: original_valorizado.origen_detalle_id,
        cantidad: original_valorizado.cantidad_base,
        accion_fisica: original_valorizado.direccion == 'entrada' ? '+' : '-'
      )
      return nil unless pareja_original && pareja_original[:valorizado].id == original_valorizado.id

      original_fisico = pareja_original[:fisico]

      candidatas = MovimientosInventario.where(
        articulo_id: articulo_id,
        reversa_de_id: original_fisico.id
      ).limit(2).to_a
      return nil unless candidatas.length == 1

      candidata = candidatas.first
      return nil unless candidata.origen_type == movimiento.origen_type && candidata.origen_id == movimiento.origen_id &&
        candidata.origen_detalle_type == movimiento.origen_detalle_type && candidata.origen_detalle_id == movimiento.origen_detalle_id &&
        candidata.cantidad_en_unidades.to_d == movimiento.cantidad_base.to_d &&
        OperadoresMovimiento.return_operador(candidata.accion) == (OperadoresMovimiento.return_operador(original_fisico.accion) == '+' ? '-' : '+')

      candidata
    end

    # Busca la pareja original usando la identidad persistida completa, sin
    # depender de que esos registros aparezcan en la página que se serializa.
    def buscar_pareja_original_unica(articulo_id:, origen_type:, origen_id:, detalle_type:, detalle_id:, cantidad:, accion_fisica:)
      return nil if origen_type.blank? || origen_id.blank? || detalle_type.blank? || detalle_id.blank?

      identidad = {
        articulo_id: articulo_id,
        origen_type: origen_type,
        origen_id: origen_id,
        origen_detalle_type: detalle_type,
        origen_detalle_id: detalle_id,
        reversa_de_id: nil
      }
      fisicos = MovimientosInventario.where(identidad)
        .where(cantidad_en_unidades: cantidad, accion: OperadoresMovimiento.return_tipo(accion_fisica))
        .limit(2).to_a
      direccion_valorizada = accion_fisica == '+' ? 'entrada' : 'salida'
      valorizados = MovimientoInventarioValorizado.where(identidad)
        .where(cantidad_base: cantidad, direccion: direccion_valorizada)
        .where.not(tipo: 'reversa')
        .limit(2).to_a
      return nil unless fisicos.length == 1 && valorizados.length == 1

      { fisico: fisicos.first, valorizado: valorizados.first }
    end

    def contrapartes_valorizadas(articulo_id, movimientos)
      identidades = pares_identidad(movimientos)
      return {} if identidades.empty?

      origenes = relacion_por_identidad(MovimientosInventario.where(articulo_id: articulo_id), identidades).to_a
      candidates = relacion_por_identidad(MovimientoInventarioValorizado.where(articulo_id: articulo_id), identidades).to_a
      mapear_vinculos_unicos(movimientos, origenes, candidates, method(:clave_movimiento_fisico), method(:clave_movimiento_valorizado))
    end

    def contrapartes_fisicas(articulo_id, movimientos)
      identidades = pares_identidad(movimientos)
      return {} if identidades.empty?

      origenes = relacion_por_identidad(MovimientoInventarioValorizado.where(articulo_id: articulo_id), identidades).to_a
      candidates = relacion_por_identidad(MovimientosInventario.where(articulo_id: articulo_id), identidades).to_a
      mapear_vinculos_unicos(movimientos, origenes, candidates, method(:clave_movimiento_valorizado), method(:clave_movimiento_fisico))
    end

    def mapear_vinculos_unicos(pagina, todos_origenes, todos_destinos, clave_origen, clave_destino)
      origenes_por_clave = todos_origenes.reject { |registro| registro.reversa_de_id.present? }
        .group_by { |registro| clave_origen.call(registro) }
      destinos_por_clave = todos_destinos.reject { |registro| registro.reversa_de_id.present? }
        .group_by { |registro| clave_destino.call(registro) }

      vinculos = {}
      ambiguos = {}
      pagina.each do |origen|
        next if origen.reversa_de_id.present?

        clave = clave_origen.call(origen)
        candidatos_origen = origenes_por_clave[clave] || []
        candidatos_destino = destinos_por_clave[clave] || []
        if candidatos_origen.length > 1 || candidatos_destino.length > 1
          ambiguos[clave] = true
          next
        end
        next unless candidatos_origen.length == 1 && candidatos_destino.length == 1

        vinculos[clave] = candidatos_destino.first
      end
      { unicos: vinculos, ambiguos: ambiguos }
    end

    def relacion_por_identidad(relacion, identidades)
      tabla = relacion.klass.arel_table
      condicion = identidades.map do |origen_type, origen_id, detalle_type, detalle_id|
        tabla[:origen_type].eq(origen_type)
          .and(tabla[:origen_id].eq(origen_id))
          .and(tabla[:origen_detalle_type].eq(detalle_type))
          .and(tabla[:origen_detalle_id].eq(detalle_id))
      end.reduce { |combinada, actual| combinada.or(actual) }
      relacion.where(condicion)
    end

    def pares_identidad(movimientos)
      movimientos.map do |movimiento|
        [
          movimiento.origen_type, movimiento.origen_id,
          movimiento.origen_detalle_type, movimiento.origen_detalle_id
        ]
      end.select do |origen_type, origen_id, detalle_type, detalle_id|
        origen_type.present? && origen_id.present? && detalle_type.present? && detalle_id.present?
      end.uniq
    end

    def clave_movimiento_fisico(movimiento)
      [
        movimiento.origen_type, movimiento.origen_id,
        movimiento.origen_detalle_type, movimiento.origen_detalle_id,
        movimiento.reversa_de_id.present?,
        OperadoresMovimiento.return_operador(movimiento.accion) == '+' ? 'entrada' : 'salida',
        cantidad_clave(movimiento.cantidad_en_unidades)
      ]
    end

    def clave_movimiento_valorizado(movimiento)
      [
        movimiento.origen_type, movimiento.origen_id,
        movimiento.origen_detalle_type, movimiento.origen_detalle_id,
        movimiento.reversa_de_id.present?, movimiento.direccion,
        cantidad_clave(movimiento.cantidad_base)
      ]
    end

    def cantidad_clave(cantidad)
      BigDecimal(cantidad.to_s).round(Inventario::MovimientoFisico::PRECISION_CANTIDAD)
    rescue ArgumentError, TypeError
      nil
    end

    def legado?(movimiento)
      snapshot = movimiento.origen_snapshot
      movimiento.evento.to_s == 'legacy' || (snapshot.is_a?(Hash) && snapshot['legacy'] == true)
    end

    def identidad_completa?(movimiento)
      movimiento.origen_type.present? && movimiento.origen_id.present? &&
        movimiento.origen_detalle_type.present? && movimiento.origen_detalle_id.present?
    end

    def facturas_con_detalles(movimientos)
      ids_cabeceras = movimientos.select do |movimiento|
        movimiento.origen_type == 'CabeceraFactura' && movimiento.origen_id.present?
      end.map(&:origen_id).uniq
      ids_detalles = movimientos.select do |movimiento|
        movimiento.origen_detalle_type == 'DetalleFactura' && movimiento.origen_detalle_id.present?
      end.map(&:origen_detalle_id).uniq

      facturas = CabeceraFactura.where(id: ids_cabeceras).pluck(:id, :tipo).each_with_object({}) do |(id, tipo), mapa|
        mapa[id] = tipo.to_s.downcase
      end
      detalles = DetalleFactura.where(id: ids_detalles).pluck(:id, :cabecera_factura_id, :articulo_id).each_with_object({}) do |(id, cabecera_id, articulo_id), mapa|
        mapa[id] = [cabecera_id, articulo_id]
      end
      { tipos: facturas, detalles: detalles }
    end

    def compra_fisica?(movimiento, compras, articulo_id)
      return false unless movimiento.evento == 'factura_entrada' &&
        OperadoresMovimiento.return_operador(movimiento.accion) == '+' &&
        movimiento.origen_type == 'CabeceraFactura' && movimiento.origen_detalle_type == 'DetalleFactura' &&
        movimiento.origen_id.present? && movimiento.origen_detalle_id.present?

      detalle = compras[:detalles][movimiento.origen_detalle_id]
      compras[:tipos][movimiento.origen_id] == TiposFacturasDescripcion.compra.to_s.downcase &&
        detalle == [movimiento.origen_id, articulo_id] && movimiento.cantidad_en_unidades.to_d.positive?
    end

    def venta_fisica?(movimiento, facturas, articulo_id)
      return false unless movimiento.evento == 'factura_salida' &&
        OperadoresMovimiento.return_operador(movimiento.accion) == '-' &&
        movimiento.origen_type == 'CabeceraFactura' && movimiento.origen_detalle_type == 'DetalleFactura' &&
        movimiento.origen_id.present? && movimiento.origen_detalle_id.present?

      detalle = facturas[:detalles][movimiento.origen_detalle_id]
      facturas[:tipos][movimiento.origen_id] == 'venta' &&
        detalle == [movimiento.origen_id, articulo_id] && movimiento.cantidad_en_unidades.to_d.positive?
    end

    def articulos_inventariables
      Articulo.joins(:tipo_articulo)
        .where.not(tipo_articulos: { tipo: TipoArticuloType.servicio })
        .where.not(articulos: { nombre: 'Transporte' })
    end

    def paginacion(page, per_page)
      pagina = Integer(page.presence || PAGINA_POR_DEFECTO)
      por_pagina = Integer(per_page.presence || REGISTROS_POR_DEFECTO)
      raise Error, "La página debe estar entre 1 y #{LIMITE_PAGINA}." unless pagina.between?(1, LIMITE_PAGINA)
      raise Error, "per_page debe estar entre 1 y #{LIMITE_REGISTROS}." unless por_pagina.between?(1, LIMITE_REGISTROS)

      [pagina, por_pagina]
    rescue ArgumentError, TypeError
      raise Error, 'Los parámetros de paginación deben ser enteros válidos.'
    end

    def metadatos_paginacion(pagina, por_pagina, total)
      {
        pagina: pagina,
        por_pagina: por_pagina,
        total_registros: total,
        total_paginas: (total.to_f / por_pagina).ceil
      }
    end

    def diagnosticos_generales
      [
        'El reporte no reconstruye costos históricos ni crea o corrige movimientos.',
        'Las facturas normales de venta y las devoluciones de notas de crédito emparejan sus movimientos físicos con WAC por origen, detalle, cantidad y dirección; conduces, facturas adelantadas, devoluciones de compra y producción todavía requieren valoración propia.',
        'Una devolución de venta legacy sin salida WAC de origen queda sin valorización verificable; la cancelación de una nota bloquea si el sufijo del ledger tiene movimientos posteriores no compensados o intercalados.',
        'Las aperturas físicas legacy o sin vínculo estructurado no se emparejan por fecha, texto ni cantidad; se reportan como no verificables.'
      ]
    end
  end
end
