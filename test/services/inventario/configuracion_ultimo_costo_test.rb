require 'test_helper'
require 'minitest/mock'

class ConfiguracionUltimoCostoTest < ActiveSupport::TestCase
  setup do
    @actor = User.create!(usuario: "ultimo#{SecureRandom.hex(5)}", email: "#{SecureRandom.hex(8)}@example.test",
      password: 'synthetic-password-123', nombre: "QA #{SecureRandom.hex(5)}", apellido: 'Prueba',
      telefono: '8090000000', sexo: 'M', fecha_nacimiento: Date.new(1990, 1, 1), estado: true)
    @transito = cuenta(2)
    @costo = cuenta(5)
    @servicio = Inventario::ConfiguracionUltimoCosto.new
    @datos = { expected_version: 0, vigente_desde: Date.current.iso8601, motivo: 'Decisión del contador de prueba',
      tratamiento_transitoria: 'pasivo_acreedor', fuente: 'ultima_entrada_wac_verificable', sin_fuente: 'bloquear', cuenta_transitoria_id: @transito.id,
      cuenta_costo_ventas_id: @costo.id, diferencias: 'ajustar_costo_ventas',
      reversas: 'revertir_importes_historicos', cierre: 'bloquear_con_pendientes' }
  end

  test 'publica versiones inmutables sin habilitar la salida' do
    politica = @servicio.publicar!(atributos: @datos, actor: @actor)
    assert_equal 1, politica.version
    assert_equal @transito.id, politica.cuentas_snapshot.fetch('cuenta_transitoria_id').fetch('id')
    assert_not politica.update(motivo: 'Cambio')
    assert_not politica.destroy
    assert_raises(ActiveRecord::StatementInvalid) do
      PoliticaUltimoCosto.transaction(requires_new: true) { politica.update_column(:motivo, 'Cambio SQL') }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      PoliticaUltimoCosto.transaction(requires_new: true) { PoliticaUltimoCosto.where(id: politica.id).delete_all }
    end
    assert_raises(Inventario::ConfiguracionUltimoCosto::Conflicto) { @servicio.publicar!(atributos: @datos, actor: @actor) }
    salida = @servicio.mostrar
    assert_equal false, salida[:capacidad_operativa]
    assert_includes salida[:cuentas_transitorias].map { |c| c[:id] }, @transito.id
  end

  test 'rechaza cuentas incorrectas y decisiones ausentes' do
    assert_raises(ActiveRecord::RecordInvalid) do
      @servicio.publicar!(atributos: @datos.merge(cuenta_transitoria_id: @costo.id), actor: @actor)
    end
    assert_raises(ActiveRecord::RecordInvalid) do
      @servicio.publicar!(atributos: @datos.except(:reversas), actor: @actor)
    end
    assert_equal 0, PoliticaUltimoCosto.count
  end

  private

  def cuenta(grupo)
    tipo = grupo == 2 ? 'R' : 'N'
    origen = grupo == 2 ? 'C' : 'D'
    g = GrupoCuenta.create!(descripcion: "Grupo #{grupo} #{SecureRandom.hex(4)}", grupo: grupo, tipo: tipo, origen: origen, estado: true)
    control = CuentaContable.create!(grupo_cuenta: g, descripcion: "Control #{SecureRandom.hex(4)}",
      codigo: SecureRandom.hex(4), nivel: 1, tipo: tipo, origen: origen, is_control: true, estado: true)
    CuentaContable.create!(grupo_cuenta: g, cuenta_control: control, descripcion: "Auxiliar #{SecureRandom.hex(4)}",
      codigo: SecureRandom.hex(4), nivel: 2, tipo: tipo, origen: origen, is_control: false, estado: true)
  end
end
