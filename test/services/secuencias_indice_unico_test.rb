require 'test_helper'
require_relative '../support/cobros_helper'
require Rails.root.join('db/migrate/20261208000000_add_unique_index_to_secuencia_facturas_tipo_factura')

# Indice unico secuencia_facturas(tipo_factura_id) y su migracion (solo en la BD de pruebas aislada, con datos sinteticos).
class SecuenciasIndiceUnicoTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  INDICE = 'index_secuencia_facturas_on_tipo_factura_id'.freeze

  setup do
    crear_base_cobros(balance_cliente: 1000.0, balances_facturas: [1000.0])
    [15, 16, 99].each { |id| TipoFactura.find_by(id: id) || registrar(TipoFactura.new(id: id)) }
    @tipos_creados = [15, 16, 99]
    @ids_base = SecuenciaFactura.pluck(:id)
    @cx = ActiveRecord::Base.connection
    @verbose = ActiveRecord::Migration.verbose
    ActiveRecord::Migration.verbose = false
  end

  teardown do
    ActiveRecord::Migration.verbose = @verbose
    # Estado normal del esquema: sin filas de prueba y con el indice unico.
    SecuenciaFactura.where.not(id: @ids_base).delete_all
    unless indice_unico?
      @cx.remove_index :secuencia_facturas, name: INDICE, if_exists: true
      @cx.add_index :secuencia_facturas, :tipo_factura_id, unique: true, name: INDICE
    end
    limpiar_cobros
    SecuenciaFactura.where(tipo_factura_id: [15, 16, 99]).delete_all
    TipoFactura.where(id: @tipos_creados).delete_all
  end

  def indice_unico?
    @cx.indexes(:secuencia_facturas).find { |i| i.name == INDICE }&.unique || false
  end

  def fila(id_extra, tipo, secuencia = 0)
    registrar(SecuenciaFactura.new(id: next_id(SecuenciaFactura) + id_extra, tipo_factura_id: tipo, secuencia: secuencia))
  end

  def migracion
    AddUniqueIndexToSecuenciaFacturasTipoFactura.new
  end

  test 'el esquema tiene el indice unico por tipo_factura_id' do
    assert indice_unico?
  end

  test 'la BD rechaza una segunda fila del mismo tipo (15, 16 y 17) y la secuencia original no cambia' do
    [15, 16, 17].each do |tipo|
      SecuenciaFactura.where(tipo_factura_id: tipo).delete_all
      original = fila(100_000, tipo, 5)
      assert_raises(ActiveRecord::RecordNotUnique) { fila(200_000, tipo, 99) }
      assert_equal [original.id], SecuenciaFactura.where(tipo_factura_id: tipo).pluck(:id)
      assert_equal 5, original.reload.secuencia
    end
  end

  test 'tipos distintos conviven con ids distintos del tipo y cada uno incrementa solo su fila' do
    SecuenciaFactura.where(tipo_factura_id: [15, 16, 17]).delete_all
    filas = { 15 => fila(100_000, 15), 16 => fila(110_000, 16), 17 => fila(120_000, 17) }
    filas.each { |tipo, f| refute_equal tipo, f.id }
    [15, 16, 17].each { |tipo| assert updateSecuencias(tipo).status_valid }
    assert_equal [1, 1, 1], filas.values.map { |f| f.reload.secuencia }
    assert updateSecuencias(16).status_valid
    assert_equal [1, 2, 1], filas.values.map { |f| f.reload.secuencia }
  end

  test 'migracion up con filas repetidas: aborta con mensaje claro y no modifica ningun dato' do
    migracion.migrate(:down) # instalacion legada: indice no unico
    refute indice_unico?
    SecuenciaFactura.where(tipo_factura_id: 15).delete_all
    a = fila(100_000, 15, 3)
    b = fila(200_000, 15, 8)
    antes = SecuenciaFactura.order(:id).pluck(:id, :tipo_factura_id, :secuencia)

    error = assert_raises(ActiveRecord::MigrationError) { migracion.migrate(:up) }
    assert_match(/existen tipos con filas repetidas/, error.message)
    assert_match(/tipo_factura_id 15: 2 filas \(ids #{a.id},#{b.id}\)/, error.message)
    assert_match(/No se modifico ningun dato/, error.message)
    assert_equal antes, SecuenciaFactura.order(:id).pluck(:id, :tipo_factura_id, :secuencia)
    refute indice_unico?
  end

  test 'migracion up sin repetidos aplica el indice unico; down lo deja no unico; ambos reversibles y sin tocar datos' do
    migracion.migrate(:down)
    refute indice_unico?
    antes = SecuenciaFactura.order(:id).pluck(:id, :tipo_factura_id, :secuencia)
    migracion.migrate(:up)
    assert indice_unico?
    assert_equal antes, SecuenciaFactura.order(:id).pluck(:id, :tipo_factura_id, :secuencia)
    migracion.migrate(:down)
    refute indice_unico?
    migracion.migrate(:up)
    assert indice_unico?
    assert_equal antes, SecuenciaFactura.order(:id).pluck(:id, :tipo_factura_id, :secuencia)
  end

  test 'secuencia inexistente: el documento responde 409 y no crea filas' do
    cantidad = SecuenciaFactura.count
    res = updateSecuencias(98_765)
    refute res.status_valid
    assert_equal HTTP_STATUS_CODE[:conflict], res.get_status
    assert_equal cantidad, SecuenciaFactura.count
  end
end
