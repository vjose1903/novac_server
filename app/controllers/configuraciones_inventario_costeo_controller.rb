class ConfiguracionesInventarioCosteoController < ApplicationController
  before_action :authorize_action!

  def show
    render json: { data: servicio.mostrar, msg: [] }, status: :ok
  rescue Inventario::ConfiguracionCosteo::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def update
    servicio.guardar!(atributos: parametros_configuracion, actor: current_user)
    data = servicio.mostrar
    render json: { data: data, msg: ['Configuración de inventario y costeo guardada. Las políticas aún no se aplican a los movimientos.'] }, status: :ok
  rescue Inventario::ConfiguracionCosteo::ConflictoRevision => error
    render json: { data: nil, msg: [error.message] }, status: :conflict
  rescue ActionController::ParameterMissing, Inventario::ConfiguracionCosteo::Error, ActiveRecord::RecordInvalid => error
    render json: { data: nil, msg: mensajes_error(error) }, status: :unprocessable_entity
  end

  def simular_compra_retroactiva
    datos = params.require(:simulacion).permit(:articulo_id, :fecha_efectiva, :cantidad_base, :costo_unitario_funcional).to_h.symbolize_keys
    resultado = Inventario::SimulacionCompraRetroactiva.new.evaluar!(**datos)
    render json: { data: resultado, msg: [] }, status: :ok
  rescue ActionController::ParameterMissing, Inventario::SimulacionCompraRetroactiva::Error => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  private

  def authorize_action!
    accion = %w[show simular_compra_retroactiva].include?(action_name) ? 'read_one' : 'update'
    unless current_user
      render json: { data: nil, msg: ['Para realizar esta acción debe iniciar sesión.'] }, status: :unauthorized
      return
    end

    autorizado = current_user.roles_permisos_acciones
      .joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'configuracion_inventario_costeo' }, acciones: { descripcion: accion })
      .exists?
    return if autorizado

    render json: { data: nil, msg: ['No tiene permiso para administrar las políticas de inventario y costeo.'] }, status: :forbidden
  end

  def parametros_configuracion
    parametros = params.require(:configuracion_inventario_costeo)
    permitidos = %i[
      expected_revision itbis_recuperable cargos_indirectos base_prorrateo
      devoluciones_compra devoluciones_venta compras_retroactivas inventario_negativo evento_salida_factura_adelantada
      existencia_inicial_articulo cogs_conduce_independiente orden_regularizacion_faltantes tratamiento_faltantes_cierre
    ]
    desconocidos = parametros.keys.map(&:to_sym) - permitidos
    if desconocidos.any?
      raise Inventario::ConfiguracionCosteo::Error, "Campos de configuración desconocidos: #{desconocidos.join(', ')}."
    end
    parametros.permit(*permitidos).to_h.symbolize_keys
  end

  def servicio
    @servicio ||= Inventario::ConfiguracionCosteo.new
  end

  def mensajes_error(error)
    error.is_a?(ActiveRecord::RecordInvalid) ? error.record.errors.full_messages : [error.message]
  end
end
