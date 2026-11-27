require 'test_helper'

class ProductionStockSnapshotContractTest < ActiveSupport::TestCase
  test 'cada detalle de producción conserva sus ingredientes antes de aplicarlos' do
    source = File.read(Rails.root.join('app/models/detalle_produccion.rb'))
    production_source = File.read(Rails.root.join('app/models/produccion.rb'))
    serializer = File.read(Rails.root.join('app/serializers/detalle_produccion_serializer.rb'))

    assert_operator source.index('detalle = padre.detalles_produccion.create!'), :<, source.index('detalle.ingredientes_produccion.create!')
    assert_includes production_source, 'detalle.apply_inventory_movements!'
    assert_includes production_source, 'detalles_anteriores.each(&:reverse_inventory_movements!)'
    assert_includes source, 'has_many :ingredientes_produccion'
    assert_includes serializer, ':ingredientes'
  end

  test 'producciones históricas antiguas sin desglose no se pueden revertir' do
    source = File.read(Rails.root.join('app/models/historico_produccion.rb'))

    assert_includes source, "unless ingredientes.exists?"
    assert_includes source, 'El registro histórico no conserva los ingredientes'
  end

  test 'el flujo normal de actualización de artículos no asigna existencia' do
    source = File.read(Rails.root.join('app/models/articulo.rb'))
    assert_includes source, "articulo.existencia                       = BigDecimal('0') if nuevo_articulo"
    assert_includes source, 'Inventario::MovimientoFisico.aplicar('
  end

  test 'el controller historico guarda snapshot en alta y bloquea reversos sin desglose' do
    controller = File.read(Rails.root.join('app/controllers/historico_produccions_controller.rb'))
    model = File.read(Rails.root.join('app/models/historico_produccion.rb'))

    assert_includes controller, 'save_inventory_snapshot!(params[:ingredientes])'
    assert_includes controller, 'reverse_inventory_movements!'
    assert_includes model, "unless ingredientes.exists?"
  end

  test 'producción e histórico exigen idempotencia persistida y se serializan los ingredientes FE' do
    production = File.read(Rails.root.join('app/models/produccion.rb'))
    historical_controller = File.read(Rails.root.join('app/controllers/historico_produccions_controller.rb'))
    serializer = File.read(Rails.root.join('app/serializers/detalle_produccion_serializer.rb'))

    assert_includes production, 'idempotency_key = Inventario::Idempotency.key_from'
    assert_includes production, 'request_fingerprint = fingerprint'
    assert_includes historical_controller, 'idempotency_key = Inventario::Idempotency.key_from'
    assert_includes historical_controller, 'request_fingerprint = fingerprint'
    assert_includes File.read(Rails.root.join('app/models/detalle_produccion.rb')), "medida: 'Unidad'"
    assert_includes serializer, "medida: ingrediente.medida"
    assert_includes serializer, 'articulo_combo_id: ingrediente.articulo_id'
  end

  test 'las cuatro acciones que mueven existencia usan recibos idempotentes durables' do
    production = File.read(Rails.root.join('app/models/produccion.rb'))
    historical_controller = File.read(Rails.root.join('app/controllers/historico_produccions_controller.rb'))
    production_controller = File.read(Rails.root.join('app/controllers/producciones_controller.rb'))
    migration = File.read(Rails.root.join('db/migrate/20261127110000_create_inventario_idempotency_requests.rb'))

    %w[create update delete].each do |action|
      assert_includes production, "action: '#{action}'"
    end
    %w[create update delete].each do |action|
      assert_includes historical_controller, "action: '#{action}'"
    end
    assert_includes production_controller, 'destruir_con_reversion(params[:id], params)'
    assert_includes migration, '%i[entity_type action idempotency_key]'
    assert_includes migration, 'unique: true'
  end

  test 'el API de producción histórica no expone campos internos de idempotencia' do
    source = File.read(Rails.root.join('app/models/historico_produccion.rb'))

    assert_includes source, 'def as_json(options = {})'
    assert_includes source, '%i[idempotency_key request_fingerprint]'
  end

  test 'los recibos guardan payload, fingerprint y alcance único de operación' do
    migration = File.read(Rails.root.join('db/migrate/20261127110000_create_inventario_idempotency_requests.rb'))
    service = File.read(Rails.root.join('app/services/inventario/idempotency.rb'))
    model = File.read(Rails.root.join('app/models/inventario/idempotency_request.rb'))

    assert_includes migration, 'create_table :inventario_idempotency_requests'
    assert_includes migration, 't.jsonb :response_payload'
    assert_includes migration, '%i[entity_type action idempotency_key]'
    assert_includes service, 'Inventario::IdempotencyRequest.lock.find_by'
    assert_includes service, 'Inventario::IdempotencyRequest.create!'
    assert_includes model, 'before_destroy'
  end

  test 'replays de update y delete responden desde el recibo antes de revertir existencias' do
    production = File.read(Rails.root.join('app/models/produccion.rb'))
    historical_controller = File.read(Rails.root.join('app/controllers/historico_produccions_controller.rb'))

    assert_operator production.index("action: accion_idempotente"), :<, production.index('detalles_anteriores.each(&:reverse_inventory_movements!)')
    production_delete = production.index('def self.destruir_con_reversion')
    assert_operator production.index("action: 'delete'", production_delete), :<, production.index('detalles.each(&:reverse_inventory_movements!)', production_delete)
    historical_update = historical_controller.index('def update')
    historical_delete = historical_controller.index('def destroy')
    assert_operator historical_controller.index("action: 'update'", historical_update), :<, historical_controller.index('reverse_inventory_movements!', historical_update)
    assert_operator historical_controller.index("action: 'delete'", historical_delete), :<, historical_controller.index('reverse_inventory_movements!', historical_delete)
  end

  test 'producción e histórico adquieren lock del ledger antes de bloquear artículos' do
    production = File.read(Rails.root.join('app/models/produccion.rb'))
    historical_controller = File.read(Rails.root.join('app/controllers/historico_produccions_controller.rb'))

    assert_operator production.index('Inventario::Ledger.lock!'), :<, production.index('bloquear_articulos_en_orden!')
    assert_operator historical_controller.index('Inventario::Ledger.lock!'), :<, historical_controller.index('lock_stock_articles!')
    assert_includes File.read(Rails.root.join('app/services/inventario/movimiento_fisico.rb')), 'Inventario::Ledger.lock!'
  end

  test 'la producción rechaza detalles repetidos y IDs que no pertenecen al registro' do
    assert_raises ProductionStockError do
      Produccion.send(:validar_ids_detalle!, [{ id: 10 }, { id: 10 }], [])
    end

    assert_raises ProductionStockError do
      Produccion.send(:validar_ids_detalle!, [{ id: 99 }], [DetalleProduccion.new(id: 10)])
    end
  end
end
