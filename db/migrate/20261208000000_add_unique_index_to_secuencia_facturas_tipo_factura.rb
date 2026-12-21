# Invariante: UNA fila de secuencia_facturas por tipo_factura_id (TipoFactura has_one :secuencia_factura; los seeds usan
# find_or_create_by!(tipo_factura_id:); no existe endpoint que cree filas adicionales; ver docs/secuencias-preflight.md).
#
# up:   primero verifica (solo SELECT) que no existan tipos repetidos. Si los hay ABORTA con un mensaje claro sin tocar ningun dato:
#       no elimina, fusiona ni repara filas. Si no hay repetidos reemplaza el indice no unico por uno unico (mismo nombre).
# down: restaura el indice no unico original. No toca datos.
# Antes de desplegar ejecute la consulta 2 de docs/secuencias-preflight.md (debe devolver 0 filas).
class AddUniqueIndexToSecuenciaFacturasTipoFactura < ActiveRecord::Migration[7.2]
  INDICE = 'index_secuencia_facturas_on_tipo_factura_id'.freeze

  def up
    repetidos = select_rows(<<~SQL.squish)
      SELECT tipo_factura_id, COUNT(*) AS filas, STRING_AGG(id::text, ',' ORDER BY id) AS ids
      FROM secuencia_facturas
      GROUP BY tipo_factura_id
      HAVING COUNT(*) > 1
      ORDER BY tipo_factura_id
    SQL

    if repetidos.any?
      detalle = repetidos.map { |tipo, filas, ids| "tipo_factura_id #{tipo.inspect}: #{filas} filas (ids #{ids})" }.join('; ')
      raise ActiveRecord::MigrationError,
            "No se creo el indice unico de secuencia_facturas(tipo_factura_id): existen tipos con filas repetidas (#{detalle}). " \
            'No se modifico ningun dato. Depure las filas repetidas con un procedimiento aprobado (ver docs/secuencias-preflight.md) y reintente.'
    end

    remove_index :secuencia_facturas, name: INDICE, if_exists: true
    add_index :secuencia_facturas, :tipo_factura_id, unique: true, name: INDICE
  end

  def down
    remove_index :secuencia_facturas, name: INDICE, if_exists: true
    add_index :secuencia_facturas, :tipo_factura_id, name: INDICE
  end
end
