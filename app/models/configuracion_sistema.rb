class ConfiguracionSistema < ApplicationRecord
  self.table_name = 'configuraciones_sistema'

  SINGLETON_KEY = 'principal'.freeze

  validates :singleton_key, inclusion: { in: [SINGLETON_KEY] }, uniqueness: true
  validates :firebase_empresa_id, presence: true
  validates :has_contabilidad, inclusion: { in: [true, false] }, allow_nil: true

  def self.current
    find_by(singleton_key: SINGLETON_KEY)
  end

  def self.with_firebase_sync_lock(&block)
    transaction(requires_new: true) do
      connection.execute("SELECT pg_advisory_xact_lock(hashtext('novac_configuracion_sistema'), 1)")
      block.call
    end
  end

  def self.synchronize_firebase!(empresa_id:, has_contabilidad:, revision: nil)
    unless has_contabilidad == true || has_contabilidad == false
      raise ArgumentError, 'La configuración has_contabilidad debe ser booleana.'
    end

    setting = create_or_find_by!(singleton_key: SINGLETON_KEY) do |record|
      record.firebase_empresa_id = empresa_id
      record.has_contabilidad = has_contabilidad
      record.firebase_revision = revision
      record.firebase_synchronized_at = Time.current
    end
    setting.update!(
      firebase_empresa_id: empresa_id,
      has_contabilidad: has_contabilidad,
      firebase_revision: revision,
      firebase_synchronized_at: Time.current
    )
    setting
  end

  def synchronized_for?(empresa_id)
    firebase_empresa_id == empresa_id && [true, false].include?(has_contabilidad)
  end
end
