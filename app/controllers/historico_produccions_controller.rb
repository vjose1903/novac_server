class HistoricoProduccionsController < ApplicationController
  before_action :set_historico_produccion, only: [:show]

  # GET /historico_produccions
  def index
    @historico_produccions = HistoricoProduccion.includes(:ingredientes).all
    render json: @historico_produccions.as_json(include: :ingredientes)
  end

  # GET /historico_produccions/1
  def show
    render json: @historico_produccion.as_json(include: :ingredientes)
  end

  # POST /historico_produccions
  def create
    idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :historico_produccion)
    fingerprint = Inventario::Idempotency.fingerprint(
      Inventario::Idempotency.payload_from(params, wrapper: :historico_produccion).merge('actor_id' => get_current_user[:id])
    )
    replay = false
    response_payload = nil
    HistoricoProduccion.transaction do
      Inventario::Ledger.lock!
      if (request = Inventario::Idempotency.find_request!(
        entity_type: 'historico_produccion', action: 'create', key: idempotency_key, fingerprint: fingerprint
      ))
        response_payload = request.response_payload
        replay = true
        next
      end

      if (existente = HistoricoProduccion.lock.find_by(idempotency_key: idempotency_key))
        Inventario::Idempotency.resolve!(existente, fingerprint)
        @historico_produccion = existente
        response_payload = existente.as_json(include: :ingredientes)
        replay = true
        next
      end

      @historico_produccion = HistoricoProduccion.new(historico_produccion_params)
      @historico_produccion.idempotency_key = idempotency_key
      @historico_produccion.request_fingerprint = fingerprint
      @historico_produccion.save!
      @historico_produccion.save_inventory_snapshot!(params[:ingredientes])
      HistoricoProduccion.lock_stock_articles!([@historico_produccion.articulo_id, *@historico_produccion.ingredientes.map(&:articulo_id)])
      @historico_produccion.apply_inventory_movements!
      response_payload = @historico_produccion.as_json(include: :ingredientes)
      Inventario::Idempotency.store_request!(
        entity_type: 'historico_produccion', action: 'create', key: idempotency_key,
        fingerprint: fingerprint, record_id: @historico_produccion.id, actor_id: get_current_user[:id],
        response_payload: response_payload
      )
    end
    render json: response_payload, status: replay ? :ok : :created, location: @historico_produccion
  rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
    render json: { msg: [error.message] }, status: :conflict
  rescue ProductionStockError => error
    render json: { msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { msg: error.record.errors.full_messages }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    request = Inventario::IdempotencyRequest.find_by(entity_type: 'historico_produccion', action: 'create', idempotency_key: idempotency_key)
    if request && request.request_fingerprint == fingerprint
      render json: request.response_payload, status: :ok
      return
    end
    existente = HistoricoProduccion.find_by(idempotency_key: idempotency_key)
    if existente && existente.request_fingerprint == fingerprint
      render json: existente.as_json(include: :ingredientes), status: :ok, location: existente
    else
      render json: { msg: ['La clave de idempotencia ya se utilizó con datos distintos.'] }, status: :conflict
    end
  end

  # PATCH/PUT /historico_produccions/1
  def update
    idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :historico_produccion)
    fingerprint = Inventario::Idempotency.fingerprint(
      Inventario::Idempotency.payload_from(params, wrapper: :historico_produccion).merge(
        'actor_id' => get_current_user[:id], 'record_id' => params[:id].to_i
      )
    )
    response_payload = nil
    HistoricoProduccion.transaction do
      Inventario::Ledger.lock!
      if (request = Inventario::Idempotency.find_request!(
        entity_type: 'historico_produccion', action: 'update', key: idempotency_key, fingerprint: fingerprint
      ))
        response_payload = request.response_payload
        next
      end

      @historico_produccion = HistoricoProduccion.includes(:ingredientes).lock.find(params[:id])
      @historico_produccion.lock!
      raise ProductionStockError, 'Este registro histórico es anterior al seguimiento de ingredientes y no puede editarse con seguridad.' unless @historico_produccion.ingredientes.exists?

      ids_nuevos = HistoricoProduccion.article_ids_from_payload(params[:ingredientes])
      HistoricoProduccion.lock_stock_articles!([@historico_produccion.articulo_id, *@historico_produccion.ingredientes.map(&:articulo_id), *ids_nuevos])
      @historico_produccion.reverse_inventory_movements!
      @historico_produccion.actualizando_con_reversion = true
      @historico_produccion.update!(historico_produccion_params)
      @historico_produccion.ingredientes.destroy_all
      @historico_produccion.save_inventory_snapshot!(params[:ingredientes])
      @historico_produccion.apply_inventory_movements!
      response_payload = @historico_produccion.reload.as_json(include: :ingredientes)
      Inventario::Idempotency.store_request!(
        entity_type: 'historico_produccion', action: 'update', key: idempotency_key,
        fingerprint: fingerprint, record_id: @historico_produccion.id, actor_id: get_current_user[:id],
        response_payload: response_payload
      )
    end
    render json: response_payload
  rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
    render json: { msg: [error.message] }, status: :conflict
  rescue ProductionStockError => error
    render json: { msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => error
    render json: { msg: error.record.errors.full_messages }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    request = Inventario::IdempotencyRequest.find_by(entity_type: 'historico_produccion', action: 'update', idempotency_key: idempotency_key)
    if request && request.request_fingerprint == fingerprint
      render json: request.response_payload
    else
      render json: { msg: ['La clave de idempotencia ya se utilizó con datos distintos.'] }, status: :conflict
    end
  rescue ActiveRecord::RecordNotFound
    request = Inventario::IdempotencyRequest.find_by(entity_type: 'historico_produccion', action: 'update', idempotency_key: idempotency_key)
    if request && request.request_fingerprint == fingerprint
      render json: request.response_payload
    else
      render json: { msg: ['No se encontró el registro histórico indicado.'] }, status: :not_found
    end
  end

  # DELETE /historico_produccions/1
  def destroy
    idempotency_key = Inventario::Idempotency.key_from(params, wrapper: :historico_produccion)
    fingerprint = Inventario::Idempotency.fingerprint(
      Inventario::Idempotency.payload_from(params, wrapper: :historico_produccion).merge(
        'actor_id' => get_current_user[:id], 'record_id' => params[:id].to_i
      )
    )
    response_payload = nil
    HistoricoProduccion.transaction do
      Inventario::Ledger.lock!
      if (request = Inventario::Idempotency.find_request!(
        entity_type: 'historico_produccion', action: 'delete', key: idempotency_key, fingerprint: fingerprint
      ))
        response_payload = request.response_payload
        next
      end

      @historico_produccion = HistoricoProduccion.includes(:ingredientes).lock.find(params[:id])
      HistoricoProduccion.lock_stock_articles!([@historico_produccion.articulo_id, *@historico_produccion.ingredientes.map(&:articulo_id)])
      @historico_produccion.reverse_inventory_movements!
      @historico_produccion.destruyendo_con_reversion = true
      @historico_produccion.destroy!
      response_payload = { deleted: true, id: params[:id].to_i }
      Inventario::Idempotency.store_request!(
        entity_type: 'historico_produccion', action: 'delete', key: idempotency_key,
        fingerprint: fingerprint, record_id: params[:id].to_i, actor_id: get_current_user[:id],
        response_payload: response_payload
      )
    end
    render json: response_payload
  rescue Inventario::Idempotency::Error, Inventario::Idempotency::Conflict => error
    render json: { msg: [error.message] }, status: :conflict
  rescue ProductionStockError => error
    render json: { msg: [error.message] }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    request = Inventario::IdempotencyRequest.find_by(entity_type: 'historico_produccion', action: 'delete', idempotency_key: idempotency_key)
    if request && request.request_fingerprint == fingerprint
      render json: request.response_payload
    else
      render json: { msg: ['La clave de idempotencia ya se utilizó con datos distintos.'] }, status: :conflict
    end
  rescue ActiveRecord::RecordNotFound
    request = Inventario::IdempotencyRequest.find_by(entity_type: 'historico_produccion', action: 'delete', idempotency_key: idempotency_key)
    if request && request.request_fingerprint == fingerprint
      render json: request.response_payload
    else
      render json: { msg: ['No se encontró el registro histórico indicado.'] }, status: :not_found
    end
  end

  private

  # Use callbacks to share common setup or constraints between actions.
  def set_historico_produccion
    @historico_produccion = HistoricoProduccion.includes(:ingredientes).find(params[:id])
  end

  # Only allow a trusted parameter "white list" through.
  def historico_produccion_params
    params.require(:historico_produccion).permit(:user_id, :articulo_id, :cantidad, :medida)
  end
end
