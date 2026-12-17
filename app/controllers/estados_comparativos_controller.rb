class EstadosComparativosController < ApplicationController
  before_action :autorizar!

  def show
    data = ActiveRecord::Base.transaction(isolation: :repeatable_read) do
      Contabilidad::EstadosComparativos.new.consultar(**params.permit(:desde, :hasta, :anterior_desde, :anterior_hasta).to_h.symbolize_keys)
    end
    render json: { data: data, msg: [] }
  rescue Contabilidad::EstadosComparativos::Error, ArgumentError => error
    render json: { data: nil, msg: [error.message] }, status: :unprocessable_entity
  end

  def clasificaciones
    render json: { data: { categorias: ClasificacionPatrimonio::CATEGORIAS,
      cuentas: CuentaContable.where(tipo: 'R', is_control: false).order(:codigo).select(:id, :codigo, :descripcion),
      historial: ClasificacionPatrimonio.includes(:cuenta_contable).order(vigente_desde: :desc, id: :desc)
        .map { |c| c.as_json.merge(cuenta_codigo: c.cuenta_contable.codigo) } }, msg: [] }
  end

  def clasificar
    attrs = params.require(:clasificacion).permit(:cuenta_contable_id, :vigente_desde, :categoria, :motivo, :confirmar_reinterpretacion)
    raise ArgumentError, 'Fecha inválida.' unless attrs[:vigente_desde].to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    fecha = Date.iso8601(attrs[:vigente_desde])
    registro = ClasificacionPatrimonio.transaction do
      Contabilidad::AdvisoryLock.acquire!('clasificacion-financiera-cuentas')
      cuenta = CuentaContable.find_by(id: attrs[:cuenta_contable_id])
      clasificaciones = ClasificacionFinancieraCuenta.order(:vigente_desde, :id).group_by(&:cuenta_contable_id)
      cuentas = CuentaContable.all.index_by(&:id)
      servicio = Contabilidad::EstadosComparativos.new
      unless cuenta && servicio.send(:categoria_balance, cuenta, fecha, cuentas, clasificaciones) == 'patrimonio'
        raise ArgumentError, 'La cuenta debe estar clasificada como patrimonio en la fecha indicada.'
      end
      historica = DetalleAsientoContable.joins(:cabeza_asiento_contable).where(cuenta_contable_auxiliar_id: attrs[:cuenta_contable_id])
          .where(cabezas_asientos_contables: { estado: true, is_validated: true })
          .where('cabezas_asientos_contables.fecha_equivalente >= ?', fecha).exists?
      if historica && attrs[:confirmar_reinterpretacion] != true
        raise ArgumentError, 'La vigencia afecta movimientos históricos. Confirme la reinterpretación de la presentación.'
      end
      ClasificacionPatrimonio.create!(attrs.to_h.except('confirmar_reinterpretacion').merge(vigente_desde: fecha, user: current_user, reinterpretacion_historica: historica))
    end
    render json: { data: registro, msg: ['Clasificación registrada.'] }
  rescue ArgumentError, Date::Error, Contabilidad::EstadosComparativos::Error, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ActionController::ParameterMissing => error
    render json: { data: nil, msg: [error.respond_to?(:record) ? error.record.errors.full_messages.to_sentence : error.message] }, status: :unprocessable_entity
  end

  private

  def autorizar!
    unless current_user
      render json: { data: nil, msg: ['Inicie sesión.'] }, status: :unauthorized
      return
    end
    accion = { 'show' => 'read_estados_comparativos', 'clasificaciones' => 'read_clasificacion_patrimonio',
      'clasificar' => 'create_clasificacion_patrimonio' }.fetch(action_name)
    return if current_user.roles_permisos_acciones.joins(permiso_accion: %i[permiso accion])
      .where(permisos: { descripcion: 'reportes_contables' }, acciones: { descripcion: accion }).exists?
    render json: { data: nil, msg: ['No tiene permiso para esta acción.'] }, status: :forbidden
  end
end
