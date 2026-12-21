class SecuenciaFactura < ApplicationRecord
  belongs_to :tipo_factura
  # ========================================================================================================================

  # Las secuencias de documentos propios (conduce 15, produccion 16, recibo 17) se identifican SIEMPRE por `tipo_factura_id`
  # (nunca por el id de la fila). La migracion 20261208000000 crea un indice unico sobre tipo_factura_id (una fila por tipo).
  # Este codigo funciona con o sin ese indice: si por no haberse aplicado la migracion hubiera filas repetidas para un tipo,
  # se usa siempre la de menor id, tanto al leer como al incrementar, para que ambas operaciones apunten a la misma fila.
  def self.por_tipo(tipo_factura_id)
    where(tipo_factura_id: tipo_factura_id).order(:id)
  end

  # Fila de la secuencia con FOR UPDATE (debe llamarse dentro de la transaccion del documento) o nil si no existe.
  def self.bloquear(tipo_factura_id)
    por_tipo(tipo_factura_id).lock.first
  end

  # Siguiente numero (formateado) para el tipo. Para que dos documentos concurrentes no reciban el mismo numero se debe
  # llamar DESPUES de `bloquear` en la misma transaccion; el incremento lo hace `updateSecuencias`.
  def self.find_secuencia(tipo_factura_id)
    actual_secuencia_conduce = por_tipo(tipo_factura_id).first

    if actual_secuencia_conduce == [] || actual_secuencia_conduce == nil
      next_secuencia_conduce = 1
    else
      next_secuencia_conduce = (actual_secuencia_conduce["secuencia"] || 0) + 1
    end

    numero_secuencia = ("%05d" % next_secuencia_conduce)
    return numero_secuencia
  end
end
