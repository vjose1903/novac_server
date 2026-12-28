class ConfiguracionInventarioCosteo < ApplicationRecord
  self.table_name = 'configuraciones_inventario_costeo'

  ITBIS_RECUPERABLE = %w[separar_credito_fiscal incluir_en_costo por_linea_explicita].freeze
  CARGOS_INDIRECTOS = %w[capitalizar_prorrateados registrar_como_gasto].freeze
  BASES_PRORRATEO = %w[valor_compra cantidad_base asignacion_manual].freeze
  DEVOLUCIONES_COMPRA = %w[revertir_costo_origen promedio_vigente].freeze
  DEVOLUCIONES_VENTA = %w[revertir_costo_origen promedio_vigente].freeze
  COMPRAS_RETROACTIVAS = %w[bloquear_si_hay_movimientos_posteriores reprocesar_ledger ajuste_periodo_abierto].freeze
  INVENTARIO_NEGATIVO = %w[bloquear permitir_con_ultimo_costo permitir_costo_provisional_cero].freeze
  ORDEN_REGULARIZACION_FALTANTES = %w[mas_antiguo_primero mas_reciente_primero].freeze
  TRATAMIENTO_FALTANTES_CIERRE = %w[bloquear_cierre_con_faltantes arrastrar_faltantes_abiertos].freeze
  EVENTO_SALIDA_FACTURA_ADELANTADA = %w[al_facturar al_conducir].freeze
  EXISTENCIA_INICIAL_ARTICULO = %w[ajuste_aprobado_con_costo compra_inicial].freeze
  COGS_CONDUCE_INDEPENDIENTE = %w[al_conducir al_facturar].freeze
  AL_FACTURAR_CONDUCE_INDEPENDIENTE_HABILITADO = ENV.fetch('NOVAC_CONDUCE_INDEPENDIENTE_AL_FACTURAR_HABILITADO', 'false') == 'true'

  # El piloto aislado puede habilitar el circuito en Rails test.
  def self.al_facturar_conduce_independiente_habilitado?
    AL_FACTURAR_CONDUCE_INDEPENDIENTE_HABILITADO ||
      (Rails.env.test? && ENV['NOVAC_TEST_AL_FACTURAR_CONDUCE_INDEPENDIENTE'] == '1')
  end
  CAMPOS_POLITICA = %i[
    itbis_recuperable cargos_indirectos base_prorrateo devoluciones_compra devoluciones_venta
    compras_retroactivas inventario_negativo evento_salida_factura_adelantada existencia_inicial_articulo
    cogs_conduce_independiente orden_regularizacion_faltantes tratamiento_faltantes_cierre
  ].freeze

  belongs_to :user_actualizacion, class_name: 'User', optional: true

  validates :singleton_key, inclusion: { in: ['principal'] }, uniqueness: true
  validates :itbis_recuperable, inclusion: { in: ITBIS_RECUPERABLE }, allow_nil: true
  validates :cargos_indirectos, inclusion: { in: CARGOS_INDIRECTOS }, allow_nil: true
  validates :base_prorrateo, inclusion: { in: BASES_PRORRATEO }, allow_nil: true
  validates :devoluciones_compra, inclusion: { in: DEVOLUCIONES_COMPRA }, allow_nil: true
  validates :devoluciones_venta, inclusion: { in: DEVOLUCIONES_VENTA }, allow_nil: true
  validates :compras_retroactivas, inclusion: { in: COMPRAS_RETROACTIVAS }, allow_nil: true
  validates :inventario_negativo, inclusion: { in: INVENTARIO_NEGATIVO }, allow_nil: true
  validates :orden_regularizacion_faltantes, inclusion: { in: ORDEN_REGULARIZACION_FALTANTES }, allow_nil: true
  validates :tratamiento_faltantes_cierre, inclusion: { in: TRATAMIENTO_FALTANTES_CIERRE }, allow_nil: true
  validates :evento_salida_factura_adelantada, inclusion: { in: EVENTO_SALIDA_FACTURA_ADELANTADA }, allow_nil: true
  validates :existencia_inicial_articulo, inclusion: { in: EXISTENCIA_INICIAL_ARTICULO }, allow_nil: true
  validates :cogs_conduce_independiente, inclusion: { in: COGS_CONDUCE_INDEPENDIENTE }, allow_nil: true
  validates :revision, numericality: { only_integer: true, greater_than: 0 }

  def configurada?
    required = %i[
      cargos_indirectos devoluciones_compra compras_retroactivas
      inventario_negativo evento_salida_factura_adelantada
    ]
    required.all? { |campo| public_send(campo).present? } &&
      (cargos_indirectos != 'capitalizar_prorrateados' || base_prorrateo.present?) &&
      (!%w[permitir_costo_provisional_cero permitir_con_ultimo_costo].include?(inventario_negativo) ||
        (orden_regularizacion_faltantes.present? && tratamiento_faltantes_cierre.present?))
  end
end
