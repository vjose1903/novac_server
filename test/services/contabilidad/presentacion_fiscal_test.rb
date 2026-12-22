require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'
require 'base64'

class PresentacionFiscalTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []
  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'acuse conserva archivo y versión tras reapertura y rechaza sustituciones' do
    qa_insert(ConfiguracionFiscal, version: 1, vigente_desde: Date.new(2026, 1, 1), rnc: '131996035',
      regimen: 'general', modo_emisor: 'mixto', usa_itbis: false, presenta_606: true, presenta_607: true,
      cuentas: {}, actor_id: @actor.id)
    factura = qa_venta
    factura.update_columns(numero_comprobante: 'B0100000001', total_funcional_redondeo_decimal: 0,
      itbis_funcional_redondeo_decimal: 0)
    documento = Contabilidad::Fiscal::Documento.cargar!('CabeceraFactura', factura.id)
    assert_equal 100.to_d, documento.fetch('total').to_d
    datos = Contabilidad::Fiscal::Registro::CAMPOS_607.index_with { '0' }.merge(
      'id_fiscal' => '123456789', 'tipo_id' => '1', 'tipo_ingreso' => '1', 'monto_facturado' => '100', 'credito' => '100')
    Contabilidad::Fiscal::Registro.new.registrar!(atributos: { documento_type: 'CabeceraFactura', documento_id: factura.id,
      formato: '607', datos: datos, detalle_itbis_ids: [] }, actor: @actor)
    servicio = Contabilidad::Fiscal::Declaracion.new
    # El servicio de creación abre repeatable_read; este test usa la transacción
    # del runner para aislar todos los documentos sintéticos y su limpieza.
    snapshot = Contabilidad::Fiscal::Conciliacion.new.call(periodo_fiscal_id: @period, mes: 12)
    assert_empty snapshot.fetch('errores')
    declaracion = DeclaracionFiscal.create!(periodo_fiscal_id: @period, mes: 12, version: 1,
      configuracion_fiscal_id: snapshot.fetch('configuracion_id'), snapshot: snapshot,
      huella: Contabilidad::Fiscal::Documento.huella(snapshot), actor: @actor)
    archivo, = servicio.exportar!(declaracion: declaracion, formato: '607')
    hash = Digest::SHA256.hexdigest(archivo)
    cabecera = "%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\n"
    pdf = "#{cabecera}xref\n0 1\n0000000000 65535 f \ntrailer\n<< /Size 1 >>\nstartxref\n#{cabecera.bytesize}\n%%EOF"
    params = { declaracion: declaracion, formato: '607', fecha: '2026-12-20', referencia: 'acuse QA',
      huella_archivo: hash, acuse_base64: Base64.strict_encode64(pdf), actor: @actor }
    presentacion = Contabilidad::Fiscal::Presentacion.new
    assert_raises(Contabilidad::Fiscal::Error) { presentacion.registrar!(**params.merge(huella_archivo: 'incorrecta')) }
    assert_raises(Contabilidad::Fiscal::Error) { presentacion.registrar!(**params.merge(acuse_base64: Base64.strict_encode64('no pdf'))) }
    registro = presentacion.registrar!(**params)
    assert_equal registro.id, presentacion.registrar!(**params).id
    assert_raises(Contabilidad::Fiscal::Error) { presentacion.registrar!(**params.merge(referencia: 'otro')) }
    assert_not registro.update(referencia: 'otro')
    qa_insert(TransicionMensualPeriodoFiscal, periodo_fiscal_id: @period,
      detalle_periodo_fiscal_id: DetallePeriodoFiscal.find_by!(periodo_fiscal_id: @period).id,
      actor_id: @actor.id, mes: 12, accion: 'reopen_month', estado_anterior: false, estado_nuevo: true,
      motivo: 'QA', fecha: Time.current)
    assert_not servicio.vigente?(declaracion)
    assert_raises(Contabilidad::Fiscal::Error) { servicio.exportar!(declaracion: declaracion, formato: '607') }
    assert_equal archivo, servicio.archivo_historico!(declaracion: declaracion, formato: '607').first
    assert_equal pdf, registro.reload.acuse_pdf
    assert_equal hash, registro.huella_archivo
    actualizado = Contabilidad::Fiscal::Conciliacion.new.call(periodo_fiscal_id: @period, mes: 12)
    assert_not_equal declaracion.huella, Contabilidad::Fiscal::Documento.huella(actualizado)
  end
end
