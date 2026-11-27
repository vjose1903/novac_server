require 'test_helper'

class DetallesFacturasNotasRoutesTest < ActiveSupport::TestCase
  test 'allows read routes but prevents direct stock-bypassing mutations' do
    routes = Rails.application.routes

    assert_equal({ controller: 'detalles_facturas_notas', action: 'index' },
      routes.recognize_path('/detalles_facturas_notas', method: :get))
    assert_equal({ controller: 'detalles_facturas_notas', action: 'show', id: '1' },
      routes.recognize_path('/detalles_facturas_notas/1', method: :get))

    [
      [:post, '/detalles_facturas_notas'],
      [:put, '/detalles_facturas_notas/1'],
      [:patch, '/detalles_facturas_notas/1'],
      [:delete, '/detalles_facturas_notas/1']
    ].each do |method, path|
      assert_raises(ActionController::RoutingError) do
        routes.recognize_path(path, method: method)
      end
    end
  end
end
