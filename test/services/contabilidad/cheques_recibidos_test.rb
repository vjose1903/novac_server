require 'test_helper'

class ChequesRecibidosTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  test 'la política no admite cuenta inexistente ni cheque sin identidad' do
    assert_raises(Contabilidad::ChequesRecibidos::Error) { Contabilidad::ChequesRecibidos.cuenta_valida!(nil) }
    assert_raises(Contabilidad::ChequesRecibidos::Error) do
      Contabilidad::ChequesRecibidos.validar_vinculo!(cheque_id: nil, recibo_id: nil, deposito: nil)
    end
  end
end
