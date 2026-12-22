# Ejecutar con rails runner en una base PostgreSQL QA nueva y vacía.
raise 'Se requiere el entorno QA explícito.' unless Rails.env.test? &&
  ENV['ALMACEN'] == 'QA' && ENV['NOVAC_QA_PILOTO'] == 'true' &&
  ENV['DATABASE_URL'].present? && ENV['NOVAC_QA_PG_ADDRESS'].present?

conexion = ActiveRecord::Base.connection
base = conexion.select_value('SELECT current_database()').to_s
usuario = conexion.select_value('SELECT current_user').to_s
direccion = conexion.select_value('SELECT inet_server_addr()::text')
unless base.match?(/\Anovac_qa_pilot_[a-zA-Z0-9_]+\z/) && usuario.start_with?('qa_') &&
    direccion == ENV['NOVAC_QA_PG_ADDRESS']
  raise 'La conexión no corresponde a la base y al servidor QA esperados.'
end

tablas = conexion.select_values("SELECT tablename FROM pg_tables WHERE schemaname = 'public'")
raise 'La base QA debe estar vacía; no se sobrescribe ningún esquema.' if tablas.any?

load Rails.root.join('db/schema.rb')
puts "Esquema preparado en #{base} para el piloto sintético."
