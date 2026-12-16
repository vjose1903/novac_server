class PeriodoFiscal < ApplicationRecord
  class PeriodoCerradoError < StandardError; end

  belongs_to :usuario_cerrador, class_name: 'User', optional: true
  has_one    :detalle_periodo_fiscal
  has_one    :cierre_cuenta
  has_one    :cierre_anual_vigente,
    -> { where(accion: 'close_year', estado: 'cerrado').order(generacion: :desc) },
    class_name: 'CierreAnual'
  has_many   :cierres_anuales, class_name: 'CierreAnual', dependent: :restrict_with_error
  has_many   :transiciones_mensuales_periodos_fiscales, class_name: 'TransicionMensualPeriodoFiscal'

  validates :fecha_inicio, presence: { :message => "Debe de especificar una fecha de inicio para el periodo fiscal." }
  validates :fecha_cierre, presence: { :message => "Debe de especificar una fecha de cierre para el periodo fiscal." }

  before_destroy :proteger_historial_fiscal
  before_update :proteger_desactivacion_fiscal

  # El estado mensual actual representa enero a diciembre de un mismo año.
  def rango_anual_calendario?
    fecha_inicio.present? && fecha_cierre.present? &&
      fecha_inicio == fecha_inicio.beginning_of_year && fecha_cierre == fecha_inicio.end_of_year
  end

  private def proteger_historial_fiscal
    errors.add(:base, 'Los períodos fiscales no se eliminan; use las transiciones fiscales.')
    throw :abort
  end

  private def proteger_desactivacion_fiscal
    return unless will_save_change_to_estado? && estado != true

    errors.add(:base, 'Los períodos fiscales no se desactivan; use las transiciones fiscales.')
    throw :abort
  end

  # ============================================================================================================================================

  def self.models_includes
    includes = [ :detalle_periodo_fiscal, :usuario_cerrador, { cierre_anual_vigente: :reversiones } ]
    return includes
  end

  # Debe invocarse dentro de una transacción. Bloquea el periodo y su detalle
  # para que apertura/cierre mensual no corra entre la validación y el asiento.
  def self.with_open_period_for!(fecha)
    unless connection.transaction_open?
      raise PeriodoCerradoError, 'La validación del período fiscal requiere una transacción activa.'
    end

    fecha = Date.parse(fecha.to_s)
    periodos = where(estado: true, is_open: true)
      .where('fecha_inicio <= ? AND fecha_cierre >= ?', fecha, fecha)
      .order(:id)
      .lock('FOR UPDATE')
      .to_a

    raise PeriodoCerradoError, 'No hay un período fiscal abierto para la fecha del asiento.' if periodos.empty?
    raise PeriodoCerradoError, 'Hay más de un período fiscal abierto para la fecha del asiento.' if periodos.length > 1

    periodo = periodos.first
    detalle = DetallePeriodoFiscal.where(periodo_fiscal_id: periodo.id).lock('FOR UPDATE').first
    mes = Mes::Label.byNumber(fecha.month)
    unless periodo.fecha_inicio.year == fecha.year && detalle && detalle[mes] == true
      raise PeriodoCerradoError, "El mes #{mes} está cerrado para la fecha del asiento."
    end

    periodo
  rescue ArgumentError, TypeError, Date::Error
    raise PeriodoCerradoError, 'La fecha del asiento no tiene un formato válido.'
  end

  # ============================================================================================================================================

  def self.create_periodo_fiscal(params, is_save=false)
    res                                = Response.new
    PeriodoFiscal.transaction do
      Contabilidad::AdvisoryLock.acquire!('periodo-fiscal-transicion-mensual')
      if params[:id].present?
        res.add_msg('La creación de un período no admite un identificador existente.')
        res.set_status(HTTP_STATUS_CODE[:conflict])
        next
      end

      periodo_fiscal                   = PeriodoFiscal.new

      periodo_fiscal.fecha_inicio      = params[:fecha_inicio]
      periodo_fiscal.fecha_cierre      = params[:fecha_cierre]

      periodo_fiscal.valid?

      if periodo_fiscal.errors.empty?
        unless periodo_fiscal.rango_anual_calendario?
          periodo_fiscal.errors.add(:base, 'El período debe cubrir enero a diciembre del mismo año.')
        end
        if periodo_fiscal.errors.empty? && PeriodoFiscal.where('fecha_inicio <= ? AND fecha_cierre >= ?',
          periodo_fiscal.fecha_cierre, periodo_fiscal.fecha_inicio).exists?
          periodo_fiscal.errors.add(:base, 'Ya existe un período fiscal que cruza ese rango.')
        end
      end

      if periodo_fiscal.errors.empty?

        res = periodo_fiscal.add_detalle(params)

        if res.status_valid && periodo_fiscal.save!
          res.set_data(periodo_fiscal)

          res.add_msg('Periodo Fiscal creado correctamente.')
        end
      end

      unless periodo_fiscal.errors.empty?
        res.add_msgs(periodo_fiscal.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback if !periodo_fiscal.errors.empty? || !res.status_valid
    end

    return res
  end

  # ============================================================================================================================================

  def add_detalle(params)
    detalle                                                     = {}

    Mes.labels.keys.each do | month_number |
      current_month_number                                      = month_number.to_s.gsub("_", "").strip
      detalle[:"#{Mes::Label.byNumber(current_month_number)}"]  = nil
    end

    resultado = DetallePeriodoFiscal.create_update_detalle(detalle, self, false)

    self.detalle_periodo_fiscal = resultado.get_data

    return resultado
  end

  # ============================================================================================================================================

  def self.open_new_periodo
    res = Response.new
    PeriodoFiscal.transaction do
      Contabilidad::AdvisoryLock.acquire!('periodo-fiscal-transicion-mensual')
      periodos = PeriodoFiscal.order(:id).lock.to_a
      last_periodo_fiscal = periodos.max_by { |periodo| [periodo.fecha_cierre || Date.new(1, 1, 1), periodo.id] }
      new_periodo_fiscal = PeriodoFiscal.new

      if last_periodo_fiscal
        unless last_periodo_fiscal.rango_anual_calendario?
          res.add_msg('El último período debe cubrir enero a diciembre antes de crear el siguiente.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          next
        end
        detalle = last_periodo_fiscal.detalle_periodo_fiscal
        unless detalle
          res.add_msg('El último período no tiene detalle mensual. Corrija su configuración antes de continuar.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          next
        end
        estados = Contabilidad::TransicionMensualPeriodoFiscal::MESES.map { |mes| detalle[mes] }
        if last_periodo_fiscal.estado == true && last_periodo_fiscal.is_open == false && estados.all?(&:nil?)
          # Un reintento devuelve el período preparado, sin crear un año adicional.
          res.set_data(serialize_parser(last_periodo_fiscal, { all: true }))
          res.add_msg('El siguiente período fiscal ya está preparado.')
          next
        end
        if last_periodo_fiscal.is_open != true && !estados.all?(false)
          res.add_msg('El último período tiene un estado mensual inconsistente. Revíselo antes de crear el siguiente.')
          res.set_status(HTTP_STATUS_CODE[:conflict])
          next
        end
        new_periodo_fiscal.fecha_inicio = last_periodo_fiscal.fecha_cierre.next_day
        new_periodo_fiscal.fecha_cierre = new_periodo_fiscal.fecha_inicio.end_of_year
      else
        new_periodo_fiscal.fecha_inicio = Date.current.beginning_of_year
        new_periodo_fiscal.fecha_cierre = Date.current.end_of_year
      end

      res = new_periodo_fiscal.add_detalle({})

      if res.status_valid && new_periodo_fiscal.errors.empty? && new_periodo_fiscal.save!
        # Preparar el ejercicio no determina tipos de cambio históricos.
        res.set_data(serialize_parser(new_periodo_fiscal, { all: true }))
        res.add_msg("Periodo Fiscal: #{formatearFecha(new_periodo_fiscal.fecha_inicio.to_s, TipoFecha.sin_hora)} - #{formatearFecha(new_periodo_fiscal.fecha_cierre.to_s, TipoFecha.sin_hora)} preparado correctamente.")
      else
        res.add_msgs(new_periodo_fiscal.errors.to_a)
        res.set_status(HTTP_STATUS_CODE[:conflict])
      end

      transaction_rollback if !new_periodo_fiscal.errors.empty? || !res.status_valid
    end

    return res
  end

  # ============================================================================================================================================

  def self.get_open_period
    return PeriodoFiscal.find_by({ estado: true, is_open: true })
  end

  # ============================================================================================================================================

  def self.is_open_month(fecha)
    fecha_equivalente         = Date.parse(fecha)
    current_periodo_fiscal    = PeriodoFiscal.get_open_period
    puts "current_periodo_fiscal ".red + " #{current_periodo_fiscal.to_json}"
    if current_periodo_fiscal&.detalle_periodo_fiscal && current_periodo_fiscal.fecha_inicio
      monthToEvaluate           = current_periodo_fiscal.detalle_periodo_fiscal[:"#{Mes::Label.byNumber(fecha_equivalente.month)}"]
      is_open = ( fecha_equivalente.year == current_periodo_fiscal.fecha_inicio.year ) && (monthToEvaluate != nil && monthToEvaluate == true)
    else
      return false
    end

  end

  # =========================================================================================================================================================

  def get_first_null_month
    return nil unless detalle_periodo_fiscal

    actual_open_month = nil

    self.detalle_periodo_fiscal.as_json.each do | key, value |
      actual_open_month = key if value.nil?
      break if value.nil?
    end

    return actual_open_month
  end

  # =========================================================================================================================================================

  def get_actual_open_month
    return nil unless detalle_periodo_fiscal

    actual_open_month = nil

    self.detalle_periodo_fiscal.as_json.each do | key, value |
      actual_open_month = key if "#{value}" == "true"
    end

    return actual_open_month
  end


  # =========================================================================================================================================================

  def self.filtrar(filter_target, params)
    res = Response.new(params)
    begin
      fecha_filtro = Date.parse(filter_target.to_s)
    rescue ArgumentError, TypeError
      res.set_status(HTTP_STATUS_CODE[:bad_request])
      res.add_msg('La fecha de filtro no tiene un formato válido.')
      return res
    end

    periodos_fiscales = PeriodoFiscal
    .where('(periodos_fiscales.fecha_inicio BETWEEN ? AND ? OR periodos_fiscales.fecha_cierre BETWEEN ? AND ?) AND periodos_fiscales.estado = ?', fecha_filtro.beginning_of_day, fecha_filtro.end_of_day, fecha_filtro.beginning_of_day, fecha_filtro.end_of_day, true)
    .order('periodos_fiscales.id ASC')
    .includes(PeriodoFiscal.models_includes)

    if periodos_fiscales.exists?
      res.set_data(periodos_fiscales, { all: true }, PeriodoFiscal.models_includes)
    else
      res.set_data([])
      cantidad_registros = PeriodoFiscal.where({estado: true}).count
      res.add_msg(cantidad_registros == 0 ? 'No existen periodos fiscales registrados.' : 'No existen periodos fiscales con las especificaciones introducidas.')
      res.set_empty_collection_status(cantidad_registros)
    end

    return res
  end

  # =========================================================================================================================================================

  def get_next_prev_actual_month(params, type)
    return nil unless detalle_periodo_fiscal

    especificMonthObj            = nil
    actual_open_month            = self.get_actual_open_month
    actual_open_month_number     = Mes::Number.byLabel(actual_open_month)
    months_labels_array          = Mes::NUMBERS.keys

    first_null_month             = self.get_first_null_month

    only_months                  = self.detalle_periodo_fiscal.as_json.slice(*months_labels_array)
    are_all_month_equal          = only_months.values.uniq.length == 1 && only_months.values.uniq.first == params[:uniq_check_target]
    some_month_open              = only_months.values.select { | month | month == true }
    all_month_same               = only_months.values.uniq.length == 1

    if ( type == 'next' && some_month_open.empty? && !all_month_same ) || ( type != 'next' && !actual_open_month.nil? && ( actual_open_month_number >= params[:init_index] && actual_open_month_number <= params[:last_index] ) ) || ( params[:check_actual_null] && actual_open_month.nil? && are_all_month_equal ) || ( type != 'actual' && actual_open_month.nil? && !all_month_same )

      if params[:check_actual_null] && actual_open_month.nil? && are_all_month_equal
        actual_open_month_number = params[:uniq_check_index]
      end

      if !first_null_month.nil? && actual_open_month.nil? && !are_all_month_equal && ( type == 'next' || type == 'prev' )

        actual_open_month_number = ( Mes::Number.byLabel(first_null_month))
        actual_open_month_number -= 1 if type == 'next'
      end

      especificMonthObj          = { label: Mes::Label.byNumber( eval("#{actual_open_month_number} #{params[:operador]} #{params[:value_to_eval]}") ), number: ( eval("#{actual_open_month_number} #{params[:operador]} #{params[:value_to_eval]}") ) }
    end

    return especificMonthObj

  end
  # =========================================================================================================================================================

  def prev_month_open
    params = { :uniq_check_target =>  false, :init_index => 2, :last_index =>  12, :check_actual_null =>  true, :uniq_check_index =>  13, :operador =>  "-", :value_to_eval => 1 }
    return self.get_next_prev_actual_month(params, 'prev')
  end

  def actual_month_open
    params = { :uniq_check_target =>  false, :init_index => 1, :last_index =>  12, :check_actual_null =>  false, :uniq_check_index =>  0, :operador =>  "+", :value_to_eval => 0 }
    return self.get_next_prev_actual_month(params, 'actual')
  end

  def next_month_open
    params = { :uniq_check_target =>  nil, :init_index => 1, :last_index =>  11, :check_actual_null =>  true, :uniq_check_index =>  0, :operador =>  "+", :value_to_eval => 1 }
    return self.get_next_prev_actual_month(params, 'next')
  end

end


