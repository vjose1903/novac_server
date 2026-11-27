require 'test_helper'

class FacturasAplicadasRoutesTest < ActiveSupport::TestCase
  test 'allows reads and devuelto query but prevents direct application mutations' do
    routes = Rails.application.routes

    assert_equal({ controller: 'facturas_aplicadas', action: 'index' },
      routes.recognize_path('/facturas_aplicadas', method: :get))
    assert_equal({ controller: 'facturas_aplicadas', action: 'show', id: '1' },
      routes.recognize_path('/facturas_aplicadas/1', method: :get))
    assert_equal({ controller: 'facturas_aplicadas', action: 'getCantidadDevuelto', ids: '1' },
      routes.recognize_path('/facturas_aplicadas/custom/get_cantidad_devuelto/1', method: :get))

    [
      [:post, '/facturas_aplicadas'],
      [:put, '/facturas_aplicadas/1'],
      [:patch, '/facturas_aplicadas/1'],
      [:delete, '/facturas_aplicadas/1']
    ].each do |method, path|
      assert_raises(ActionController::RoutingError) do
        routes.recognize_path(path, method: method)
      end
    end
  end
end
