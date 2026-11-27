module Inventario
  class IdempotencyRequest < ApplicationRecord
    self.table_name = 'inventario_idempotency_requests'

    belongs_to :actor, class_name: 'User'

    validates :entity_type, :action, :idempotency_key, :request_fingerprint, :record_id, :response_payload, presence: true

    before_destroy do
      errors.add(:base, 'Los recibos de idempotencia no se pueden borrar.')
      throw :abort
    end
  end
end
