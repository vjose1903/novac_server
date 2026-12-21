class ReconciliarNotificacionesDgiiYRoles < ActiveRecord::Migration[7.2]
  def up
    sql = Rails.root.join('db/notifications_dgii_v1.sql').read
    functions = %w[notify_dgii_send_job_change notify_dgii_worker_heartbeat]
    functions.each do |name|
      expected = sql.match(/FUNCTION #{name}\(\) RETURNS trigger AS \$\$(.*?)\$\$ LANGUAGE plpgsql;/m)&.[](1)
      raise "Falta definición versionada de #{name}." unless expected
      existing = select_one(<<~SQL)
        SELECT p.prosrc, l.lanname, p.prorettype = 'trigger'::regtype AS returns_trigger
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        JOIN pg_language l ON l.oid = p.prolang
        WHERE n.nspname = current_schema() AND p.proname = #{connection.quote(name)} AND p.pronargs = 0
      SQL
      if existing && (existing['lanname'] != 'plpgsql' || !existing['returns_trigger'] ||
          normalize_body(existing['prosrc']) != normalize_body(expected))
        raise "La función #{name} difiere de la definición esperada; revisar antes de migrar."
      end
    end
    execute sql

    [
      ['dgii_send_jobs', 'dgii_send_jobs_notify_change', 'notify_dgii_send_job_change', 21, []],
      ['dgii_worker_controls', 'dgii_worker_heartbeat_notify', 'notify_dgii_worker_heartbeat', 17,
       %w[heartbeat_at paused pause_reason]]
    ].each do |table, trigger, function, type, columns|
      existing = select_one(<<~SQL)
        SELECT t.tgtype, t.tgenabled, p.proname, n.nspname AS function_schema
        FROM pg_trigger t JOIN pg_proc p ON p.oid = t.tgfoid
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE t.tgrelid = #{connection.quote(table)}::regclass AND t.tgname = #{connection.quote(trigger)}
      SQL
      if existing
        actual_columns = select_values(<<~SQL)
          SELECT a.attname FROM pg_trigger t, LATERAL unnest(t.tgattr::smallint[]) AS x(num)
          JOIN pg_attribute a ON a.attnum = x.num
          WHERE t.tgrelid = #{connection.quote(table)}::regclass AND a.attrelid = t.tgrelid
            AND t.tgname = #{connection.quote(trigger)} ORDER BY a.attname
        SQL
        raise "El trigger #{trigger} difiere del esperado." unless existing['tgtype'].to_i == type &&
          existing['tgenabled'] == 'O' && existing['proname'] == function &&
          existing['function_schema'] == select_value('SELECT current_schema()') && actual_columns == columns.sort
      else
        event = columns.empty? ? 'INSERT OR UPDATE' : "UPDATE OF #{columns.join(', ')}"
        execute "CREATE TRIGGER #{trigger} AFTER #{event} ON #{table} FOR EACH ROW EXECUTE FUNCTION #{function}()"
      end
    end

    index_name = 'index_roles_on_nombre_and_descripcion_and_estado'
    index = connection.indexes(:roles).find { |item| item.name == index_name }
    if index
      raise 'El índice de roles difiere del esperado.' unless index.unique &&
        index.columns == %w[nombre descripcion estado] && index.where.to_s.gsub(/[()\s]/, '') == 'estado=true' &&
        select_value("SELECT indisvalid AND indisready FROM pg_index WHERE indexrelid = #{connection.quote(index_name)}::regclass") == true
    else
      add_index :roles, %i[nombre descripcion estado], unique: true, where: '(estado = true)', name: index_name
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Los objetos pueden preexistir y se conservan.'
  end

  private

  def normalize_body(body)
    body.lines.map(&:strip).reject(&:empty?).join("\n")
  end
end
