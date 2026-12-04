class EventoClasificacionManualFlujoEfectivo < ApplicationRecord
  self.table_name = 'eventos_clasificacion_manual_flujo_efectivo'

  ACCIONES = %w[asignada reclasificada retirada eliminada].freeze

  belongs_to :detalle_asiento_contable, optional: true
  belongs_to :regla_flujo_efectivo, optional: true
  belongs_to :usuario, class_name: 'User'

  validates :detalle_id_snapshot, :cabeza_asiento_id_snapshot, :fecha_equivalente_snapshot,
    :cuenta_contable_id_snapshot, :accion, presence: true
  validates :accion, inclusion: { in: ACCIONES }
  validate :regla_segun_accion
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  def self.ultimo_por_detalle(detalle_id)
    where(detalle_id_snapshot: detalle_id).order(id: :desc).first
  end

  def clasificacion_activa?
    %w[asignada reclasificada].include?(accion) && regla_flujo_efectivo&.selector_tipo == 'manual'
  end

  private

  def regla_segun_accion
    return unless %w[asignada reclasificada].include?(accion)

    errors.add(:regla_flujo_efectivo, 'debe ser una regla manual publicada.') unless regla_flujo_efectivo&.selector_tipo == 'manual'
  end

  def rechazar_mutacion
    errors.add(:base, 'El historial de clasificación manual EFE es append-only.')
    throw(:abort)
  end
end
