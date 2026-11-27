require 'test_helper'

class NotaCancellationContractTest < ActiveSupport::TestCase
  def nota_source
    @nota_source ||= File.read(Rails.root.join('app/models/nota.rb'))
  end

  def cancellation_method
    nota_source[
      nota_source.index('def self.anular_nota(params)')...nota_source.index('def self.validate_nota_cancellation_scope!')
    ]
  end

  test 'la anulación exige clave, motivo y actor y persiste metadata auditable' do
    assert_includes cancellation_method, 'Inventario::Idempotency.key_from(params, wrapper: :nota)'
    assert_includes cancellation_method, "raise Inventario::Idempotency::Error, 'Debe indicar el motivo de la anulación.' if reason.blank?"
    assert_includes cancellation_method, "if actor_id.blank?"
    assert_includes cancellation_method, 'estado: false, anulada_at: fecha_anulacion, anulada_por_id: actor_id.to_i, motivo_anulacion: reason'
    migration = File.read(Rails.root.join('db/migrate/20261127160000_add_cancellation_audit_to_notas.rb'))
    assert_includes migration, 'add_reference :notas, :anulada_por'
    assert_includes migration, ':motivo_anulacion'
    assert_includes nota_source, "belongs_to :usuario_anulador, class_name: 'User', foreign_key: :anulada_por_id, optional: true"
  end

  test 'el receipt cancel se confirma junto con efectos y replay no vuelve a aplicarlos' do
    assert_includes cancellation_method, "entity_type: 'nota', action: 'cancel'"
    assert_includes cancellation_method, 'res = replay_nota_cancellation_request(receipt)'
    assert_includes cancellation_method, 'if nota.anulada_at.present?'
    assert_includes cancellation_method, "raise Inventario::Idempotency::Conflict, 'La nota ya está anulada.'"
    assert_includes cancellation_method, "raise Inventario::Idempotency::Conflict, 'La nota no está activa y no se puede anular desde este flujo.'"
    assert_operator cancellation_method.index('if nota.anulada_at.present?'), :<, cancellation_method.index('unless nota.estado')
    assert_includes cancellation_method, "response_payload: { state: 'succeeded'"
    assert_operator cancellation_method.index('Inventario::Ledger.lock!'), :<, cancellation_method.index('Nota.lock.find_by')
    assert_operator cancellation_method.index('reversals.each'), :<, cancellation_method.index('Inventario::Idempotency.store_request!')
    assert_operator cancellation_method.index('Cliente.calculate_balance_cliente'), :<, cancellation_method.index('Inventario::Idempotency.store_request!')
  end

  test 'solo bloquea receipts fiscales en curso o con evidencia DGII y permite un succeeded local normal' do
    guard = nota_source[
      nota_source.index('def self.validate_nota_cancellation_scope!')...nota_source.index('def self.lock_note_source_movements!')
    ]

    assert_includes guard, 'TiposNotasId.credito_electronica'
    assert_includes guard, 'TiposNotasId.debito_electronica'
    assert_includes guard, 'nota.serie == SerieFactura.electronica'
    assert_includes guard, '%w[pending uncertain]'
    assert_includes guard, 'trackId fecha_hora_firma security_code xml_file_name qr_url_dgii is_aceptada dgii_message'
    assert_includes guard, "receipt_data = create_payload['data'].is_a?(Hash) ? create_payload['data'] : {}"
    assert_includes guard, 'receipt_dgii_fields'
    assert_includes guard, 'if dgii_fields || receipt_dgii_fields'
    assert_not_includes guard, "%w[pending uncertain succeeded]"
  end

  test 'el crédito legacy sin una fuente exacta se bloquea y la reversión referencia su movimiento original' do
    guard = nota_source[
      nota_source.index('def self.lock_note_source_movements!')...nota_source.index('def self.recalcular_estado_factura_tras_anulacion!')
    ]

    assert_includes guard, "origen_type: 'Nota', origen_id: nota.id"
    assert_includes guard, "origen_detalle_type: 'DetalleFacturaNota'"
    assert_includes guard, "linked.length == 1 && linked.first.evento == 'nota_credito_devolucion'"
    assert_includes guard, 'requiere revisión manual'
    assert_includes guard, 'linked.empty?'
    assert_operator guard.index('linked.empty?'), :<, guard.index('inventariable = articulo.nombre')
    assert_includes cancellation_method, 'reversa_de: movimiento_origen'
    assert_includes cancellation_method, "evento: 'nota_credito_anulacion'"
    physical_service = File.read(Rails.root.join('app/services/inventario/movimiento_fisico.rb'))
    assert_includes physical_service, '(inventariable?(articulo) || reversa_de.present?)'
    assert_includes cancellation_method, "reason = (params[:motivo_anulacion] || params.dig(:nota, :motivo_anulacion)).to_s.strip"
  end

  test 'la anulación de nota débito valida saldos antes de revertir y rechaza resultados negativos' do
    balances = nota_source[
      nota_source.index('def self.validate_nota_cancellation_balances!')...nota_source.index('def self.recalcular_estado_factura_tras_anulacion!')
    ]

    assert_includes balances, 'debit_note = nota.tipo_factura_id.to_i == TiposNotasId.debito'
    assert_includes balances, "'No se puede anular la nota débito porque pagos posteriores dejarían el balance del cliente negativo.'"
    assert_includes balances, "'No se puede anular la nota débito porque pagos posteriores dejarían negativo el balance de una factura aplicada.'"
    assert_includes cancellation_method, 'validate_nota_cancellation_balances!(nota, cliente, aplicaciones, facturas_por_id)'
    assert_operator cancellation_method.index('validate_nota_cancellation_balances!'), :<, cancellation_method.index('reversals.each')
    assert_operator cancellation_method.index('reversals.each'), :<, cancellation_method.index('nota.update!(estado: false')
  end

  test 'la anulación invierte saldos de cliente/factura y recalcula estado y tiene_nota' do
    assert_includes cancellation_method, 'operador_cliente = credit_note ?' + " '+' : '-'"
    assert_includes cancellation_method, 'Cliente.calculate_balance_cliente(cliente.id, nota.total.to_d.abs, operador_cliente)'
    assert_includes cancellation_method, 'credit_note ? balance + monto : balance - monto'
    assert_includes cancellation_method, 'recalcular_estado_factura_tras_anulacion!(factura)'
    assert_includes cancellation_method, 'factura.tiene_nota = FacturaAplicada.joins(:nota)'
    assert_includes nota_source, 'total_en_contra = factura.get_total_modificado_por_notas(TiposNotas.credito).to_d'
  end
end
