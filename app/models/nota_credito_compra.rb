class NotaCreditoCompra < ApplicationRecord
  self.table_name = 'notas_credito_compras'

  ESTADOS = %w[pendiente_contabilizar].freeze
  TIPOS_DOCUMENTO = %w[regular electronico].freeze

  belongs_to :cabecera_factura
  belongs_to :suplidor
  belongs_to :user
  belongs_to :divisa
  belongs_to :tasa_cambio, class_name: 'TasaCambio', optional: true
  has_one :reserva_documento, class_name: 'NotaCreditoCompraReservaDocumento', foreign_key: :nota_credito_compra_id,
    dependent: :restrict_with_error
  has_one :disposicion_local, class_name: 'DisposicionNotaCreditoCompra', foreign_key: :nota_credito_compra_id,
    dependent: :restrict_with_error
  has_one :reversion_local, class_name: 'ReversionNotaCreditoCompra', foreign_key: :nota_credito_compra_id,
    dependent: :restrict_with_error
  has_many :detalles, class_name: 'DetalleNotaCreditoCompra', foreign_key: :nota_credito_compra_id,
    inverse_of: :nota_credito_compra, dependent: :restrict_with_error

  scope :no_dispuestas, -> { where.not(id: DisposicionNotaCreditoCompra.select(:nota_credito_compra_id)) }

  validates :numero_documento, :divisa_codigo_snapshot, :idempotency_key, :request_fingerprint,
    :fecha_documento, :fecha_equivalente, presence: true
  validates :numero_documento, length: { maximum: 100 }
  validates :descripcion, length: { maximum: 2000 }, allow_nil: true
  validates :idempotency_key, uniqueness: true
  validates :tipo_documento, inclusion: { in: TIPOS_DOCUMENTO }
  validates :estado, inclusion: { in: ESTADOS }
  validates :importe_divisa, :tasa_factura_snapshot, :importe_funcional_estimado,
    numericality: { greater_than: 0 }
  validates :tasa_documento_suplidor_snapshot, numericality: { greater_than: 0 }, allow_nil: true
  validate :validar_origen_compra
  validate :validar_tasa_documento
  before_update :rechazar_cambios
  before_destroy :rechazar_eliminacion

  def contabilizada?
    ContabilizacionAutomatica.exists?(evento_key: %w[nota_credito_compra_fx nota_credito_compra_local], origen_type: self.class.name,
      origen_id: id, revision: 1, estado: 'procesada')
  end

  def local_contable?
    divisa_codigo_snapshot.to_s.upcase == 'DOP' && tasa_factura_snapshot.to_d == 1
  end

  def revertida?
    reversion_local.present?
  end

  def estado_contable
    return 'no_aplicar_localmente' if dispuesta?
    return 'revertida' if revertida?
    return 'contabilizada' if contabilizada?

    'pendiente_contabilizar'
  end

  def anulable?
    false
  end

  def dispuesta?
    disposicion_local.present?
  end

  private

  def validar_tasa_documento
    errors.add(:tasa_cambio, 'es obligatoria para una nota en moneda extranjera.') if !local_contable? && tasa_cambio.blank?
  end

  def validar_origen_compra
    return unless cabecera_factura && suplidor

    if cabecera_factura.detalle_facturas.joins(:asignacion_recepcion_compra).exists? &&
        (!RecepcionCompra.habilitada? || tipo_documento != 'regular' || !local_contable?)
      errors.add(:cabecera_factura, 'solo admite notas locales regulares con el flujo de recepción habilitado.')
    end

    errors.add(:cabecera_factura, 'debe ser una factura de compra activa del suplidor seleccionado.') unless
      cabecera_factura.tipo.to_s.casecmp('compra').zero? && cabecera_factura.estado? && cabecera_factura.suplidor_id == suplidor_id
    errors.add(:suplidor, 'debe estar activo.') unless suplidor.estado?
    errors.add(:divisa, 'debe coincidir con la divisa de la factura de compra.') unless cabecera_factura.divisa_id == divisa_id
  end

  def rechazar_cambios
    errors.add(:base, 'La nota de crédito recibida es inmutable; registre una nota correctiva si corresponde.')
    throw(:abort)
  end

  def rechazar_eliminacion
    errors.add(:base, 'La nota de crédito recibida es inmutable y no se puede eliminar.')
    throw(:abort)
  end
end
