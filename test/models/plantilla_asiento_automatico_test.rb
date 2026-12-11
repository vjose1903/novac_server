require 'test_helper'

class PlantillaAsientoAutomaticoTest < ActiveSupport::TestCase
  self.fixture_table_names = []

  setup do
    @servicio = Contabilidad::PlantillasAsientosAutomaticos.new
    token = SecureRandom.hex(5)
    grupo = GrupoCuenta.create!(descripcion: "Plantillas #{token}", grupo: 900_000 + rand(90_000), origen: 'test', tipo: 'test', estado: true)
    control = CuentaContable.create!(
      grupo_cuenta: grupo, descripcion: "Control #{token}", codigo: "PT-C-#{token}", nivel: 1,
      origen: 'test', tipo: 'test', is_control: true, estado: true
    )
    @cuentas = 2.times.map do |indice|
      CuentaContable.create!(
        grupo_cuenta: grupo, cuenta_control: control, descripcion: "Auxiliar #{indice} #{token}",
        codigo: "PT-A-#{indice}-#{token}", nivel: 2, origen: 'test', tipo: 'test', is_control: false, estado: true
      )
    end
  end

  test 'la asociación de plantilla resuelve la clase de línea explícitamente' do
    asociacion = PlantillaAsientoAutomatico.reflect_on_association(:lineas_plantillas_asientos_automaticos)
    assert_equal LineaPlantillaAsientoAutomatico, asociacion.klass

    plantilla = PlantillaAsientoAutomatico.new(
      key: 'asociacion_test', nombre: 'Asociación test', version: 1, vigente_desde: Date.new(2026, 1, 1)
    )
    linea = plantilla.lineas_plantillas_asientos_automaticos.build(
      orden: 1, concepto: 'Débito', lado: 'debito', importe_key: 'total', selector_tipo: 'cuenta_fija',
      cuenta_contable: @cuentas.first, ambito: 'documento', omitir_si_cero: false
    )

    assert_same plantilla, linea.plantilla_asiento_automatico
    assert_includes plantilla.errores_de_completitud, 'La plantilla debe incluir al menos una línea débito y una crédito.'
  end

  test 'permite crear un borrador incompleto y rechaza publicarlo' do
    borrador = @servicio.crear!(atributos: {
      key: 'borrador_test', nombre: 'Borrador test', vigente_desde: Date.new(2026, 1, 1)
    }, lineas: lineas_incompletas)

    assert_not borrador.estado
    assert_nil borrador.publicada_at
    assert_equal 2, borrador.lineas_plantillas_asientos_automaticos.count
    assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @servicio.publicar!(plantilla: borrador)
    end
    assert_not borrador.reload.estado
  end

  test 'rechaza publicar una plantilla con una fuente de importe fuera de whitelist' do
    lineas = %w[debito credito].each_with_index.map do |lado, indice|
      { orden: indice + 1, concepto: "Línea #{indice + 1}", lado: lado,
        importe_key: indice.zero? ? 'costo' : 'total', selector_tipo: 'cuenta_fija',
        cuenta_contable_id: @cuentas[indice].id }
    end
    borrador = @servicio.crear!(atributos: {
      key: "importe_invalido_#{SecureRandom.hex(4)}", nombre: 'Importe inválido', vigente_desde: Date.new(2026, 1, 1)
    }, lineas: lineas)

    error = assert_raises(Contabilidad::AsientosAutomaticos::ReglaIncompletaError) do
      @servicio.publicar!(plantilla: borrador)
    end

    assert_includes error.errores.join(' '), 'fuente de importe permitida'
    assert_not borrador.reload.estado
  end

  test 'publicar una nueva versión cierra la vigencia anterior y copia sus líneas' do
    publicada = crear_y_publicar_plantilla
    publicada.update_columns(vigente_hasta: Date.new(2026, 12, 31))
    publicada.reload
    nueva = @servicio.crear_version!(plantilla: publicada, vigente_desde: '2026-07-01')

    assert_equal publicada.key, nueva.key
    assert_equal publicada.version + 1, nueva.version
    assert_equal Date.new(2026, 7, 1), nueva.vigente_desde
    assert_not nueva.estado
    assert_equal publicada.lineas_plantillas_asientos_automaticos.pluck(:orden, :concepto, :lado, :importe_key, :cuenta_contable_id),
      nueva.lineas_plantillas_asientos_automaticos.pluck(:orden, :concepto, :lado, :importe_key, :cuenta_contable_id)

    @servicio.publicar!(plantilla: nueva)

    assert_equal Date.new(2026, 6, 30), publicada.reload.vigente_hasta
    assert publicada.estado
    assert nueva.reload.estado
    assert_equal [nueva], PlantillaAsientoAutomatico.vigente(publicada.key, Date.new(2026, 7, 1)).to_a
  end

  test 'una versión publicada solo permite acortar su vigencia existente y no antes de su inicio' do
    publicada = crear_y_publicar_plantilla
    publicada.update_columns(vigente_hasta: Date.new(2026, 12, 31))
    publicada.reload

    assert_raises(ActiveRecord::RecordInvalid) do
      publicada.update!(vigente_hasta: Date.new(2027, 1, 1))
    end
    publicada.reload
    assert_raises(ActiveRecord::RecordInvalid) do
      publicada.update!(vigente_hasta: Date.new(2025, 12, 31))
    end
    publicada.reload
    assert_equal Date.new(2026, 12, 31), publicada.vigente_hasta
  end

  test 'no permite actualizar reglas de una plantilla publicada archivada' do
    publicada = crear_y_publicar_plantilla
    @servicio.archivar!(plantilla: publicada)

    assert_raises(Contabilidad::PlantillasAsientosAutomaticos::ErrorOperacion) do
      @servicio.actualizar!(plantilla: publicada, atributos: { nombre: 'Cambio no permitido' })
    end
    assert_equal 'Venta test', publicada.reload.nombre
    publicada.publicada_at = nil
    assert_raises(ActiveRecord::RecordNotDestroyed) { publicada.destroy! }
  end

  test 'una versión publicada sigue inmutable después de archivarse' do
    plantilla = PlantillaAsientoAutomatico.new(estado: false, key: 'venta', nombre: 'Venta', version: 1)

    plantilla.stub(:publicada_at_in_database, Time.current) do
      plantilla.send(:version_activa_inmutable)
    end

    assert_includes plantilla.errors.full_messages, 'Una versión publicada es inmutable; cree una nueva versión para cambiar la regla.'
  end

  test 'las líneas de una plantilla publicada quedan protegidas aunque esté archivada' do
    plantilla = PlantillaAsientoAutomatico.new(estado: false, publicada_at: Time.current)
    linea = LineaPlantillaAsientoAutomatico.new(plantilla_asiento_automatico: plantilla)

    plantilla.stub(:publicada_at_in_database, Time.current) do
      linea.send(:plantilla_editable)
    end

    assert_includes linea.errors.full_messages, 'No se pueden cambiar líneas de una plantilla publicada; cree una nueva versión.'
  end

  private

  def lineas_incompletas
    %w[debito credito].each_with_index.map do |lado, indice|
      { orden: indice + 1, concepto: "Línea #{indice + 1}", lado: lado, importe_key: 'total', selector_tipo: 'entidad_configurada' }
    end
  end

  def crear_y_publicar_plantilla
    borrador = @servicio.crear!(atributos: {
      key: "venta_#{SecureRandom.hex(4)}", nombre: 'Venta test', vigente_desde: Date.new(2026, 1, 1)
    }, lineas: %w[debito credito].each_with_index.map do |lado, indice|
      { orden: indice + 1, concepto: "Línea #{indice + 1}", lado: lado, importe_key: 'total',
        selector_tipo: 'cuenta_fija', cuenta_contable_id: @cuentas[indice].id }
    end)
    @servicio.publicar!(plantilla: borrador)
  end
end
