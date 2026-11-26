require 'test_helper'

class PlantillaAsientoAutomaticoTest < ActiveSupport::TestCase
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

    linea.send(:plantilla_editable)

    assert_includes linea.errors.full_messages, 'No se pueden cambiar líneas de una plantilla publicada; cree una nueva versión.'
  end
end
