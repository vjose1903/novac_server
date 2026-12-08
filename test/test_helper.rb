ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
require 'rails/test_help'

class ActiveSupport::TestCase
  # Sin fixtures globales. `fixtures :all` fallaba en todo el suite (PG::UndefinedTable: telefonos, entidades,
  # historico_produccions, tipo_recibos; y columnas inexistentes en otros .yml) y, aun filtrando los validos, sus filas
  # quedaban en la BD y contaminaban los tests con transacciones reales. Los tests nuevos crean sus propios datos.
  # Ver docs/testing.md.

  # Add more helper methods to be used by all tests here...
end
