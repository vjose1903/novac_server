require 'json'
require 'digest'
require 'securerandom'

module Contabilidad
  # Adopción explícita de un esquema ADM ya existente. Nunca ejecuta migraciones
  # históricas ni modifica datos de negocio.
  class AdopcionMigracionesHistoricas
    MANIFEST = Rails.root.join('lib/contabilidad/adopcion_historica/adm_manifest.json')
    AUDIT_TABLE = 'adopciones_migraciones_contables'
    ATTESTED = %w[20230427132943 20230718201438 20231104120937 20240801184816
                  20240817134708 20240824121232].freeze
    LOCK_KEY = 1_824_367_091

    def initialize
      @connection = ActiveRecord::Base.connection
      @manifest = JSON.parse(MANIFEST.read)
      @manifest_digest = Digest::SHA256.file(MANIFEST).hexdigest
    end

    def preflight
      verify_migration_files!
      versions = applied_versions
      pending = @manifest.fetch('versions').keys - versions
      return { mode: 'applied', pending: [], errors: [], attestation_required: [] } if pending.empty?
      owned = tables.select { |_name, spec| spec.fetch('owned') }.keys
      existing = owned.select { |name| @connection.table_exists?(name) }
      if existing.empty? && pending.size == @manifest.fetch('versions').size
        return { mode: 'blocked', pending: pending, errors: ['La base tiene columnas históricas compartidas sin sus tablas.'] } if
          @connection.table_exists?('cabecera_facturas') && @connection.column_exists?('cabecera_facturas', 'can_pagar')
        return { mode: 'new', pending: pending, errors: [] }
      end

      errors = schema_errors
      errors << 'El esquema histórico está parcialmente presente.' unless existing.size == owned.size
      errors.concat(data_errors) if errors.empty?
      { mode: errors.empty? ? (pending.empty? ? 'applied' : 'adoptable') : 'blocked',
        pending: pending, errors: errors, attestation_required: pending & ATTESTED }
    end

    def adopt!(evidence_path:, confirmation:)
      raise ArgumentError, 'Confirmación requerida: ADOPTAR_HISTORICAS' unless confirmation == 'ADOPTAR_HISTORICAS'
      evidence, evidence_digest = read_evidence!(evidence_path)
      @connection.transaction do
        lock_for_adoption!
        result = preflight
        raise "Adopción bloqueada: #{result[:errors].join('; ')}" unless result[:mode] == 'adoptable'
        required = result.fetch(:attestation_required)
        missing = required.reject { |version| evidence.fetch('versions').key?(version) }
        raise "Faltan atestaciones: #{missing.join(', ')}" unless missing.empty?

        previous = applied_versions
        adopted = result.fetch(:pending).sort
        create_audit_table!
        id = SecureRandom.uuid
        @connection.execute(<<~SQL)
          INSERT INTO #{AUDIT_TABLE}
            (id, adopted_versions, previous_versions, manifest_digest, evidence_digest, evidence, reviewer, adopted_at)
          VALUES (#{q(id)}, #{q(adopted.to_json)}::jsonb, #{q(previous.to_json)}::jsonb,
            #{q(@manifest_digest)}, #{q(evidence_digest)}, #{q(evidence.to_json)}::jsonb,
            #{q(evidence.fetch('reviewer'))}, CURRENT_TIMESTAMP)
        SQL
        adopted.each { |version| @connection.execute("INSERT INTO schema_migrations (version) VALUES (#{q(version)})") }
        id
      end
    end

    def revert!(id:, confirmation:)
      raise ArgumentError, 'Confirmación requerida: REVERTIR_HISTORICAS' unless confirmation == 'REVERTIR_HISTORICAS'
      @connection.transaction do
        lock_for_adoption!
        raise 'No existe registro de adopción.' unless @connection.table_exists?(AUDIT_TABLE)
        row = @connection.select_one("SELECT * FROM #{AUDIT_TABLE} WHERE id = #{q(id)} FOR UPDATE")
        raise 'Adopción inexistente o ya revertida.' unless row && row['rolled_back_at'].nil?
        raise 'El manifiesto cambió.' unless row['manifest_digest'] == @manifest_digest
        adopted = json_array(row.fetch('adopted_versions'))
        previous = json_array(row.fetch('previous_versions'))
        raise 'Hay migraciones posteriores; requiere un plan de reversión independiente.' unless applied_versions.sort == (previous + adopted).sort
        verify_migration_files!
        errors = schema_errors
        errors.concat(data_errors) if errors.empty?
        raise "Esquema modificado: #{errors.join('; ')}" unless errors.empty?
        adopted.each { |version| @connection.execute("DELETE FROM schema_migrations WHERE version = #{q(version)}") }
        @connection.execute("UPDATE #{AUDIT_TABLE} SET rolled_back_at = CURRENT_TIMESTAMP WHERE id = #{q(id)}")
      end
    end

    private

    def tables
      @manifest.fetch('tables')
    end

    def applied_versions
      return [] unless @connection.table_exists?('schema_migrations')
      @connection.select_values('SELECT version FROM schema_migrations ORDER BY version')
    end

    def verify_migration_files!
      paths = Dir[Rails.root.join('db/migrate/*.rb')].group_by { |path| File.basename(path).split('_', 2).first }
      @manifest.fetch('versions').each do |version, digest|
        matches = paths.fetch(version, [])
        raise "Migración histórica ausente, duplicada o modificada: #{version}" unless
          matches.one? && Digest::SHA256.file(matches.first).hexdigest == digest
      end
    end

    def schema_errors
      errors = []
      tables.each do |table, spec|
        unless @connection.table_exists?(table)
          errors << "Falta tabla #{table}"
          next
        end
        columns = @connection.columns(table).index_by(&:name)
        if spec.fetch('owned')
          errors << "Clave primaria inválida #{table}" unless @connection.primary_key(table) == 'id' && columns['id']&.sql_type == 'bigint'
          extra = columns.keys - spec.fetch('columns').keys - ['id']
          errors << "Columnas adicionales en #{table}: #{extra.join(', ')}" if extra.any?
        end
        spec.fetch('columns').each do |name, expected|
          column = columns[name]
          unless column
            errors << "Falta columna #{table}.#{name}"
            next
          end
          type = expected.fetch('type')
          actual_type = column.sql_type == 'bigint' ? 'bigint' : column.type.to_s
          default = ActiveRecord::Type.lookup(column.type).deserialize(column.default)
          correct = actual_type == type && column.null == expected.fetch('null') &&
            default == expected['default'] && column.default_function.nil?
          correct &&= column.precision == expected['precision'] if type == 'datetime'
          errors << "Columna distinta #{table}.#{name}" unless correct
        end
        indexes = @connection.indexes(table).index_by(&:name)
        spec.fetch('indexes').each do |expected|
          index = indexes[expected.fetch('name')]
          valid = index && index.columns == expected.fetch('columns') &&
            index.unique == expected.fetch('unique') && index.where.nil? && [nil, :btree].include?(index.using) &&
            index_valid?(table, expected.fetch('name'))
          errors << "Índice distinto #{table}.#{expected['name']}" unless valid
        end
        keys = @connection.foreign_keys(table)
        spec.fetch('foreign_keys').each do |expected|
          key = keys.find { |item| item.column == expected.fetch('column') && item.to_table == expected.fetch('to') }
          valid = key && key.on_delete.nil? && key.on_update.nil? && !key.deferrable &&
            constraint_valid?(table, key.name)
          errors << "Referencia distinta #{table}.#{expected['column']}" unless valid
        end
        if spec.fetch('owned')
          expected_indexes = spec.fetch('indexes').map { |index| index.fetch('name') }
          expected_keys = spec.fetch('foreign_keys').map { |key| [key.fetch('column'), key.fetch('to')] }
          errors << "Índices adicionales en #{table}" if (indexes.keys - expected_indexes).any?
          errors << "Referencias adicionales en #{table}" if
            (keys.map { |key| [key.column, key.to_table] } - expected_keys).any?
          errors << "Restricciones adicionales en #{table}" if @connection.check_constraints(table).any?
        end
      end
      # Las columnas anteriores se eliminaron en las conversiones históricas.
      { 'cuentas_contables' => %w[cuenta_control],
        'formulas_productos_terminados' => %w[articulo_combo articulo_combo_temp],
        'pago_facturas' => %w[fecha_equivalente_old],
        'transferencias' => %w[fecha_anulacion_old],
        'cabezas_asientos_contables' => %w[fecha_anulacion_old] }.each do |table, names|
        next unless @connection.table_exists?(table)
        names.each { |name| errors << "Columna histórica presente #{table}.#{name}" if @connection.column_exists?(table, name) }
      end
      errors
    end

    def data_errors
      errores = []
      ciclo = @connection.select_value(<<~SQL)
        WITH RECURSIVE cadena(id, padre) AS (
          SELECT id, cuenta_control_id FROM cuentas_contables WHERE cuenta_control_id IS NOT NULL
          UNION
          SELECT c.id, p.cuenta_control_id FROM cadena c
            JOIN cuentas_contables p ON p.id = c.padre WHERE p.cuenta_control_id IS NOT NULL
        ) SELECT EXISTS (SELECT 1 FROM cadena WHERE id = padre)
      SQL
      errores << 'Hay ciclos en las cuentas de control.' if ciclo
      errores
    end

    def index_valid?(table, name)
      @connection.select_value(<<~SQL) == true
        SELECT i.indisvalid AND i.indisready FROM pg_index i
        JOIN pg_class c ON c.oid = i.indexrelid
        WHERE c.relname = #{q(name)} AND i.indrelid = #{q(table)}::regclass
      SQL
    end

    def constraint_valid?(table, name)
      @connection.select_value("SELECT convalidated FROM pg_constraint WHERE conname = #{q(name)} AND conrelid = #{q(table)}::regclass") == true
    end

    def lock_for_adoption!
      @connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_KEY})")
      raise 'Falta schema_migrations; ejecute primero la preparación documentada.' unless @connection.table_exists?('schema_migrations')
      @connection.execute('LOCK TABLE schema_migrations IN EXCLUSIVE MODE')
      # Impide escrituras mientras se comprueban las estructuras y se registran las marcas.
      names = tables.keys.select { |table| @connection.table_exists?(table) }.sort
      @connection.execute("LOCK TABLE #{names.map { |table| @connection.quote_table_name(table) }.join(', ')} IN SHARE ROW EXCLUSIVE MODE") if names.any?
    end

    def create_audit_table!
      @connection.execute(<<~SQL)
        CREATE TABLE IF NOT EXISTS #{AUDIT_TABLE} (
          id varchar PRIMARY KEY, adopted_versions jsonb NOT NULL, previous_versions jsonb NOT NULL,
          manifest_digest varchar NOT NULL, evidence_digest varchar NOT NULL, evidence jsonb NOT NULL, reviewer varchar NOT NULL,
          adopted_at timestamptz NOT NULL, rolled_back_at timestamptz
        )
      SQL
    end

    def read_evidence!(path)
      raise 'Se requiere archivo de evidencia revisado.' if path.to_s.empty? || !File.file?(path)
      bytes = File.binread(path)
      data = JSON.parse(bytes)
      raise 'Se requiere un revisor identificado.' if data['reviewer'].to_s.strip.empty?
      versions = data.fetch('versions')
      versions.each do |version, evidence|
        raise "Evidencia inválida para #{version}." unless ATTESTED.include?(version) &&
          evidence.is_a?(Hash) && evidence['approved'] == true &&
          evidence['reference'].is_a?(String) && !evidence['reference'].strip.empty? &&
          evidence['sha256'].to_s.match?(/\A[0-9a-f]{64}\z/)
        reference = File.expand_path(evidence.fetch('reference'), File.dirname(path))
        raise "Archivo de evidencia no coincide para #{version}." unless
          File.file?(reference) && Digest::SHA256.file(reference).hexdigest == evidence.fetch('sha256')
      end
      [data, Digest::SHA256.hexdigest(bytes)]
    end

    def json_array(value)
      value.is_a?(String) ? JSON.parse(value) : value
    end

    def q(value)
      @connection.quote(value)
    end
  end
end
