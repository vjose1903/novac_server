require 'test_helper'

class DetalleFacturasRoutesTest < ActiveSupport::TestCase
  test 'allows reads but forces detail mutations through the invoice flow' do
    routes = Rails.application.routes

    assert_equal({ controller: 'detalle_facturas', action: 'index' },
      routes.recognize_path('/detalle_facturas', method: :get))
    assert_equal({ controller: 'detalle_facturas', action: 'show', id: '1' },
      routes.recognize_path('/detalle_facturas/1', method: :get))

    [
      [:post, '/detalle_facturas'],
      [:put, '/detalle_facturas/1'],
      [:patch, '/detalle_facturas/1'],
      [:delete, '/detalle_facturas/1']
    ].each do |method, path|
      assert_raises(ActionController::RoutingError) do
        routes.recognize_path(path, method: method)
      end
    end
  end
end
