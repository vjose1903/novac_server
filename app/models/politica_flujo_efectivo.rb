class PoliticaFlujoEfectivo < ApplicationRecord
  self.table_name = 'politicas_flujo_efectivo'

  belongs_to :configuracion_flujo_efectivo
  belongs_to :cuenta_contable, optional: true

  OPCIONES = {
    'transferencias_propias' => %w[excluir_del_flujo clasificar_por_regla],
    'efectivo_restringido' => %w[incluir_con_efectivo presentar_separado excluir_del_efectivo],
    'moneda_extranjera' => %w[presentar_efecto_separado clasificar_con_flujo_origen bloquear_sin_tipo_cambio sin_saldos_en_moneda_extranjera],
    'intereses_recibidos' => %w[operacion inversion financiamiento],
    'intereses_pagados' => %w[operacion inversion financiamiento],
    'dividendos_recibidos' => %w[operacion inversion financiamiento],
    'dividendos_pagados' => %w[operacion inversion financiamiento],
    'partidas_no_monetarias' => %w[ajustar_en_indirecto excluir_del_estado bloquear_si_falta_ajuste],
    'base_ajuste_indirecto' => %w[resultado_neto resultado_antes_impuestos resultado_operativo otro_resultado]
  }.freeze
  CLASIFICABLES = %w[intereses_recibidos intereses_pagados dividendos_recibidos dividendos_pagados].freeze
  TRATAMIENTOS_BASE = %w[incluido_en_resultado no_incluido_en_resultado].freeze
  REQUERIDAS = OPCIONES.keys.freeze

  validates :politica, inclusion: { in: OPCIONES.keys }, uniqueness: { scope: :configuracion_flujo_efectivo_id }
  validates :opcion, inclusion: { in: ->(record) { OPCIONES.fetch(record.politica, []) } }
  validates :etiqueta, length: { maximum: 100 }
  validates :tratamiento_base, inclusion: { in: TRATAMIENTOS_BASE }, allow_nil: true
  validates :sin_cuenta_devengada, inclusion: { in: [true, false] }, allow_nil: true
  validates :confirma_sin_impacto_resultado, inclusion: { in: [true, false] }, allow_nil: true
  validate :opcion_es_computable
  validate :base_otro_resultado_completa
  validate :tratamiento_base_solo_en_indirecto
  validate :solo_admitir_durante_publicacion
  before_update :inmutable
  before_destroy :inmutable

  private

  def opcion_es_computable
    return unless politica == 'base_ajuste_indirecto' && opcion == 'otro_resultado'
    return if cuenta_contable.present?

    errors.add(:opcion, 'otro_resultado requiere una cuenta explícita para guardarse.')
  end

  def base_otro_resultado_completa
    return unless politica == 'base_ajuste_indirecto' && opcion == 'otro_resultado'
    errors.add(:etiqueta, 'es obligatoria para identificar el resultado configurado.') if etiqueta.blank?
    errors.add(:cuenta_contable, 'debe ser una cuenta nominal (tipo N), auxiliar y activa.') unless cuenta_contable&.estado? && !cuenta_contable.is_control && cuenta_contable.tipo == 'N'
  end

  def tratamiento_base_solo_en_indirecto
    if CLASIFICABLES.include?(politica)
      if configuracion_flujo_efectivo&.metodo == 'directo' && (tratamiento_base.present? || !sin_cuenta_devengada.nil? || !confirma_sin_impacto_resultado.nil?)
        errors.add(:tratamiento_base, 'solo aplica al método indirecto.')
      end
      if tratamiento_base != 'no_incluido_en_resultado' && !confirma_sin_impacto_resultado.nil?
        errors.add(:confirma_sin_impacto_resultado, 'solo aplica cuando tratamiento_base es no_incluido_en_resultado.')
      end
      return
    end

    errors.add(:tratamiento_base, 'solo aplica a políticas de intereses y dividendos.') if tratamiento_base.present?
    errors.add(:sin_cuenta_devengada, 'solo aplica a políticas de intereses y dividendos.') unless sin_cuenta_devengada.nil?
    errors.add(:confirma_sin_impacto_resultado, 'solo aplica a políticas de intereses y dividendos.') unless confirma_sin_impacto_resultado.nil?
  end

  def inmutable
    errors.add(:base, 'Las políticas de una versión publicada son inmutables.')
    throw(:abort)
  end

  def solo_admitir_durante_publicacion
    return unless new_record?
    return if configuracion_flujo_efectivo&.new_record? || configuracion_flujo_efectivo&.publicacion_en_progreso?

    errors.add(:configuracion_flujo_efectivo, 'ya está publicada; publique un snapshot nuevo para modificar políticas.')
  end
end
