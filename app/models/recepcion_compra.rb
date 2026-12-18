class RecepcionCompra < ApplicationRecord
  self.table_name = 'recepciones_compras'
  HABILITADA = ENV.fetch('NOVAC_RECEPCION_COMPRA_HABILITADA', 'false') == 'true'

  belongs_to :suplidor
  belongs_to :user
  has_many :detalles, class_name: 'RecepcionCompraDetalle', inverse_of: :recepcion_compra, dependent: :restrict_with_error
  has_one :reversion, class_name: 'ReversionRecepcionCompra', dependent: :restrict_with_error

  validates :fecha_efectiva, :motivo, :request_key, :request_fingerprint, presence: true
  validates :request_key, uniqueness: true
  before_update :inmutable
  before_destroy :inmutable

  def self.habilitada?
    (HABILITADA || (Rails.env.test? && ENV['NOVAC_TEST_RECEPCION_COMPRA'] == '1')) && system_has_contabilidad == true
  end

  private

  def inmutable
    errors.add(:base, 'La recepción es histórica; registre una reversa.')
    throw(:abort)
  end
end
