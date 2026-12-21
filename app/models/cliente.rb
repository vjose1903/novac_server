class Cliente < ApplicationRecord
  after_initialize :init, if: :new_record?

  belongs_to :imagen, optional: true
  belongs_to :municipio, optional: true,                  class_name: 'Municipio'
  belongs_to :vendedor, optional: true,                  class_name: 'User'

  has_many  :documentos_de_identidad,    :as => :origen,           dependent: :destroy, class_name: 'DocumentoDeIdentidad'
  has_many  :entidad_cuentas_contables,  :as => :origen_entidad,   dependent: :destroy, class_name: 'EntidadCuentaContable'
  has_many  :imagenes,                   :as => :origen_img,       dependent: :destroy, class_name: 'Imagen'
  has_one   :provincia,                                                                 class_name: 'Provincia', through: :municipio

  validates :nombre,              presence: { :message => 'Nombre del cliente no puede estar vacío.' },         uniqueness: { scope: [:estado, :apellido], case_sensitive: false, :message => 'Cliente ya está registrado' }, :if => :estado
  validates :apellido,            presence: { :message => 'Apellido del cliente no puede estar vacío.' }
  validates :telefono,            presence: { :message => 'Telefono del cliente no puede estar vacío.' }
  validates :sexo,                presence: { :message => 'Sexo del cliente no puede estar vacío.' }
  validates :limite_credito,      presence: { :message => 'Dias de crédito del cliente no puede estar vacío.' }
  validates :maximo_credito,      presence: { :message => 'Cantidad de crédito del cliente no puede estar vacío.' }
  validates :vendedor_id,         presence: { :message => 'Debe de seleccionar un vendedor para el cliente.' }
  validates :direccion,           presence: { :message => 'Direccion del cliente no puede estar vacío.' }
  validates :municipio,           presence: { :message => 'Municipio del cliente no puede estar vacío.' }, if: -> { create_validations }

  attr_accessor :create_validations

  # =========================================================================================================================================================

  def otras_validaciones(params, has_contabilidad)
    if has_contabilidad
      cliente_configs = ConfiguracionEntidadCuenta.where(:entidad => ConfigEntidadCuentaCont.cliente)

      if !params.has_key?(:cuentas_contables) || params[:cuentas_contables].nil? || ( cliente_configs.length < params[:cuentas_contables].length )
        self.errors.add(:base, 'Debe de especificar todos los atributos para cuentas contables.')
      end
    end
  end



  def init
    self.balance = 0                unless self.balance
  end

  # =========================================================================================================================================================

  def self.models_includes
    includes = [
      :documentos_de_identidad,
      :imagen,
      :imagenes,
      :municipio,
      :provincia,
      :vendedor,
      { entidad_cuentas_contables: [ :cuenta_contable, :configuracion_entidad_cuenta ] },
    ]
    return includes
  end

  def self.filter_order_columns
    {
      'id' => 'clientes.id', 'nombre' => 'clientes.nombre', 'apellido' => 'clientes.apellido',
      'telefono' => 'clientes.telefono', 'direccion' => 'clientes.direccion',
      'limite_credito' => 'clientes.limite_credito', 'maximo_credito' => 'clientes.maximo_credito',
      'balance' => 'clientes.balance', 'created_at' => 'clientes.created_at', 'updated_at' => 'clientes.updated_at'
    }
  end

  def self.parse_filter_order(order_by)
    ORDER_MANAGER.parse_safe(order_by, filter_order_columns, 'clientes.id ASC')
  end

  # =========================================================================================================================================================

  def nombre_completo
    nombre    = self.nombre.capitalize
    nombre    += " #{self.apellido.capitalize}" unless self.apellido.blank?
    nombre    = nombre.gsub('  ', ' ').strip
    nombre
  end

  # =========================================================================================================================================================

  def self.create_update_cliente(params , is_save=false)
    res                            = Response.new
    has_contabilidad                = system_has_contabilidad
    image_upload = if params.key?(:imagen) && !params[:imagen].nil?
      ImageUpload.new(params[:imagen])
    end

    Cliente.transaction do

      cliente                      = Cliente.where(:id => params[:id]).first_or_initialize

      cliente.imagen_id            = params[:imagen_id]                       if params.obj_has?(:imagen_id)
      cliente.nombre               = params[:nombre]                          if params.obj_has?(:nombre)
      cliente.apellido             = params[:apellido]                        if params.obj_has?(:apellido)
      cliente.limite_credito       = params[:limite_credito]                  if params.obj_has?(:limite_credito)
      cliente.telefono             = params[:telefono]                        if params.obj_has?(:telefono)
      cliente.direccion            = params[:direccion]                       if params.obj_has?(:direccion)
      cliente.sexo                 = params[:sexo]                            if params.obj_has?(:sexo)
      cliente.maximo_credito       = params[:maximo_credito]                  if params.obj_has?(:maximo_credito)
      cliente.vendedor_id          = params[:vendedor_id]                     if params.obj_has?(:vendedor_id)
      cliente.municipio_id         = params[:municipio_id]                    if params.obj_has?(:municipio_id)
      cliente.estado               = true

      cliente.create_validations   = true
      cliente.valid?

      cliente.otras_validaciones(params, has_contabilidad)

      if has_contabilidad
        cuentas_config = { view_prima: false, tipo_categoria: CatContable.categoria_entidad_contable, descripcion_cuenta: cliente.nombre_completo }.with_indifferent_access
        EntCuentaContable.parsear_cuentas_contables(params, cuentas_config, true ) if cliente.errors.empty?
      end

      if cliente.errors.empty?
        dependencias = [
          { modelo: DocumentoDeIdentidad,  key_object: 'documentos_de_identidad',     padre: cliente },
          { modelo: Imagen,                key_object: 'imagenes',                    padre: cliente }
        ]

        dependencias.push({ modelo: EntidadCuentaContable, key_object: 'entidad_cuentas_contables', padre: cliente }) if has_contabilidad

        res = crear_actualizar_dependencias(dependencias, params) { |key_object, dependencia_data|
          cliente.documentos_de_identidad    = dependencia_data if key_object == 'documentos_de_identidad'
          cliente.entidad_cuentas_contables  = dependencia_data if key_object == 'entidad_cuentas_contables'
          cliente.imagenes                   = dependencia_data if key_object == 'imagenes'
        }

        if res.status_valid && cliente.save!
          if params.key?(:imagen)
            cliente.update!(imagen: image_upload.nil? ? nil : Imagen.create!(image_upload.record_attributes(cliente)))
          end

          res.set_data(serialize_parser(cliente, {all: true}))
          action = params[:id] ? 'actualizado' : 'creado'
          res.add_msg("Cliente #{action} correctamente.")
        end
      end


      unless cliente.errors.empty?
        res.add_msgs(cliente.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback if !cliente.errors.empty? || !res.status_valid
    end

    return res
  rescue ImageUpload::Invalid => error
    res.add_msg(error.message)
    res.set_status(:unprocessable_entity)
    res
  end

  # =========================================================================================================================================================

  def self.filtrarCliente(arg, paginate_options)
    res = Response.new(paginate_options)
    # Divide la búsqueda en palabras individuales
    palabras_busqueda = arg.to_s.downcase.split

    # Empieza con todos los clientes activos
    query = Cliente.where(estado: true)
                   .joins("LEFT JOIN documentos_de_identidad ON clientes.id = documentos_de_identidad.origen_id
            AND documentos_de_identidad.origen_type = 'Cliente'
            AND documentos_de_identidad.principal = true")

    query = query.where('clientes.sexo IS NOT NULL').distinct

    palabras_busqueda.each do |palabra|
      palabra = "%#{ActiveRecord::Base.sanitize_sql_like(palabra)}%"
      query = query.where("immutable_unaccent(clientes.nombre) ILIKE immutable_unaccent(:palabra) OR immutable_unaccent(clientes.apellido) ILIKE immutable_unaccent(:palabra) OR immutable_unaccent(documentos_de_identidad.documento) ILIKE immutable_unaccent(:palabra)", palabra: palabra)
    end

    clientes = query.order(Arel.sql(parse_filter_order(paginate_options['order_by'])))

    if clientes.exists?
      res.set_data(clientes, { all: true }, Cliente.models_includes)
    else
      res.set_data([])
      cantidad_registros = Cliente.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? 'No existen clientes registrados.' : 'No existe cliente con las especificaciones introducidas.')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end



  # =========================================================================================================================================================
  def get_balances_and_facturas(params, paginate_options)
    paginate_class               = Paginator.new(paginate_options)
    res                          = Response.new()
    cliente_en_turno             = self
    order_columns = CabeceraFactura.column_names.each_with_object({}) do |column, allowed|
      allowed[column] = "cabecera_facturas.#{column}"
    end
    order_by = ORDER_MANAGER.parse_safe(params[:order_by], order_columns, 'cabecera_facturas.id DESC')

    factura_a_buscar             = params[:factura_a_buscar]
    next_page                    = nil

    data       = {'balances' => { 'total_facturado' => 0, 'notas_credito' => 0, 'notas_debito' => 0, 'debiendo' => 0, 'abonado' => 0}, 'facturas' => [], 'page' => paginate_class.get_page}

    facturas_todas = CabeceraFactura
                   .where('cabecera_facturas.balance >= ? OR (cabecera_facturas.es_apertura_auxiliar = TRUE AND cabecera_facturas.balance > 0)', 1)
                   .where(pagada: false, tipo: %w[venta pre_venta], estado: true, cliente_id: cliente_en_turno.id)
                   .order(Arel.sql(order_by))
                   .includes(CabeceraFactura.models_includes + [:divisa]).to_a
    es_fx_o_ambigua = lambda do |factura|
      codigo_snapshot = factura.divisa_codigo_snapshot.to_s.upcase
      codigo_funcional = factura.divisa_funcional_codigo_snapshot.to_s.upcase
      tasa_no_funcional = factura.tasa_aplicada.present? && factura.tasa_aplicada.to_d != BigDecimal('1')
      snapshot_indica_fx = factura.configuracion_moneda_extranjera_id.present? || factura.fuente_tasa_fx.present? ||
        tasa_no_funcional || (codigo_snapshot.present? && codigo_funcional.present? && codigo_snapshot != codigo_funcional) ||
        (factura.divisa.nil? && codigo_snapshot.present?)
      next true if snapshot_indica_fx && (factura.divisa.nil? || factura.divisa.is_principal)
      next !factura.divisa.is_principal if factura.divisa

      snapshot_indica_fx
    end
    facturas_fx_legacy = facturas_todas.select(&es_fx_o_ambigua)
    facturas = facturas_todas.reject(&es_fx_o_ambigua)

    facturas.each do |factura|

      data['balances']['total_facturado'] += factura.total_factura
      data['balances']['debiendo']        += factura.balance

      facturas_aplicadas = factura.facturas_aplicadas.select { |factura_aplicada| factura_aplicada.nota.estado }

      tipos_nota_credito = [TiposNotasId.credito, TiposNotasId.credito_electronica]
      notas_credito      = facturas_aplicadas.select { | factura_aplicada | tipos_nota_credito.include?(factura_aplicada.nota.tipo_factura_id) }

      tipos_nota_debito  = [TiposNotasId.debito, TiposNotasId.debito_electronica]
      notas_debito       = facturas_aplicadas.select { | factura_aplicada | tipos_nota_debito.include?(factura_aplicada.nota.tipo_factura_id) }

      data['balances']['notas_credito']   += notas_credito.reduce(0) { | acu, item |  (item.total).abs + acu }
      data['balances']['notas_debito']    += notas_debito.reduce(0) { | acu, item |  (item.total).abs + acu }

      recibos                              = factura.detalle_recibos
      data['balances']['abonado']         += recibos.reduce(0) { | acu, item |  item.deposito + acu }

    end

    unless factura_a_buscar.nil?
      index_factura_a_buscar = facturas.index { |fact| "#{fact.id}" == "#{factura_a_buscar}" }
      unless index_factura_a_buscar.nil?
        next_page            = (index_factura_a_buscar / paginate_class.get_per_page.to_f).ceil
        next_page            = 1 if next_page == 0

        paginate_class.set_page(next_page)
        data['page']         = paginate_class.get_page
      end
    end

    paginate_class.paginate_data(facturas)

    data['facturas']         = paginate_class.data_paginated
    data['facturas']['data'] = serialize_parser(paginate_class.get_data, { all: true, movimientos_viaje: true })

    include_fx = params[:include_fx].to_s.casecmp('true').zero?
    unless facturas_fx_legacy.empty? && !include_fx
      begin
        fx = Contabilidad::MonedaExtranjera::CuentasCobrarDivisas.new.detalle_cliente(
          cliente_id: cliente_en_turno.id,
          as_of: params[:as_of].presence || Date.current.iso8601,
          divisa_id: params[:divisa_id],
          page: params[:page] || 1,
          per_page: params[:per_page] || paginate_class.get_per_page
        )
        data['bloqueos_fx'] = fx[:bloqueos_fx] || []
        ids_bloqueados = data['bloqueos_fx'].flat_map do |bloqueo|
          Array(bloqueo[:documentos]).map { |documento| documento[:id].to_i }
        end
        facturas_fx_legacy.each do |factura|
          documento_bloqueado = data['bloqueos_fx'].flat_map { |bloqueo| Array(bloqueo[:documentos]) }
            .find { |documento| documento[:id].to_i == factura.id }
          identidad_fx = {
            id: factura.id,
            numero_documento: factura.numero_comprobante.presence || factura.numero_factura.to_s,
            fecha_equivalente: factura.fecha_equivalente&.to_date&.iso8601,
            divisa_id: factura.divisa_id,
            divisa_codigo: factura.divisa_codigo_snapshot.presence || factura.divisa&.code.presence || factura.divisa&.simbolo.presence || factura.divisa&.nombre,
            divisa_nombre: factura.divisa&.nombre
          }
          if documento_bloqueado
            documento_bloqueado.merge!(identidad_fx)
            next
          end

          snapshot_completo = factura.tipo.to_s.casecmp('venta').zero? && factura.divisa.present? && !factura.divisa.is_principal &&
            factura.configuracion_moneda_extranjera_id.present? && factura.configuracion_moneda_extranjera_version.present? &&
            factura.divisa_codigo_snapshot.present? && factura.tasa_aplicada.to_d.positive? &&
            factura.tasa_fecha_aplicada&.to_date == factura.fecha_equivalente&.to_date &&
            factura.total_divisa_decimal.present? && factura.total_funcional_decimal.present?
          tiene_partida = PartidaCuentaCobrarDivisa.exists?(cabecera_factura_id: factura.id, evento: 'factura')
          next if snapshot_completo && tiene_partida && !ids_bloqueados.include?(factura.id)
          next if ids_bloqueados.include?(factura.id)

          data['bloqueos_fx'] << {
            codigo: 'factura_fx_sin_evidencia_historica',
            mensaje: 'Factura extranjera excluida de los totales legacy porque no conserva snapshot y partida CxC verificables.',
            documentos: [identidad_fx]
          }
        end
        data.merge!(fx.slice(:as_of, :moneda_funcional)) if include_fx
        data.merge!(fx.slice(:saldos_por_divisa, :facturas_fx)) if include_fx
      rescue Contabilidad::MonedaExtranjera::CuentasCobrarDivisas::Error => error
        data['bloqueos_fx'] = [{ codigo: 'consulta_fx_invalida', mensaje: error.message, documentos: [] }]
        data['as_of'] = params[:as_of]
        data['saldos_por_divisa'] = []
        data['facturas_fx'] = { data: [], page: 1, per_page: paginate_class.get_per_page, total_registros: 0, total_paginas: 1 }
      end
    end

    res.set_data(data)
    return res

  end
  # =========================================================================================================================================================

  def self.calculate_balance_cliente(id, totalFactura, operacion, ignoreMontoMayor=false)

    res = Response.new

    cliente = Cliente.find_by(id: id)
    unless cliente
      res.add_msg('No se encontró el cliente para ajustar el balance.')
      res.set_status(HTTP_STATUS_CODE[:conflict])
      return res
    end

    cliente.with_lock do
      balance = cliente.balance || 0
      if monto_mayor_al_balance?(operacion, totalFactura, balance, ignoreMontoMayor)
        res.add_msg('El monto ingresado es mayor al balance del cliente')
        res.set_status(HTTP_STATUS_CODE[:conflict])
      else
        cliente.balance = nuevo_balance_cliente(balance, totalFactura, operacion)
        unless cliente.save
          res.add_msgs(cliente.errors.to_a)
          res.set_status(HTTP_STATUS_CODE[:conflict])
        end
    end
    end

    return res
  end

  def self.monto_mayor_al_balance?(operacion, totalFactura, balance, ignoreMontoMayor)
    return false unless operacion == '-' && !ignoreMontoMayor

    monto = BigDecimal(totalFactura.to_s.presence || '0') rescue BigDecimal('0')
    monto > BigDecimal((balance || 0).to_s)
  end

  def self.nuevo_balance_cliente(balance, totalFactura, operacion)
    actual = BigDecimal(balance.to_s)
    monto  = BigDecimal(totalFactura.to_s.presence || '0')
    nuevo  = operacion == '-' ? actual - monto : actual + monto
    nuevo.truncate(2).to_f
  end

  private
end
