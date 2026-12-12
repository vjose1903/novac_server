class AllowExplicitlyEnabledLinkedDepositOrigin < ActiveRecord::Migration[7.1]
  CHECK_NAME = 'chk_origen_config_liq_depositos_tipo_modo'.freeze
  CHECK_ENABLED = "(tipo_origen = 'traslado_caja' AND modo_contrapartida = 'cuenta_fija') OR " \
    "(tipo_origen = 'cobro_vinculado' AND modo_contrapartida = 'cuenta_origen_vinculada') OR " \
    "(tipo_origen = 'otro' AND modo_contrapartida = 'seleccion_documento')"
  CHECK_PREVIOUS = "(tipo_origen = 'traslado_caja' AND modo_contrapartida = 'cuenta_fija') OR " \
    "(tipo_origen = 'cobro_vinculado' AND modo_contrapartida = 'cuenta_origen_vinculada' AND habilitado = FALSE) OR " \
    "(tipo_origen = 'otro' AND modo_contrapartida = 'seleccion_documento')"

  def up
    remove_check_constraint :origenes_configuracion_liquidaciones_depositos, name: CHECK_NAME
    add_check_constraint :origenes_configuracion_liquidaciones_depositos, CHECK_ENABLED, name: CHECK_NAME
  end

  def down
    remove_check_constraint :origenes_configuracion_liquidaciones_depositos, name: CHECK_NAME
    add_check_constraint :origenes_configuracion_liquidaciones_depositos, CHECK_PREVIOUS, name: CHECK_NAME
  end
end
