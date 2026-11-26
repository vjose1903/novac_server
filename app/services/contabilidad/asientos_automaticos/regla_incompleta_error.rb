module Contabilidad
  module AsientosAutomaticos
    class ReglaIncompletaError < StandardError
      attr_reader :errores

      def initialize(errores)
        @errores = Array(errores)
        super(@errores.join(' '))
      end
    end
  end
end
