require 'test_helper'
require 'minitest/mock'
require_relative '../../support/contabilidad_qa_circuitos'

class ConversionInformativaTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  include ActiveSupport::Testing::TimeHelpers
  self.fixture_table_names = []

  setup do
    skip 'Requiere base aislada de QA' unless ENV['NOVAC_QA_PILOTO'] == 'true'
    travel_to Time.zone.local(2026, 12, 10, 12)
    qa_setup
    Contabilidad::ConversionInformativa.configurar!(atributos: { vigente_desde: '2026-12-01',
      tratamiento: 'conservar_origen_sin_efectos', motivo: 'QA' }, actor: @actor)
    @tipo_origen = qa_insert(TipoFactura, key: 'cotizacion', descripcion: 'cotizacion', referencia: '00', serie: 'normal')
    @origen = CabeceraFactura.create!(tipo: 'cotizacion', tipo_factura_id: @tipo_origen, serie: 'normal',
      estado: true, cliente_id: @cliente.id, user_id: @actor.id, divisa_id: @local.id, fecha_equivalente: Date.current,
      total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 0)
    qa_insert(DetalleFactura, cabecera_factura_id: @origen.id, articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad',
      cantidad: 1, cantidad_en_unidades: 1, total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0)
  end

  teardown do
    qa_teardown if defined?(@previous_accounting)
    travel_back
  end

  def payload
    ActionController::Parameters.new(idempotency_key: SecureRandom.uuid, FACTURA_DE: @tipo, tipo_factura_id: @tipo,
      tipo: 'venta', serie: 'normal', condicion: 'Crédito', fecha_equivalente: '2026-12-10', cliente_id: @cliente.id,
      divisa_id: @local.id, cotizacion: @origen.id, total_factura: 100, itbis: 0, descuento: 0, Bruto: 100, balance: 100,
      detalle_facturas: [{ articulo_id: @article.id, codigo: 'QA', unidad: 'Unidad', cantidad: 1, cantidad_en_unidades: 1,
        total: 100, precio: 100, costo: 0, itbis: 0, descuento_valor: 0 }])
  end

  test 'convierte una vez sin pagar ni modificar el origen' do
    p = payload
    anterior = @origen.reload.attributes
    r = CabeceraFactura.create_factura(p, true)
    assert r.status_valid, r.get_msgs.to_a.join(' | ')
    conversion = ::ConversionInformativa.find_by!(origen_id: @origen.id)
    assert_equal anterior, @origen.reload.attributes
    assert_equal 1, qa_gl('factura_venta_credito', conversion.destino).count { |l| l.rol_contable == 'cuenta_por_cobrar' }
    assert CabeceraFactura.create_factura(p, true).status_valid
    refute CabeceraFactura.create_factura(payload, true).status_valid
    refute CabeceraFactura.payFactura(@origen.id, { 'deposito' => 100 }, true).status_valid
  end

  test 'rechaza importes distintos sin crear vínculo ni efectos' do
    p = payload
    p[:total_factura] = 90
    p[:Bruto] = 90
    p[:balance] = 90
    p[:detalle_facturas][0][:total] = 90
    p[:detalle_facturas][0][:precio] = 90
    refute CabeceraFactura.create_factura(p, true).status_valid
    assert_not ::ConversionInformativa.exists?(origen_id: @origen.id)
    assert_equal 0, @origen.reload.balance.to_i
  end
end
