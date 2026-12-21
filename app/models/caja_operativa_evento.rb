class CajaOperativaEvento < ApplicationRecord
  belongs_to :caja_operativa
  belongs_to :user

  validates :accion, inclusion: { in: %w[abrir cerrar reabrir] }
end
