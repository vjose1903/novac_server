class DetalleFactura < ApplicationRecord
  belongs_to :cabecera_factura
  belongs_to :articulo

  validates :cantidad_en_unidades, presence: { message: 'Cantidad en unidades no puede estar vacía.' },
    numericality: { greater_than: 0, message: 'Cantidad en unidades debe ser mayor a 0.' }
  before_update :proteger_snapshot_monetario_fx
  before_destroy :proteger_borrado_snapshot_monetario_fx
  before_update :proteger_distribucion_cargos
  before_destroy -> { proteger_distribucion_cargos(true) }
  before_update :proteger_itbis_mixto
  before_destroy -> { proteger_itbis_mixto(true) }
  before_create :proteger_reemplazo_fiscal
  before_create :proteger_conversion_informativa
  before_update :proteger_conversion_informativa
  before_destroy :proteger_conversion_informativa
  before_update :proteger_reconocimiento_electronico
  before_destroy :proteger_reconocimiento_electronico

  def proteger_conversion_informativa
    ids = [cabecera_factura_id, cabecera_factura_id_in_database].compact.uniq.sort
    origenes = CabeceraFactura.where(id: ids).order(:id).lock.to_a
    return unless origenes.any? do |factura|
      %w[cotizacion pre_venta].include?(factura.tipo.to_s.downcase) &&
        Contabilidad::ConversionInformativa.origen_protegido?(factura.id)
    end

    errors.add(:base, 'El documento informativo conserva una conversión histórica o pendiente.')
    throw :abort
  end

  def proteger_reemplazo_fiscal
    return unless ReemplazoFiscalElectronico.where(factura_fiscal_id: cabecera_factura_id).or(
      ReemplazoFiscalElectronico.where(factura_origen_id: cabecera_factura_id, estado: 'pendiente')).exists?

    errors.add(:base, 'La factura conserva un reemplazo fiscal pendiente o histórico.')
    throw :abort
  end

  def proteger_reconocimiento_electronico
    return if Thread.current[:novac_aplicando_reconocimiento_electronico] == cabecera_factura_id
    reemplazo = ReemplazoFiscalElectronico.where(factura_fiscal_id: cabecera_factura_id).or(
      ReemplazoFiscalElectronico.where(factura_origen_id: cabecera_factura_id, estado: 'pendiente')).exists?
    return unless reemplazo || ReconocimientoVentaElectronica.exists?(cabecera_factura_id: cabecera_factura_id)

    errors.add(:base, 'La línea conserva evidencia de reconocimiento electrónico.')
    throw :abort
  end

  has_one :detalles_facturas_notas
  has_many :asignaciones_despachos_independientes, class_name: 'AsignacionConduceFactura',
    dependent: :restrict_with_error, inverse_of: :detalle_factura
  has_one :asignacion_recepcion_compra, dependent: :restrict_with_error

  def proteger_snapshot_monetario_fx
    return unless total_funcional_decimal_in_database.present?

    campos = %w[total_divisa_decimal itbis_divisa_decimal descuento_divisa_decimal total_funcional_decimal itbis_funcional_decimal descuento_funcional_decimal es_cargo_indirecto cargo_indirecto_asignado_divisa]
    return unless campos.any? { |campo| will_save_change_to_attribute?(campo) }

    errors.add(:base, 'El snapshot monetario de la línea FX es inmutable; registre una nota de crédito o un evento compensatorio.')
    throw(:abort)
  end

  def proteger_borrado_snapshot_monetario_fx
    return unless total_funcional_decimal_in_database.present?

    errors.add(:base, 'No se puede eliminar una línea con snapshot FX; use el flujo de nota de crédito.')
    throw(:abort)
  end

  def proteger_distribucion_cargos(destruyendo = false)
    campos = %w[es_cargo_indirecto cargo_indirecto_asignado_divisa itbis_tratamiento_snapshot]
    return unless destruyendo || campos.any? { |campo| will_save_change_to_attribute?(campo) }
    return unless cabecera_factura&.cargo_indirecto_total_divisa.present? || itbis_tratamiento_snapshot_in_database.present?

    errors.add(:base, 'La distribución histórica de cargos de compra es inmutable.')
    throw(:abort)
  end

  def proteger_itbis_mixto(destruyendo = false)
    return unless cabecera_factura&.itbis_recuperable_compra_snapshot == Inventario::ItbisCompra::POR_LINEA
    campos = %w[articulo_id cantidad cantidad_en_unidades costo total descuento_valor itbis itbis_tratamiento_snapshot]
    return unless destruyendo || campos.any? { |campo| will_save_change_to_attribute?(campo) }

    errors.add(:base, 'El tratamiento histórico de ITBIS por línea es inmutable; registre una nota o reversa autorizada.')
    throw(:abort)
  end

  # ===================================================================================================================================================
  def otras_validaciones(params)
    self.errors.add(:base, "No se puede registrar la factura, el articulo <<#{self.articulo.nombre}>> no tiene medida.")      if params[:unidad] == nil
    self.errors.add(:base, "No se puede registrar la factura, el articulo <<#{self.articulo.nombre}>> no tiene total.")       if params[:total] == nil || params[:total] == 0
    self.errors.add(:base, "No se puede registrar la factura, el articulo <<#{self.articulo.nombre}>> no tiene cantidad.")    if params[:cantidad] == nil || params[:cantidad] == 0
  end


  # ===================================================================================================================================================
  def self.crear_detalle_factura(params, padre, is_save=false, idempotency_key: nil, origen_factura: nil)
    detalle_factura = build_detalle_factura(params, padre, is_save)
    if is_save && !detalle_factura.save
      return error_detalle_response(Response.new, detalle_factura)
    end

    res_proceso = detalle_factura.procesos_detalle(
      params,
      padre,
      idempotency_key: idempotency_key,
      origen_factura: origen_factura
    )

    return error_detalle_response(res_proceso, detalle_factura) unless res_proceso.status_valid && detalle_factura.errors.empty?

    res = Response.new
    res.set_data(detalle_factura)
    res
  rescue Inventario::CompraValorizada::Error => error
    error_detalle_response(Response.new.tap { |response| response.add_msg(error.message) }, DetalleFactura.new)
  end

  private_class_method def self.build_detalle_factura(params, padre, is_save)
    detalle_factura                           = DetalleFactura.new
    detalle_factura.articulo_id               = params[:articulo_id]
    detalle_factura.codigo                    = params[:codigo]
    detalle_factura.unidad                    = params[:unidad]
    detalle_factura.total                     = params[:total]
    detalle_factura.cantidad                  = params[:cantidad]
    articulo = Articulo.includes(:contenido_articulos, :tipo_articulo).find_by(id: detalle_factura.articulo_id)
    detalle_factura.cantidad_en_unidades      = if padre["tipo"].to_s.downcase == TiposFacturasDescripcion.compra.downcase &&
        articulo && Inventario::MovimientoFisico.inventariable?(articulo)
      Inventario::CompraValorizada.cantidad_base!(
        detalle_factura,
        articulo: articulo,
        cantidad_comercial: params[:cantidad] || params['cantidad'],
        unidad: params[:unidad] || params['unidad'],
        cantidad_en_unidades: params[:cantidad_en_unidades] || params['cantidad_en_unidades']
      )
    else
      params[:cantidad_en_unidades] || params['cantidad_en_unidades']
    end
    detalle_factura.itbis                     = params[:itbis]
    if padre['tipo'].to_s.downcase == TiposFacturasDescripcion.compra.downcase
      detalle_factura.itbis_tratamiento_snapshot = params[:itbis_tratamiento_snapshot] || params['itbis_tratamiento_snapshot']
    end
    detalle_factura.precio                    = params[:precio]
    detalle_factura.costo                     = params[:costo]
    detalle_factura.retirado                  = params[:retirado]
    detalle_factura.retirado_en_venta         = params[:retirado_en_venta]
    detalle_factura.descuento_valor           = params[:descuento_valor]
    detalle_factura.es_cargo_indirecto        = params[:es_cargo_indirecto] || params['es_cargo_indirecto'] || false
    detalle_factura.cargo_indirecto_asignado_divisa = params[:cargo_indirecto_asignado_divisa] || params['cargo_indirecto_asignado_divisa']
    detalle_factura.calcular_saco             = params[:calcular_saco] || false
    if params.respond_to?(:key?) && (params.key?(:calcular_itbis_snapshot) || params.key?('calcular_itbis_snapshot'))
      detalle_factura.calcular_itbis_snapshot = params.key?(:calcular_itbis_snapshot) ? params[:calcular_itbis_snapshot] : params['calcular_itbis_snapshot']
    elsif params.respond_to?(:key?) && (params.key?(:calcular_itbis) || params.key?('calcular_itbis'))
      detalle_factura.calcular_itbis_snapshot = params.key?(:calcular_itbis) ? params[:calcular_itbis] : params['calcular_itbis']
    end
    detalle_factura.detalle_factura_nota      = params[:detalle_factura_nota]
    detalle_factura.is_defectuoso             = params[:is_defectuoso] || false
    detalle_factura.is_devuelto               = params[:is_devuelto] || false
    detalle_factura.cabecera_factura_id       = padre[:id] if is_save

    detalle_factura.valid?
    detalle_factura.errors.delete(:cabecera_factura) unless is_save
    detalle_factura.otras_validaciones(params)

    detalle_factura
  end

  private_class_method def self.detalle_listo_para_guardar?(detalle_factura, res_proceso, is_save)
    res_proceso.status_valid &&
      detalle_factura.errors.empty? &&
      (!is_save || detalle_factura.save!)
  end

  private_class_method def self.error_detalle_response(res_proceso, detalle_factura)
    res = Response.new
    res.add_msgs(res_proceso.get_msgs.to_a)
    res.add_msgs(detalle_factura.errors.to_a)
    res.set_status(HTTP_STATUS_CODE[:conflict])
    res
  end

  # ===================================================================================================================================================
  def self.validar_e_inicializar(items, padre, persist=false)
    res_valid  = Response.new
    array_valid=[]

    items.each do |item|
      res_temp = self.crear_detalle_factura(
        item,
        padre,
        persist || !item[:id].nil?,
        idempotency_key: padre.respond_to?(:inventory_idempotency_key) ? padre.inventory_idempotency_key : nil
      )

      if res_temp.status_valid
        array_valid.push(res_temp.get_data)
      else
        return res_temp
      end
    end

    res_valid.set_data array_valid
    return res_valid
  end

  # ===================================================================================================================================================
  def procesos_detalle(params, cabecera, idempotency_key: nil, origen_factura: nil)
    factura_diferida = origen_factura || (cabecera if cabecera.respond_to?(:diferir_efectos_venta_electronica))
    return Response.new if factura_diferida&.diferir_efectos_venta_electronica
    return Response.new if cabecera["tipo"] == TiposFacturasDescripcion.cotizacion
    return Response.new if cabecera["pre_factura"].present? && (!params['is_devuelto'] || params['is_defectuoso'])
    if ActiveModel::Type::Boolean.new.cast(cabecera["is_adelantada"]) &&
       !Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(cabecera)
      return Response.new
    end
    # Una línea vinculada a un despacho independiente ya salió físicamente y
    # tiene WAC/COGS desde el conduce. La asociación se valida y persiste luego
    # de guardar todas las líneas, dentro de la misma transacción de factura.
    asignaciones_conduces = params[:asignaciones_conduces] || params['asignaciones_conduces']
    return Response.new if asignaciones_conduces.is_a?(Array) && asignaciones_conduces.any?
    # La recepción aprobada ya generó la entrada física y WAC. El vínculo se
    # valida y sella al completar las líneas, antes de publicar la factura.
    return Response.new if params[:recepcion_compra_detalle_id].present? || params['recepcion_compra_detalle_id'].present?

    operador = cabecera["pre_factura"].present? ? "+" : operador_inventario(cabecera)
    movimiento_key = nil
    fingerprint = nil
    factura_origen = origen_factura || (cabecera if cabecera.respond_to?(:persisted?) && cabecera.persisted?)
    if idempotency_key.present? && factura_origen && id.present?
      movimiento_key = "factura:#{factura_origen.id}:detalle:#{id}:#{operador}:#{idempotency_key}"
      fingerprint = Inventario::Idempotency.fingerprint(
        {
          articulo_id: articulo_id,
          cantidad_en_unidades: cantidad_en_unidades,
          operador: operador,
          fecha_efectiva: cabecera["fecha_equivalente"],
          vende_sin_inventario: ActiveModel::Type::Boolean.new.cast(params[:vende_sin_inventario]),
          origen_id: factura_origen.id,
          detalle_id: id
        }
      )
    end
    res = MovimientosInventario.movimientos_de_inventario(
      self,
      operador,
      cabecera["fecha_equivalente"],
      "factura",
      cabecera,
      origen: factura_origen,
      detalle_origen: self,
      vende_sin_inventario: params[:vende_sin_inventario],
      evento: "factura_#{operador == '+' ? 'entrada' : 'salida'}",
      request_key: movimiento_key,
      request_fingerprint: fingerprint
    )
    return res unless res.status_valid

    if factura_origen&.tipo.to_s.downcase == TiposFacturasDescripcion.compra.downcase
      key_digest = Inventario::Ledger.fingerprint(idempotency_key: idempotency_key, factura_id: factura_origen.id, detalle_id: id)
      articulo.reload
      Inventario::CompraValorizada.registrar!(
        factura: factura_origen,
        detalle: self,
        configuracion: cabecera.respond_to?(:inventario_costeo_configuracion_snapshot) ? cabecera.inventario_costeo_configuracion_snapshot : nil,
        request_key: "compra-valor:#{factura_origen.id}:#{id}:#{key_digest}"
      )
    elsif factura_origen&.tipo.to_s.downcase == 'venta' &&
        !factura_origen.is_nota? && factura_origen.pre_factura.blank? &&
        (!factura_origen.is_adelantada? || Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(factura_origen)) &&
        Inventario::MovimientoFisico.inventariable?(articulo)
      Inventario::SalidaValorizada.registrar!(
        factura: factura_origen,
        detalle: self,
        movimiento_fisico: res.get_data,
        actor: factura_origen.user
      )
    end
    res
  rescue Inventario::CompraValorizada::Error, Inventario::SalidaValorizada::Error => error
    Response.new.tap do |response|
      response.add_msg(error.message)
      response.set_status(HTTP_STATUS_CODE[:conflict])
    end
  end

  def operador_inventario(cabecera)
    cabecera["tipo"] == "compra" ? "+" : "-"
  end

  # ===================================================================================================================================================
  def self.anular_detalles(detalle, documento, destruir: true, idempotency_key: nil, fecha_efectiva: nil)
    res              = Response.new
    cotizacion = documento.tipo == TiposFacturasDescripcion.cotizacion
    devolucion_preventa = documento.pre_factura.present? && detalle.is_devuelto? && !detalle.is_defectuoso?
    movimiento_fue_aplicado = !cotizacion && (documento.pre_factura.present? ? devolucion_preventa : true)
    reversar_existencia = movimiento_fue_aplicado &&
      (!documento.is_adelantada? || Inventario::EventoSalidaFacturaAdelantada.descuenta_al_facturar?(documento))

    if reversar_existencia
      movimientos_originales = MovimientosInventario.where(
        origen_detalle_type: detalle.class.name,
        origen_detalle_id: detalle.id,
        evento: %w[factura_entrada factura_salida],
        reversa_de_id: nil
      ).order(id: :desc).to_a
      movimiento_original = movimientos_originales.detect { |registro| registro.reversa.nil? }
      operador = if movimiento_original
        OperadoresMovimiento.return_operador(movimiento_original.accion) == '+' ? '-' : '+'
      elsif documento.pre_factura.present?
        '-'
      else
        documento.tipo == TiposFacturasDescripcion.compra.downcase ? '-' : '+'
      end
      legacy_reversion_existente = MovimientosInventario.exists?(
        origen_detalle_type: detalle.class.name,
        origen_detalle_id: detalle.id,
        evento: 'factura_reversa_legacy'
      )

      # Older movements were not linked to their invoice line. Keep the legacy
      # compensation for those records; new movements reverse their exact source.
      if movimiento_original || (movimientos_originales.empty? && !legacy_reversion_existente)
        reverse_key = idempotency_key.present? ? "factura:#{documento.id}:reverse:#{detalle.id}:#{idempotency_key}" : nil
        fingerprint = if reverse_key
          Inventario::Idempotency.fingerprint(
            {
              origen_id: documento.id,
              detalle_id: detalle.id,
              reversa_de_id: movimiento_original&.id,
              operador: operador
            }
          )
        end
        res_movimiento = MovimientosInventario.movimientos_de_inventario(
          detalle,
          operador,
          fecha_efectiva || documento.fecha_equivalente,
          'factura',
          documento,
          origen: documento,
          detalle_origen: detalle,
          reversa_de: movimiento_original,
          evento: movimiento_original ? 'factura_reversa' : 'factura_reversa_legacy',
          request_key: reverse_key,
          request_fingerprint: fingerprint
        )
        return res_movimiento unless res_movimiento.status_valid
      end
    end

    if destruir && !detalle.destroy
      res.add_msgs(detalle.errors.to_a)
      res.set_status(HTTP_STATUS_CODE[:conflict])
    end

    return res
  end

  # ===================================================================================================================================================
  def self.proceso_editar_detalles(factura_nueva, factura_original, idempotency_key: nil)
    res                = Response.new
    factura_nueva['is_adelantada'] = factura_original.is_adelantada
    factura_nueva['evento_salida_factura_adelantada'] = factura_original.evento_salida_factura_adelantada
    factura_nueva['id'] = factura_original.id

    factura_original.detalle_facturas.each do |detalle|
      res_anular       = DetalleFactura.anular_detalles(detalle, factura_original, idempotency_key: idempotency_key)
      return res_anular unless res_anular.status_valid
    end

    factura_nueva['detalle_facturas'].each do |detalle|
      factura_nueva["fecha_equivalente"] = factura_original.fecha_equivalente
      res_temp = self.crear_detalle_factura(
        detalle,
        factura_nueva,
        true,
        idempotency_key: idempotency_key,
        origen_factura: factura_original
      )
      return res_temp unless res_temp.status_valid
    end
    return res
  end

  # ===================================================================================================================================================
  def self.proceso_borrar_detalles(documento, preservar_detalles: false)
    res = Response.new
    if documento.tiene_conduces_activos?
      res.add_msg('La factura tiene conduces activos y no puede anularse hasta que se anulen primero los conduces.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    documento.detalle_facturas.each do |detalle|
      res = DetalleFactura.anular_detalles(detalle, documento, destruir: !preservar_detalles)
      return res unless res.status_valid
    end
    res
  end
end
