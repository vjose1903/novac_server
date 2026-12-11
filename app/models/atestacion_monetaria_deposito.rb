class AtestacionMonetariaDeposito < ApplicationRecord
  self.table_name = 'atestaciones_monetarias_depositos'

  FUENTES_TASA = %w[documento_original soporte_bancario declaracion_verificada].freeze

  belongs_to :deposito
  belongs_to :user
  belongs_to :divisa
  belongs_to :moneda_funcional, class_name: 'Divisa'

  validates :es_moneda_funcional_snapshot, inclusion: { in: [true, false] }
  validates :divisa_codigo_snapshot, :fuente_tasa, :referencia_evidencia, :motivo,
    :atestada_at, :request_key, :request_fingerprint, presence: true
  validates :fuente_tasa, inclusion: { in: FUENTES_TASA }
  validates :divisa_codigo_snapshot, length: { maximum: 80 }
  validates :referencia_evidencia, :motivo, length: { maximum: 500 }
  validates :request_key, length: { maximum: 200 }, uniqueness: true
  validates :deposito_id, uniqueness: true
  validates :version, numericality: { only_integer: true, equal_to: 1 }
  validates :moneda_funcional_id, :divisa_id, numericality: { only_integer: true, greater_than: 0 }
  validates :importe_divisa, :tasa_aplicada, :importe_funcional, numericality: { greater_than: 0 }
  validate :snapshot_demostrable_en_campos_originales
  validate :moneda_funcional_usa_tasa_uno
  before_update :rechazar_mutacion
  before_destroy :rechazar_mutacion

  private

  def snapshot_demostrable_en_campos_originales
    return unless deposito
    unless deposito.divisa_id.to_s == divisa_id.to_s && deposito.monto.to_d.round(6, BigDecimal::ROUND_HALF_UP) == importe_divisa.to_d &&
        deposito.tasa.to_d.round(10, BigDecimal::ROUND_HALF_UP) == tasa_aplicada.to_d &&
        deposito.monto_local.to_d.round(6, BigDecimal::ROUND_HALF_UP) == importe_funcional.to_d &&
        (importe_divisa.to_d * tasa_aplicada.to_d).round(6, BigDecimal::ROUND_HALF_UP) == importe_funcional.to_d
      errors.add(:base, 'La atestación debe coincidir con divisa, monto, tasa e importe funcional persistidos del depósito.')
    end
    if [true, false].include?(deposito.es_moneda_funcional_snapshot) || deposito.divisa_codigo_snapshot.present?
      errors.add(:base, 'La atestación solo aplica cuando el depósito carece de snapshot monetario original.')
    end
    if deposito.liquidaciones_depositos.exists?
      errors.add(:deposito, 'ya tiene una liquidación contable y no admite atestación retroactiva.')
    end
  end

  def moneda_funcional_usa_tasa_uno
    if es_moneda_funcional_snapshot == true && moneda_funcional_id.to_s != divisa_id.to_s
      errors.add(:moneda_funcional_id, 'debe coincidir con la divisa declarada como moneda funcional.')
    elsif es_moneda_funcional_snapshot == false && moneda_funcional_id.to_s == divisa_id.to_s
      errors.add(:moneda_funcional_id, 'debe ser distinta de la divisa declarada como extranjera.')
    end
    return unless es_moneda_funcional_snapshot == true && tasa_aplicada.present?
    return if tasa_aplicada.to_d == BigDecimal('1')
    errors.add(:tasa_aplicada, 'debe ser 1 si se declara moneda funcional.')
  end

  def rechazar_mutacion
    errors.add(:base, 'La atestación monetaria es append-only y no se puede modificar ni eliminar.')
    throw(:abort)
  end
end
