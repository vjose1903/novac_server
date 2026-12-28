require 'bigdecimal'

module Inventario
  class ProrrateoCargosCompra
    class Error < StandardError; end

    ESCALA = 6
    UNIDAD = BigDecimal('0.000001')

    # El cargo es un servicio incluido en el total fiscal de la factura. El
    # servidor calcula la distribución; solo la base manual admite asignaciones.
    def self.preparar!(detalles:, configuracion:, contabilidad:)
      filas = Array(detalles)
      ids = filas.map { |d| valor(d, :articulo_id) }.compact
      articulos = Articulo.includes(:tipo_articulo).where(id: ids).index_by(&:id)
      datos = filas.map.with_index do |d, index|
        articulo = articulos[valor(d, :articulo_id).to_i]
        raise Error, "El artículo de la línea #{index + 1} no existe." unless articulo&.tipo_articulo
        cargo = ActiveModel::Type::Boolean.new.cast(valor(d, :es_cargo_indirecto)) == true
        inventariable = MovimientoFisico.inventariable?(articulo)
        raise Error, 'Un cargo indirecto debe registrarse como un servicio, no como inventario.' if cargo && inventariable
        { detalle: d, cargo: cargo, inventariable: inventariable }
      end
      politica_itbis = configuracion&.itbis_recuperable
      tratamientos = filas.map.with_index do |d, i|
        ItbisCompra.resolver_entrada!(politica: politica_itbis, itbis: decimal(valor(d, :itbis), 'ITBIS', cero: true),
          seleccion: valor(d, :itbis_tratamiento), requerido: contabilidad || datos.any? { |fila| fila[:cargo] }, numero: i + 1)
      end

      cargos = datos.select { |d| d[:cargo] }
      politica = configuracion&.cargos_indirectos
      unless cargos.empty? || ConfiguracionInventarioCosteo::CARGOS_INDIRECTOS.include?(politica)
        raise Error, 'Seleccione el tratamiento de los cargos indirectos de compra.'
      end
      base = politica == 'capitalizar_prorrateados' ? configuracion&.base_prorrateo : nil
      total = datos.each_with_index.sum do |d, i|
        next 0 unless d[:cargo]
        neto = decimal(valor(d[:detalle], :total), 'Total de cargo') - decimal(valor(d[:detalle], :itbis), 'ITBIS de cargo', cero: true)
        raise Error, 'El cargo indirecto debe tener un importe neto positivo.' unless neto.positive?
        neto + (politica == 'capitalizar_prorrateados' && tratamientos[i] == 'incluir_en_costo' ? decimal(valor(d[:detalle], :itbis), 'ITBIS de cargo', cero: true) : 0)
      end
      asignaciones = Array.new(filas.length)
      if cargos.any? && politica == 'capitalizar_prorrateados'
        raise Error, 'Seleccione una base válida para prorratear los cargos.' unless ConfiguracionInventarioCosteo::BASES_PRORRATEO.include?(base)
        indices = datos.each_index.select { |i| datos[i][:inventariable] && !datos[i][:cargo] }
        raise Error, 'Para capitalizar cargos debe haber artículos inventariables en la factura.' if indices.empty?
        if base == 'asignacion_manual'
          indices.each do |i|
            asignaciones[i] = decimal(valor(filas[i], :cargo_indirecto_asignado_divisa), 'Asignación manual', cero: true)
          end
          raise Error, 'Las asignaciones manuales deben sumar exactamente el cargo capitalizable.' unless indices.sum { |i| asignaciones[i] } == total
        else
          pesos = indices.map do |i|
            d = filas[i]
            if base == 'valor_compra'
              decimal(valor(d, :total), 'Total de artículo') - decimal(valor(d, :itbis), 'ITBIS', cero: true)
            else
              # La cantidad base se recalcula en el servidor usando las medidas del artículo.
              CompraValorizada.cantidad_base!(nil, articulo: articulos[valor(d, :articulo_id).to_i],
                cantidad_comercial: valor(d, :cantidad), unidad: valor(d, :unidad),
                cantidad_en_unidades: valor(d, :cantidad_en_unidades))
            end
          end
          raise Error, 'La base de distribución debe ser positiva para cada artículo.' unless pesos.all?(&:positive?)
          partes = distribuir(total, pesos)
          indices.each_with_index { |i, j| asignaciones[i] = partes[j] }
        end
      end
      { politica: politica, base: base, itbis: politica_itbis, total: cargos.any? ? total : nil,
        asignaciones: asignaciones, cargos: datos.map { |d| d[:cargo] }, tratamientos_itbis: tratamientos }
    rescue CompraValorizada::Error, ItbisCompra::Error => error
      raise Error, error.message
    end

    def self.distribuir(total, pesos)
      suma = pesos.sum
      unidades = (total / UNIDAD).to_i
      exactos = pesos.map { |p| BigDecimal(unidades.to_s) * p / suma }
      enteros = exactos.map(&:floor)
      faltan = unidades - enteros.sum
      orden = exactos.each_index.sort_by { |i| [-(exactos[i] - enteros[i]), i] }
      orden.first(faltan).each { |i| enteros[i] += 1 }
      enteros.map { |n| BigDecimal(n.to_s) * UNIDAD }
    end

    def self.valor(d, key)
      d[key] || d[key.to_s]
    end

    def self.decimal(value, label, cero: false)
      return BigDecimal('0') if value.blank? && cero
      n = BigDecimal(value.to_s)
      unless n.finite? && n >= 0 && n < BigDecimal('100000000000000') && n.round(ESCALA) == n
        raise Error, "#{label} debe ser un importe no negativo de hasta seis decimales."
      end
      n
    rescue ArgumentError, TypeError
      raise Error, "#{label} no es un importe válido."
    end
    private_class_method :valor, :decimal, :distribuir
  end
end
