class AddIdempotencyAndChequeLinkToSupplierPayments < ActiveRecord::Migration[7.0]
  def change
    add_column :pago_facturas, :idempotency_key, :string
    add_column :pago_facturas, :request_fingerprint, :string
    add_index :pago_facturas, :idempotency_key, unique: true,
      where: 'idempotency_key IS NOT NULL', name: 'index_pago_facturas_on_idempotency_key'

    add_reference :cheques, :pago_factura, foreign_key: true, index: { unique: true }
    add_column :cheques, :estado_liquidacion, :string
  end
end
