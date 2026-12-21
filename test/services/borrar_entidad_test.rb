require 'test_helper'
require 'minitest/mock'

class BorrarEntidadTest < ActiveSupport::TestCase
  # Doble sin escrituras para comprobar abortos y restricciones de la función compartida.
  class Registro
    attr_accessor :estado
    attr_reader :errors

    def self.transaction(requires_new:)
      yield
    end

    def self.type_for_attribute(_name)
      Struct.new(:type).new(:boolean)
    end

    def initialize
      @estado = true
      @errors = Struct.new(:full_messages).new(['Operación protegida'])
    end

    def has_attribute?(name)
      name == :estado
    end

    def model_name
      Struct.new(:element).new('registro')
    end

    def save
      true
    end

    def destroy
      self
    end
  end

  test 'un callback abortado no declara eliminado ni desactiva' do
    registro = Registro.new
    registro.stub(:destroy, false) do
      respuesta = borrar_entidad(registro)
      refute respuesta.status_valid
      assert_includes respuesta.get_msgs, 'Operación protegida'
      assert_equal true, registro.estado
    end
  end

  test 'una restricción de base permite desactivar si hay estado' do
    registro = Registro.new
    registro.stub(:destroy, -> { raise ActiveRecord::InvalidForeignKey }) do
      respuesta = borrar_entidad(registro)
      assert respuesta.status_valid
      assert_equal false, registro.estado
      assert_equal({ deleted: false, disabled: true }.stringify_keys, respuesta.get_data.stringify_keys)
    end
  end

  test 'una restricción sin estado devuelve conflicto' do
    registro = Registro.new
    registro.stub(:has_attribute?, false) do
      registro.stub(:destroy, -> { raise ActiveRecord::InvalidForeignKey }) do
        respuesta = borrar_entidad(registro)
        refute respuesta.status_valid
        assert_equal true, registro.estado
      end
    end
  end
end
