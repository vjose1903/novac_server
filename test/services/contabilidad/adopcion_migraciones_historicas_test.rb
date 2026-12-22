require 'test_helper'

class AdopcionMigracionesHistoricasTest < ActiveSupport::TestCase
  test 'preflight de base vacía no consulta columnas de tablas ausentes' do
    connection = Object.new
    def connection.table_exists?(_table) = false
    def connection.column_exists?(*_args) = raise('No se debe consultar una tabla inexistente')
    servicio = Contabilidad::AdopcionMigracionesHistoricas.allocate
    servicio.instance_variable_set(:@connection, connection)
    servicio.instance_variable_set(:@manifest, { 'versions' => { '1' => 'hash' },
      'tables' => { 'tabla_historica' => { 'owned' => true } } })
    def servicio.verify_migration_files!; end

    assert_equal 'new', servicio.preflight.fetch(:mode)
  end
end
