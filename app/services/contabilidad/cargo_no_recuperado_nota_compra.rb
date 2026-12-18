require 'bigdecimal'

module Contabilidad
  class CargoNoRecuperadoNotaCompra
    def self.calcular!(nota, plantilla)
      total = nota.detalles.sum do |detalle|
        asignado = detalle.cargo_indirecto_origen_divisa_snapshot
        next 0.to_d if asignado.nil?

        asignado = asignado.to_d
        recuperado = detalle.importe_otros.to_d
        unless detalle.naturaleza == 'devolucion_fisica' && asignado >= recuperado &&
            detalle.detalle_factura.cargo_indirecto_asignado_divisa.to_d >= asignado &&
            detalle.tasa_factura_snapshot.to_d.positive?
          raise AsientosAutomaticos::ReglaIncompletaError, ['La devolución no conserva un cargo histórico válido.']
        end
        ((asignado - recuperado) * detalle.tasa_factura_snapshot.to_d).round(6, BigDecimal::ROUND_HALF_UP)
      end
      if total.positive?
        linea = plantilla.lineas_plantillas_asientos_automaticos.find do |l|
          l.rol_contable_semantico == 'cargo_no_recuperado_compra' && l.ambito == 'documento' &&
            l.lado == 'debito' && l.selector_tipo == 'cuenta_fija' && l.cuenta_contable&.estado? && !l.cuenta_contable.is_control
        end
        raise AsientosAutomaticos::ReglaIncompletaError, ['Configure la cuenta de cargo de compra no recuperado antes de procesar la nota.'] unless linea
      end
      total
    end
  end
end
