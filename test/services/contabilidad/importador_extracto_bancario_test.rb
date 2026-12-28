require 'test_helper'
require_relative '../../support/contabilidad_qa_circuitos'

class ImportadorExtractoBancarioTest < ActiveSupport::TestCase
  include ContabilidadQaCircuitos
  self.fixture_table_names = []

  setup { qa_setup }
  teardown { qa_teardown if defined?(@previous_accounting) }

  test 'previsualiza, importa una sola vez y bloquea referencias duplicadas' do
    token = SecureRandom.hex(4)
    cuenta = qa_account(@asset, 'D', 'R', "BAN#{token}")
    banco = qa_insert(Banco, nombre: "Banco #{token}", estado: true)
    tipo = qa_insert(TipoCuentaBancaria, descripcion: 'QA', estado: true)
    bank = qa_insert(CuentaBancaria, banco_id: banco, tipo_cuenta_bancaria_id: tipo, divisa_id: @local.id,
      cuenta_contable_id: cuenta, numero_cuenta: token, descripcion: 'QA', estado: true)
    con = Contabilidad::ConciliacionBancaria.new.crear!(atributos: { cuenta_bancaria_id: bank,
      fecha_desde: '2026-01-01', fecha_hasta: '2026-01-31', saldo_inicial_extracto: 0, saldo_final_extracto: 10 }, actor: @actor)
    svc = Contabilidad::ImportadorExtractoBancario.new
    csv = "fecha,referencia,descripcion,monto\n2026-01-05,ABC,Prueba,10\n"
    args = { conciliacion_id: con[:id], csv: csv, request_key: SecureRandom.uuid, actor: @actor }
    assert svc.ejecutar!(**args, confirmar: false)[:valido]
    bad = "fecha,referencia,descripcion,monto\n2026-01-05,DUP,Uno,10\n2026-01-06,dup,Dos,3\n2026-02-01,OTRO,Tres,abc\n"
    preview = svc.ejecutar!(**args.merge(csv: bad), confirmar: false)
    refute preview[:valido]
    assert preview[:filas].all? { |f| f[:errores].any? }
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) { svc.ejecutar!(**args.merge(csv: bad), confirmar: true) }
    assert_equal 0, PartidaExtractoBancario.where(conciliacion_bancaria_id: con[:id]).count
    first = svc.ejecutar!(**args, confirmar: true)
    assert_equal first[:partida_ids], svc.ejecutar!(**args, confirmar: true)[:partida_ids]
    refute svc.ejecutar!(**args.merge(request_key: SecureRandom.uuid), confirmar: false)[:valido]
    assert_raises(Contabilidad::ConciliacionBancaria::ErrorOperacion) do
      svc.ejecutar!(**args.merge(csv: csv.sub(',10', ',11')), confirmar: true)
    end
    assert_not PartidaExtractoBancario.find(first[:partida_ids].first).destroy
  end
end
