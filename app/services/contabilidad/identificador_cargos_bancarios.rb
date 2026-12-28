module Contabilidad
  class IdentificadorCargosBancarios
    Error = ConciliacionBancaria::ErrorOperacion

    def self.serializar(registro)
      return nil unless registro

      { id: registro.id, tipo: registro.tipo, motivo: registro.motivo,
        detalle_asiento_contable_id: registro.detalle_asiento_contable_id,
        cuenta_contrapartida_id: registro.cuenta_contrapartida_id, codigo_asiento: registro.codigo_asiento,
        fecha_libro: registro.fecha_libro, clasificacion: registro.clasificacion_snapshot, monto: registro.monto_snapshot.to_s('F'), usuario_id: registro.usuario_id }
    end

    def candidatos(id:, partida_id:)
      con = ::ConciliacionBancaria.find(id)
      partida = con.partidas_extractos_bancarios.find(partida_id)
      return [] unless con.estado == 'abierta' && con.configuracion_moneda_extranjera_id.nil?
      return [] if partida.identificacion_cargo_bancario || partida.conciliaciones_bancarias_matches.activos.exists?

      ::DetalleAsientoContable.joins(:cabeza_asiento_contable)
        .where(cuenta_contable_auxiliar_id: con.cuenta_contable_id)
        .where(cabezas_asientos_contables: { estado: true, is_validated: true, tipo: AsientoContable.manual,
          periodo_fiscal_id: con.periodo_fiscal_id, fecha_equivalente: con.fecha_desde..con.fecha_hasta })
        .map do |detalle|
          begin
            tipo, contra = validar!(con, partida, detalle)
            cabeza = detalle.cabeza_asiento_contable
            { detalle_asiento_contable_id: detalle.id, tipo: tipo, codigo_asiento: cabeza.codigo,
              fecha: cabeza.fecha_equivalente, cuenta_contrapartida_id: contra.id,
              cuenta_contrapartida: contra.label, monto: firmado(detalle).to_s('F') }
          rescue Error
            nil
          end
        end.compact
    end

    def registrar!(id:, partida_id:, atributos:, actor:)
      raise Error, 'Usuario inactivo.' unless actor&.estado?
      tipo, motivo, clave = atributos.values_at(:tipo, :motivo, :request_key).map { |v| v.to_s.strip }
      unless %w[comision interes].include?(tipo) && motivo.present? && motivo.length <= 500 &&
          clave.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
        raise Error, 'Tipo, motivo o clave de solicitud inválidos.'
      end
      ::IdentificacionCargoBancario.transaction do
        con = ::ConciliacionBancaria.lock.find(id)
        partida = con.partidas_extractos_bancarios.lock.find(partida_id)
        anterior = ::IdentificacionCargoBancario.find_by(request_key: clave)
        if anterior
          unless anterior.partida_extracto_bancario_id == partida.id && anterior.tipo == tipo &&
              anterior.motivo == motivo && anterior.usuario_id == actor.id &&
              anterior.detalle_asiento_contable_id.to_s == atributos[:detalle_asiento_contable_id].to_s
            raise Error, 'La clave ya corresponde a otra identificación.'
          end
          matches = partida.conciliaciones_bancarias_matches.where(detalle_asiento_contable_id: anterior.detalle_asiento_contable_id).order(:id)
          next({ identificacion: self.class.serializar(anterior), match: matches.last && ConciliacionBancaria.new.send(:serializar_match, matches.last) })
        end
        raise Error, 'Solo se admite una conciliación local abierta.' unless con.estado == 'abierta' && con.configuracion_moneda_extranjera_id.nil?
        raise Error, 'La partida ya tiene identificación.' if partida.identificacion_cargo_bancario
        Contabilidad::AdvisoryLock.acquire!('clasificacion-financiera-cuentas')
        previo = ::DetalleAsientoContable.find(atributos[:detalle_asiento_contable_id])
        cabeza = ::CabezaAsientoContable.lock.find(previo.cabeza_asiento_contable_id)
        ::DetalleAsientoContable.where(cabeza_asiento_contable_id: cabeza.id).order(:id).lock.load
        detalle = ::DetalleAsientoContable.find(previo.id)
        tipo_real, contra, clasificacion = validar!(con, partida, detalle)
        raise Error, 'El tipo no corresponde a la contrapartida aprobada.' unless tipo == tipo_real

        match = ConciliacionBancaria.new.emparejar!(conciliacion_id: con.id, partida_id: partida.id, detalle_id: detalle.id, actor: actor)
        registro = ::IdentificacionCargoBancario.create!(partida_extracto_bancario: partida, detalle_asiento_contable: detalle,
          cuenta_contrapartida: contra, usuario: actor, tipo: tipo, motivo: motivo, request_key: clave,
          monto_snapshot: firmado(detalle), fecha_libro: detalle.cabeza_asiento_contable.fecha_equivalente,
          codigo_asiento: detalle.cabeza_asiento_contable.codigo.to_s, clasificacion_snapshot: clasificacion)
        { identificacion: self.class.serializar(registro), match: match }
      end
    rescue ActiveRecord::RecordInvalid => e
      raise Error, e.record.errors.full_messages.to_sentence
    rescue ActiveRecord::RecordNotUnique
      raise Error, 'La identificación o la clave ya está registrada.'
    end

    private

    def firmado(detalle)
      (detalle.valor_debito || 0).to_d - (detalle.valor_credito || 0).to_d
    end

    def validar!(con, partida, detalle)
      cabeza = detalle.cabeza_asiento_contable
      unless cabeza&.estado? && cabeza.is_validated? && cabeza.tipo == AsientoContable.manual &&
          cabeza.periodo_fiscal_id == con.periodo_fiscal_id && cabeza.fecha_equivalente&.between?(con.fecha_desde, con.fecha_hasta) &&
          detalle.cuenta_contable_auxiliar_id == con.cuenta_contable_id && firmado(detalle) == partida.monto.to_d &&
          detalle.valor_debito.nil? != detalle.valor_credito.nil?
        raise Error, 'La línea bancaria debe coincidir exactamente con un asiento manual validado del período.'
      end
      lineas = cabeza.detalles_asientos_contables.to_a
      raise Error, 'El asiento debe tener exactamente una contrapartida.' unless lineas.size == 2
      otra = lineas.find { |d| d.id != detalle.id }
      contra = otra&.cuenta_contable_auxiliar
      unless contra&.estado? && !contra.is_control && contra.tipo == 'N' &&
          otra.valor_debito.nil? != otra.valor_credito.nil? && firmado(otra) == -firmado(detalle)
        raise Error, 'La contrapartida debe ser nominal, activa, auxiliar y compensar el banco.'
      end
      clasificacion = ClasificacionesFinancierasCuentas.new.categoria_resultados(cuenta: contra, fecha: cabeza.fecha_equivalente)
      categoria = clasificacion&.dig(:categoria)
      tipo = if firmado(detalle).negative? && categoria == 'gasto_financiero'
        'interes'
      elsif firmado(detalle).positive? && %w[ingreso otros_ingresos].include?(categoria)
        'interes'
      elsif firmado(detalle).negative? && %w[gasto otros_gastos].include?(categoria)
        'comision'
      end
      raise Error, 'La clasificación financiera de la contrapartida no admite este cargo.' unless tipo
      [tipo, contra, clasificacion]
    end
  end
end
