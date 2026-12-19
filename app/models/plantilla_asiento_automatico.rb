class PlantillaAsientoAutomatico < ApplicationRecord
  self.table_name = 'plantillas_asientos_automaticos'

  has_many :lineas_plantillas_asientos_automaticos,
    -> { order(:orden) }, class_name: 'LineaPlantillaAsientoAutomatico',
    dependent: :destroy, inverse_of: :plantilla_asiento_automatico

  validates :key, :nombre, :version, :vigente_desde, presence: true
  validates :key, uniqueness: { scope: :version }
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validate :vigencia_valida
  validate :vigencia_no_solapada
  validate :no_activar_incompleta
  validate :version_activa_inmutable, on: :update
  before_destroy :proteger_version_publicada
  before_save :registrar_publicacion

  scope :activas, -> { where(estado: true) }

  def self.vigente(key, fecha)
    fecha = fecha.to_date
    activas.where(key: key)
      .where('vigente_desde <= ?', fecha)
      .where('vigente_hasta IS NULL OR vigente_hasta >= ?', fecha)
      .order(version: :desc)
  end

  # Reglas incompletas pueden guardarse en borrador, pero el motor nunca las procesa.
  def errores_de_completitud
    errores = []
    lineas = lineas_plantillas_asientos_automaticos.to_a
    errores << 'La plantilla debe tener al menos una línea.' if lineas.empty?
    errores << 'La plantilla debe incluir al menos una línea débito y una crédito.' unless
      lineas.any? { |linea| linea.lado == 'debito' } && lineas.any? { |linea| linea.lado == 'credito' }
    lineas.each do |linea|
      linea.valid?(:publicacion)
      errores.concat(linea.errors.full_messages.map { |msg| "Línea #{linea.orden}: #{msg}" })
    end
    roles = lineas.map(&:rol_contable_semantico).compact
    roles_duplicados = contar_roles(roles).select { |_rol, cantidad| cantidad > 1 }.keys
    roles_duplicados.each { |rol| errores << "El rol contable #{rol} aparece en más de una línea de la plantilla." }
    if %w[recepcion_compra factura_compra_desde_recepcion].include?(key)
      esperados = key == 'recepcion_compra' ? %w[inventario mercancia_recibida_no_facturada] : %w[mercancia_recibida_no_facturada cuenta_por_pagar]
      errores << 'Configure exactamente los dos roles requeridos para la recepción de compra.' unless
        lineas.size == 2 && roles.sort == esperados.sort && lineas.all? { |l| l.error_rol_contable_semantico.nil? }
      if key == 'recepcion_compra'
        cuenta = lineas.find { |l| l.rol_contable_semantico == 'mercancia_recibida_no_facturada' }&.cuenta_contable
        control = cuenta&.cuenta_control
        errores << 'Seleccione una auxiliar activa de pasivo para mercancía recibida no facturada.' unless
          cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
            cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 2 && control&.estado? && control.is_control &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id
      end
    end
    if key == 'descuento_cobro_cliente'
      reglas = LineaPlantillaAsientoAutomatico::REGLAS_DESCUENTO_COBRO
      errores << 'Configure un débito de descuento financiero y un crédito a CxC histórica.' unless
        lineas.size == 2 && roles.sort == reglas.keys.sort && lineas.all? do |linea|
          linea.ambito == 'documento' && linea.importe_key == 'monto_descuento_cobro' && !linea.omitir_si_cero &&
            reglas[linea.rol_contable_semantico] == [linea.lado, linea.selector_tipo]
        end
      cuenta = lineas.find { |l| l.rol_contable_semantico == 'descuento_financiero' }&.cuenta_contable
      control = cuenta&.cuenta_control
      errores << 'Seleccione una cuenta nominal de débito activa de ingresos o gastos para el descuento.' unless
        cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'N' && cuenta.origen == 'D' && cuenta.grupo_cuenta&.estado? &&
          [4, 6].include?(cuenta.grupo_cuenta.grupo.to_i) && control&.estado? && control.is_control &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
    end
    if LineaPlantillaAsientoAutomatico::REGLAS_RETENCION.key?(key)
      reglas = LineaPlantillaAsientoAutomatico::REGLAS_RETENCION.fetch(key)
      errores << 'La retención requiere sus dos cuentas históricas con el sentido indicado.' unless lineas.size == 2 &&
        roles.sort == reglas.keys.sort && lineas.all? do |linea|
          linea.ambito == 'documento' && linea.selector_tipo == 'cuenta_origen' && linea.importe_key == 'monto_retencion' &&
            !linea.omitir_si_cero && reglas[linea.rol_contable_semantico] == linea.lado
        end
    end
    if LineaPlantillaAsientoAutomatico::EVENTOS_ANTICIPO.include?(key)
      reglas = LineaPlantillaAsientoAutomatico::REGLAS_ANTICIPO.fetch(key)
      errores << 'Configure exactamente las dos líneas del evento de anticipo.' unless lineas.size == 2 && roles.sort == reglas.keys.sort
      if %w[anticipo_cliente anticipo_suplidor].include?(key)
        lineas.each do |linea|
          cuenta = linea.cuenta_contable
          control = cuenta&.cuenta_control
          grupo = linea.rol_contable_semantico == 'anticipo_cliente' ? 2 : 1
          origen = grupo == 2 ? 'C' : 'D'
          valida = cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == origen &&
            cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == grupo && control&.estado? && control.is_control &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([cuenta.id])
          errores << 'Seleccione auxiliares reales activos del grupo correspondiente, sin vínculo bancario.' unless valida
        end
        errores << 'El efectivo y el anticipo deben usar cuentas diferentes.' if lineas.map(&:cuenta_contable_id).compact.uniq.size != 2
      end
    end
    if key == 'cuadre_caja_diferencia'
      requeridos = %w[caja_sobrante contrapartida_sobrante contrapartida_faltante caja_faltante]
      por_rol = lineas.group_by(&:rol_contable_semantico)
      estructura = lineas.length == 4 && requeridos.all? do |rol|
        linea = por_rol[rol]&.first
        linea && linea.selector_tipo == 'cuenta_fija' && linea.omitir_si_cero == true
      end
      errores << 'Configure los cuatro roles de caja, sobrante y faltante con cuentas auxiliares fijas y omisión de ceros.' unless estructura
      if estructura
        caja_debito = por_rol['caja_sobrante'].first.cuenta_contable
        caja_credito = por_rol['caja_faltante'].first.cuenta_contable
        caja_valida = caja_debito&.estado? && caja_debito.is_control == false && caja_debito.tipo == 'R' &&
          caja_debito.origen == 'D' && caja_debito.grupo_cuenta&.grupo.to_i == 1 &&
          caja_debito.cuenta_control&.estado? && caja_debito.cuenta_control.is_control == true && caja_credito&.id == caja_debito.id
        errores << 'El sobrante y faltante deben usar la misma cuenta auxiliar activa de activo para el efectivo.' unless caja_valida
        contrapartidas = %w[contrapartida_sobrante contrapartida_faltante].map { |rol| por_rol[rol].first.cuenta_contable }
        nominales = contrapartidas.all? do |cuenta|
          cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'N' && cuenta.cuenta_control&.estado? && cuenta.cuenta_control.is_control == true
        end
        errores << 'Seleccione contrapartidas nominales activas y distintas para el sobrante y el faltante.' unless
          nominales && contrapartidas.map(&:id).uniq.length == 2
      end
    end
    # Solo las líneas mapeadas a una forma de pago participan en unicidad y
    # restricciones de métodos. Los roles de banco dinámico FX son líneas pago,
    # pero no son mapeos de MetodoDePago.
    metodos_pago = lineas.select do |linea|
      linea.ambito == 'pago' && linea.selector_tipo == 'cuenta_forma_pago'
    end.map(&:selector_key)
    if metodos_pago.uniq.length != metodos_pago.length
      errores << 'Cada forma de pago solo puede tener un mapeo de cuenta dentro de la plantilla.'
    end
    if %w[factura_venta_contado factura_compra_contado].include?(key) && metodos_pago.empty?
      errores << 'La plantilla de contado debe configurar al menos una forma de pago.'
    elsif key == 'factura_venta_credito' && metodos_pago.any?
      errores << 'La plantilla de venta a crédito no puede incluir líneas de formas de pago.'
    elsif !%w[factura_venta_contado factura_compra_contado recibo_ingreso factura_venta_credito pago_suplidor_cheque].include?(key) && metodos_pago.any?
      errores << 'Las líneas por forma de pago solo aplican a ventas de contado y recibos de ingreso.'
    end
    if key == 'factura_venta_credito'
      cuentas_por_cobrar = lineas.select do |linea|
        linea.ambito == 'documento' && linea.lado == 'debito' && linea.importe_key == 'total' &&
          linea.selector_tipo == 'entidad_configurada' && linea.selector_entidad == 'cliente' && linea.selector_key == 'cobrar'
      end
      errores << 'La plantilla de venta a crédito debe tener exactamente una línea de débito total configurada como CxC de cliente.' unless cuentas_por_cobrar.one?
    end
    if key == 'recibo_ingreso'
      aplicaciones = lineas.select { |linea| linea.ambito == 'aplicacion' }
      pagos_recibo = lineas.select { |linea| linea.ambito == 'pago' }
      depositos = aplicaciones.select { |linea| linea.importe_key == 'deposito' }
      moras = aplicaciones.select { |linea| linea.importe_key == 'mora' }
      errores << 'La plantilla de recibo debe incluir aplicaciones y formas de pago.' if aplicaciones.empty? || pagos_recibo.empty?
      errores << 'La plantilla de recibo debe tener exactamente una línea para liquidar la CxC histórica de la factura.' unless
        depositos.one? && depositos.first.selector_tipo == 'cuenta_origen' && depositos.first.selector_key == 'cuenta_por_cobrar'
      errores << 'La plantilla de recibo debe tener exactamente una línea de mora en una cuenta fija.' unless
        moras.one? && moras.first.selector_tipo == 'cuenta_fija' && moras.first.omitir_si_cero == true
      roles_fx = %w[cuenta_por_cobrar_fx banco_recibo_fx ganancia_realizada perdida_realizada]
      lineas_fx = lineas.select { |linea| roles_fx.include?(linea.rol_contable_semantico) }
      errores << 'La plantilla de recibo solo admite líneas por aplicación/pago y líneas documento de ganancia/pérdida FX explícitas.' if
        lineas.any? do |linea|
          next false if %w[aplicacion pago].include?(linea.ambito)

          %w[ganancia_realizada perdida_realizada].exclude?(linea.rol_contable_semantico) ||
            linea.ambito != 'documento' || linea.selector_tipo != 'cuenta_politica_fx'
        end
      if lineas_fx.any?
        por_rol = lineas_fx.group_by(&:rol_contable_semantico)
        errores << 'La plantilla FX de recibos requiere exactamente una línea de cada rol: CxC histórica, banco, ganancia y pérdida.' unless
          roles_fx.all? { |rol| por_rol[rol]&.one? } && por_rol.keys.sort == roles_fx.sort
        linea_cxc_fx = por_rol['cuenta_por_cobrar_fx']&.first
        linea_banco_fx = por_rol['banco_recibo_fx']&.first
        linea_ganancia = por_rol['ganancia_realizada']&.first
        linea_perdida = por_rol['perdida_realizada']&.first
        errores << 'La plantilla FX de recibos debe acreditar el valor en libros de CxC desde el origen histórico.' if
          linea_cxc_fx && (linea_cxc_fx.ambito != 'aplicacion' || linea_cxc_fx.lado != 'credito' || linea_cxc_fx.importe_key != 'valor_funcional_cxc_liberado' || linea_cxc_fx.omitir_si_cero != true)
        errores << 'La plantilla FX de recibos debe debitar el importe funcional recibido en el banco del tender.' if
          linea_banco_fx && (linea_banco_fx.ambito != 'pago' || linea_banco_fx.lado != 'debito' || linea_banco_fx.importe_key != 'valor_funcional_recibido' || linea_banco_fx.omitir_si_cero != true)
        errores << 'La ganancia/pérdida realizada debe usar las cuentas nominales de la política FX y omitirse cuando no aplique.' if
          [linea_ganancia, linea_perdida].compact.any? do |linea|
            linea.ambito != 'documento' || linea.selector_tipo != 'cuenta_politica_fx' ||
              linea.importe_key != 'ganancia_perdida_realizada' || linea.omitir_si_cero != true
          end
      end
    end
    if key == 'liquidacion_tarjeta'
      requeridos = %w[banco_liquidacion_tarjeta comision_liquidacion_tarjeta cuenta_tarjeta_origen]
      errores << 'La liquidación requiere banco, comisión y cuenta histórica de tarjeta.' unless lineas.length == 3 && roles.sort == requeridos.sort
      comision = lineas.find { |l| l.rol_contable_semantico == 'comision_liquidacion_tarjeta' }&.cuenta_contable
      control = comision&.cuenta_control
      valida = comision&.estado? && comision.is_control == false && comision.tipo == 'N' && comision.origen == 'D' &&
        comision.grupo_cuenta&.grupo.to_i == 6 && control&.estado? && control.is_control && control.grupo_cuenta_id == comision.grupo_cuenta_id
      errores << 'Seleccione un auxiliar nominal activo de gasto del grupo 6 para la comisión.' unless valida
    end
    if key == 'pago_suplidor_local_mixto'
      roles_requeridos = %w[cuenta_por_pagar pago_mixto_efectivo pago_mixto_banco]
      errores << 'El pago mixto requiere una CxP histórica, efectivo fijo y banco seleccionado.' unless
        lineas.length == 3 && roles.sort == roles_requeridos.sort
      efectivo = lineas.find { |l| l.rol_contable_semantico == 'pago_mixto_efectivo' }&.cuenta_contable
      control = efectivo&.cuenta_control
      valida = efectivo&.estado? && efectivo.is_control == false && efectivo.tipo == 'R' && efectivo.origen == 'D' &&
        efectivo.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control &&
        control.grupo_cuenta_id == efectivo.grupo_cuenta_id && !CuentaContable.vinculo_bancario_existente?([efectivo.id])
      errores << 'Seleccione un auxiliar de efectivo activo del grupo 1, distinto de una cuenta bancaria.' unless valida
    end
    if key == 'pago_suplidor_cheque'
      cxp = lineas.select { |linea| linea.rol_contable_semantico == 'cuenta_por_pagar' }
      contrapartidas = lineas.select { |linea| linea.rol_contable_semantico == 'pago_suplidor_cheque' }
      contrapartida = contrapartidas.first
      estructura_valida = lineas.length == 2 && cxp.one? && contrapartidas.one? &&
        cxp.first.ambito == 'aplicacion' && cxp.first.lado == 'debito' && cxp.first.importe_key == 'deposito' &&
        cxp.first.selector_tipo == 'cuenta_origen' && cxp.first.selector_key == 'cuenta_por_pagar' &&
        cxp.first.omitir_si_cero == true && contrapartida.ambito == 'pago' && contrapartida.lado == 'credito' &&
        contrapartida.importe_key == 'monto_pago' && contrapartida.omitir_si_cero == false &&
        ((contrapartida.selector_tipo == 'cuenta_bancaria' && contrapartida.selector_key == 'banco_cheque' && contrapartida.cuenta_contable_id.nil?) ||
          (contrapartida.selector_tipo == 'cuenta_fija' && contrapartida.cuenta_contable_id.present?))
      errores << 'El pago con cheque requiere exactamente una aplicación que debite CxP histórica y una contrapartida explícita (banco seleccionado o auxiliar fija de cheques pendientes).' unless estructura_valida
      if contrapartida&.selector_tipo == 'cuenta_fija'
        cuenta = contrapartida.cuenta_contable
        control = cuenta&.cuenta_control
        elegible = cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
          cuenta.grupo_cuenta&.grupo.to_i == 2 && control&.estado? && control.is_control == true &&
          control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
          !CuentaBancaria.where(cuenta_contable_id: cuenta.id).or(CuentaBancaria.where(cuenta_contable_prima_id: cuenta.id)).exists?
        errores << 'La contrapartida fija debe ser un auxiliar de pasivo activo del grupo 2, no vinculado a banco.' unless elegible
      end
    end
    if key == 'pago_suplidor_fx'
      cxp = lineas.select { |linea| linea.rol_contable_semantico == 'cuenta_por_pagar_fx' }
      bancos = lineas.select { |linea| linea.rol_contable_semantico == 'banco_pago_suplidor_fx' }
      ganancias = lineas.select { |linea| linea.rol_contable_semantico == 'ganancia_realizada' }
      perdidas = lineas.select { |linea| linea.rol_contable_semantico == 'perdida_realizada' }
      errores << 'La plantilla de pago FX debe tener exactamente un débito de CxP histórica y un crédito al banco FX.' unless
        cxp.one? && bancos.one? &&
        cxp.first.ambito == 'aplicacion' && cxp.first.lado == 'debito' &&
        cxp.first.importe_key == 'valor_funcional_cxp_liberado' && cxp.first.selector_tipo == 'cuenta_origen' &&
        cxp.first.selector_key == 'cuenta_por_pagar_fx' && cxp.first.omitir_si_cero == true &&
        bancos.first.ambito == 'pago' && bancos.first.lado == 'credito' &&
        bancos.first.importe_key == 'valor_funcional_pagado' && bancos.first.selector_tipo == 'cuenta_bancaria' &&
        bancos.first.selector_key == 'banco_pago_suplidor_fx' && bancos.first.omitir_si_cero == false
      errores << 'La plantilla de pago FX debe incluir exactamente una línea de ganancia realizada y una de pérdida realizada.' unless
        ganancias.one? && perdidas.one?
      lineas_fx = ganancias + perdidas
      errores << 'La ganancia/pérdida FX debe usar la cuenta de política y omitirse cuando no corresponda.' if
        lineas_fx.any? do |linea|
          linea.ambito != 'documento' || linea.importe_key != 'ganancia_perdida_realizada' ||
            linea.selector_tipo != 'cuenta_politica_fx' || linea.omitir_si_cero != true
        end
      errores << 'La plantilla de pago FX solo admite CxP histórica, banco FX y las líneas opcionales de diferencia realizada.' if
        lineas.any? do |linea|
          !%w[cuenta_por_pagar_fx banco_pago_suplidor_fx ganancia_realizada perdida_realizada].include?(linea.rol_contable_semantico)
        end
    end
    if key == 'liquidacion_suplidor_cheque'
      transito = lineas.select { |linea| linea.rol_contable_semantico == 'cheque_pendiente_liquidacion' }
      banco = lineas.select { |linea| linea.rol_contable_semantico == 'banco_cheque_liquidacion' }
      estructura_valida = lineas.length == 2 && transito.one? && banco.one? &&
        transito.first.ambito == 'documento' && transito.first.lado == 'debito' &&
        transito.first.importe_key == 'total' && transito.first.selector_tipo == 'cuenta_origen' &&
        transito.first.selector_key == 'cheque_pendiente_liquidacion' && transito.first.omitir_si_cero == false &&
        banco.first.ambito == 'documento' && banco.first.lado == 'credito' && banco.first.importe_key == 'total' &&
        banco.first.selector_tipo == 'cuenta_bancaria' && banco.first.selector_key == 'banco_cheque_liquidacion' &&
        banco.first.omitir_si_cero == false
      errores << 'La liquidación de cheque debe contener exactamente un débito a la cuenta transitoria histórica y un crédito al banco del cheque, ambos obligatorios por el total.' unless estructura_valida
    end
    if key == 'revaluacion_bancaria_fx'
      por_rol = lineas.group_by(&:rol_contable_semantico)
      roles = %w[banco_ganancia_revaluacion_fx ganancia_no_realizada_fx perdida_no_realizada_fx banco_perdida_revaluacion_fx]
      errores << 'La revaluación bancaria FX requiere exactamente cuatro roles únicos de banco, ganancia y pérdida no realizada.' unless
        lineas.length == 4 && roles.all? { |rol| por_rol[rol]&.one? } && por_rol.keys.sort == roles.sort
      errores << 'La plantilla de revaluación bancaria FX solo admite documento, omitir si cero y fuentes separadas para ganancia o pérdida.' if
        lineas.any? do |linea|
          linea.ambito != 'documento' || linea.omitir_si_cero != true ||
            !%w[ganancia_revaluacion_fx perdida_revaluacion_fx].include?(linea.importe_key)
        end
      lados = {
        'banco_ganancia_revaluacion_fx' => ['debito', 'ganancia_revaluacion_fx'],
        'ganancia_no_realizada_fx' => ['credito', 'ganancia_revaluacion_fx'],
        'perdida_no_realizada_fx' => ['debito', 'perdida_revaluacion_fx'],
        'banco_perdida_revaluacion_fx' => ['credito', 'perdida_revaluacion_fx']
      }
      errores << 'Los roles de revaluación FX deben usar el lado y fuente de importe correspondientes.' if
        lineas.any? { |linea| lados[linea.rol_contable_semantico] != [linea.lado, linea.importe_key] }
    end
    if key == 'nota_debito_venta'
      lados = { 'ingreso_ventas' => 'credito', 'descuento_ventas' => 'debito',
        'itbis_ventas' => 'credito', 'cuenta_por_cobrar' => 'debito' }
      roles = lineas.map(&:selector_key)
      errores << 'La nota de débito requiere ingreso y CxC históricos, sin repetir roles.' unless
        %w[ingreso_ventas cuenta_por_cobrar].all? { |rol| roles.include?(rol) } && roles.uniq.size == roles.size
      errores << 'Configure el lado, importe y cuenta histórica de cada rol de la nota de débito.' if lineas.any? do |linea|
        opcional = %w[descuento_ventas itbis_ventas].include?(linea.selector_key)
        linea.ambito != 'detalle' || linea.selector_tipo != 'cuenta_origen' || linea.importe_key != 'valor_funcional' ||
          lados[linea.selector_key] != linea.lado || linea.omitir_si_cero != opcional
      end
    end
    if key == 'nota_credito_venta'
      roles_permitidos = %w[ingreso_ventas descuento_ventas itbis_ventas cuenta_por_cobrar costo_ventas inventario]
      roles_configurados = lineas.map(&:selector_key)
      errores << 'La plantilla de nota de crédito debe incluir ingreso_ventas y cuenta_por_cobrar.' unless
        roles_configurados.count('ingreso_ventas') == 1 && roles_configurados.count('cuenta_por_cobrar') == 1
      errores << 'La plantilla solo admite una línea por cada rol histórico permitido.' if
        roles_configurados.uniq.length != roles_configurados.length || (roles_configurados - roles_permitidos).any?
      errores << 'Las líneas de la plantilla deben usar cuentas históricas, ámbito detalle y valor_funcional.' if
        lineas.any? { |linea| linea.ambito != 'detalle' || linea.selector_tipo != 'cuenta_origen' || linea.importe_key != 'valor_funcional' }
      lados = {
        'ingreso_ventas' => 'debito', 'descuento_ventas' => 'credito',
        'itbis_ventas' => 'debito', 'cuenta_por_cobrar' => 'credito',
        'costo_ventas' => 'credito', 'inventario' => 'debito'
      }
      errores << 'Cada rol debe estar en su lado inverso: débito de ingresos/ITBIS y crédito de descuentos/CxC.' if
        lineas.any? { |linea| lados[linea.selector_key] != linea.lado }
      errores << 'Las líneas opcionales de descuento e ITBIS deben omitirse cuando el importe histórico sea cero.' if
        lineas.any? { |linea| %w[descuento_ventas itbis_ventas].include?(linea.selector_key) && linea.omitir_si_cero != true }
      errores << 'Las líneas de ingreso y CxC son obligatorias y no se pueden omitir por importe cero.' if
        lineas.any? { |linea| %w[ingreso_ventas cuenta_por_cobrar].include?(linea.selector_key) && linea.omitir_si_cero == true }
      costos = lineas.select { |linea| %w[costo_ventas inventario].include?(linea.selector_key) }
      errores << 'Configure juntos costo de ventas e inventario para las devoluciones físicas.' unless [0, 2].include?(costos.length)
      errores << 'Costo de ventas e inventario deben omitirse si no hay devolución física.' if costos.any? { |linea| !linea.omitir_si_cero }
    end
    if key == 'nota_credito_venta_contado'
      lados = { 'ingreso_ventas' => 'debito', 'descuento_ventas' => 'credito', 'itbis_ventas' => 'debito',
        'saldo_favor_cliente' => 'credito', 'costo_ventas' => 'credito', 'inventario' => 'debito' }
      errores << 'Configure ingreso y saldo a favor una sola vez, con roles y lados válidos.' unless
        %w[ingreso_ventas saldo_favor_cliente].all? { |r| roles.count(r) == 1 } &&
          roles.uniq.size == roles.size && lineas.all? { |l| lados[l.rol_contable_semantico] == l.lado }
      costos = roles.count { |r| %w[costo_ventas inventario].include?(r) }
      errores << 'Configure juntos costo de ventas e inventario.' unless [0, 2].include?(costos)
      errores << 'Solo descuento, ITBIS y costo de devolución pueden omitirse cuando son cero.' unless lineas.all? do |linea|
        opcional = %w[descuento_ventas itbis_ventas costo_ventas inventario].include?(linea.rol_contable_semantico)
        linea.omitir_si_cero == opcional
      end
      cuenta = lineas.find { |l| l.rol_contable_semantico == 'saldo_favor_cliente' }&.cuenta_contable
      control = cuenta&.cuenta_control
      errores << 'Seleccione una auxiliar de pasivo activa sin vínculo bancario para el saldo a favor.' unless
        cuenta&.estado? && !cuenta.is_control && cuenta.tipo == 'R' && cuenta.origen == 'C' &&
          cuenta.grupo_cuenta&.estado? && cuenta.grupo_cuenta.grupo.to_i == 2 && control&.estado? &&
          control.is_control && control.grupo_cuenta_id == cuenta.grupo_cuenta_id &&
          !CuentaContable.vinculo_bancario_existente?([cuenta.id])
    end
    if %w[nota_credito_compra_fx nota_credito_compra_local].include?(key)
      rol_cxp = key == 'nota_credito_compra_fx' ? 'cuenta_por_pagar_fx' : 'cuenta_por_pagar'
      cxp = lineas.select { |linea| linea.rol_contable_semantico == rol_cxp }
      diferencias = lineas.select { |linea| %w[diferencia_wac_debito diferencia_wac_credito].include?(linea.rol_contable_semantico) }
      componentes = lineas - cxp - diferencias
      cargos, componentes = componentes.partition { |linea| linea.rol_contable_semantico == 'cargo_no_recuperado_compra' }
      errores << 'La plantilla de NC de compra debe tener exactamente una línea de débito a la CxP histórica.' unless
        cxp.one? && cxp.first.ambito == 'documento' && cxp.first.lado == 'debito' &&
          cxp.first.importe_key == 'total' && cxp.first.selector_tipo == 'cuenta_origen' &&
          cxp.first.selector_key == rol_cxp && !cxp.first.omitir_si_cero
      roles_permitidos = %w[inventario itbis_compras descuento_compras compras]
      roles = componentes.map(&:rol_contable_semantico)
      errores << 'Configure al menos un componente histórico de la factura para acreditar la CxP.' if componentes.empty?
      errores << 'La plantilla solo admite una línea por rol histórico permitido.' if
        roles.uniq.length != roles.length || (roles - roles_permitidos).any?
      errores << 'Los componentes de la NC deben usar el detalle y cuenta histórica de la factura.' if
        componentes.any? do |linea|
          ambito_valido = linea.ambito == 'detalle' || (linea.rol_contable_semantico == 'itbis_compras' && linea.ambito == 'documento' && linea.importe_key == 'itbis')
          !ambito_valido || linea.selector_tipo != 'cuenta_origen' ||
            !%w[valor_funcional wac_devolucion_compra total itbis descuento_valor].include?(linea.importe_key) ||
            linea.cuenta_contable_id.present? || linea.configuracion_entidad_cuenta_id.present?
        end
      lados = { 'inventario' => 'credito', 'itbis_compras' => 'credito', 'descuento_compras' => 'debito', 'compras' => 'credito' }
      errores << 'Revise los lados de los componentes: la NC debe invertir los saldos históricos de inventario, compras, ITBIS y descuentos.' if
        componentes.any? { |linea| lados[linea.rol_contable_semantico] != linea.lado }
      errores << 'Los componentes de importe cero deben omitirse.' if
        componentes.any? { |linea| %w[itbis_compras descuento_compras].include?(linea.rol_contable_semantico) && !linea.omitir_si_cero }
      errores << 'Inventario y compras son componentes obligatorios.' if
        componentes.any? { |linea| %w[inventario compras].include?(linea.rol_contable_semantico) && linea.omitir_si_cero }
      errores << 'El cargo no recuperado requiere un único débito de documento con cuenta fija auxiliar y omisión si es cero.' if
        cargos.length > 1 || cargos.any? do |linea|
          linea.ambito != 'documento' || linea.selector_tipo != 'cuenta_fija' ||
            linea.importe_key != 'cargo_no_recuperado_compra' || linea.lado != 'debito' ||
            !linea.omitir_si_cero || linea.cuenta_contable_id.blank? || linea.configuracion_entidad_cuenta_id.present?
        end
      roles_diferencia = diferencias.map(&:rol_contable_semantico)
      errores << 'Configure débito y crédito para la diferencia WAC, o elimine ambos roles.' if
        roles_diferencia.uniq.length != roles_diferencia.length ||
          (roles_diferencia.any? && %w[diferencia_wac_debito diferencia_wac_credito].any? { |rol| roles_diferencia.count(rol) != 1 })
      errores << 'Las diferencias WAC deben ser cuentas fijas auxiliares del contador, en documento y omitirse cuando sean cero.' if
        diferencias.any? do |linea|
          lado = linea.rol_contable_semantico == 'diferencia_wac_debito' ? 'debito' : 'credito'
          linea.ambito != 'documento' || linea.selector_tipo != 'cuenta_fija' ||
            linea.importe_key != linea.selector_key || linea.lado != lado || linea.omitir_si_cero != true ||
            linea.cuenta_contable_id.blank? || linea.configuracion_entidad_cuenta_id.present?
        end
    end
    if key == 'nota_credito_reversion_regularizacion_faltante'
      inventario = lineas.select { |linea| linea.rol_contable_semantico == 'inventario' }
      cogs = lineas.select { |linea| linea.rol_contable_semantico == 'costo_ventas' }
      errores << 'La reversa parcial requiere exactamente dos líneas: débito a inventario y crédito a COGS, ambas desde snapshots históricos.' unless
        lineas.length == 2 && inventario.one? && cogs.one? &&
        [inventario.first, cogs.first].all? do |linea|
          linea.ambito == 'documento' && linea.selector_tipo == 'cuenta_origen' &&
            linea.importe_key == 'valor_funcional' && linea.omitir_si_cero == false &&
            linea.cuenta_contable_id.nil? && linea.configuracion_entidad_cuenta_id.nil?
        end && inventario.first.lado == 'debito' && cogs.first.lado == 'credito'
    end
    if %w[transferencia_salida transferencia_entrada].include?(key)
      roles_esperados = key == 'transferencia_salida' ?
        { 'cuenta_transito' => ['debito', 'cuenta_fija'], 'banco_origen' => ['credito', 'cuenta_bancaria'] } :
        { 'banco_destino' => ['debito', 'cuenta_bancaria'], 'cuenta_transito' => ['credito', 'cuenta_fija'] }
      lineas_transferencia_validas = lineas.length == 2 && roles_esperados.all? do |rol, (lado, selector)|
          linea = lineas.find { |item| item.rol_contable_semantico == rol }
          linea && linea.ambito == 'documento' && linea.lado == lado && linea.importe_key == 'total' &&
            linea.selector_tipo == selector && linea.omitir_si_cero == false &&
            (rol == 'cuenta_transito' ? linea.selector_key == 'cuenta_transito' && linea.cuenta_contable_id.present? : linea.selector_key == rol)
      end
      errores << 'La plantilla de liquidación debe tener exactamente dos líneas: cuenta de tránsito y banco correspondiente.' unless lineas_transferencia_validas
      errores << 'La línea del banco debe elegir la cuenta bancaria desde la transferencia, sin cuenta fija ni configuración de entidad.' if
        lineas.any? { |linea| linea.selector_tipo == 'cuenta_bancaria' && linea.cuenta_contable_id.present? }
      transito_elegible = lineas.select { |linea| linea.rol_contable_semantico == 'cuenta_transito' }.all? do |linea|
          cuenta = linea.cuenta_contable
          control = cuenta&.cuenta_control
          cuenta&.estado? && cuenta.is_control == false && cuenta.tipo == 'R' && cuenta.origen == 'D' &&
            cuenta.grupo_cuenta&.grupo.to_i == 1 && control&.estado? && control.is_control == true &&
            control.grupo_cuenta_id == cuenta.grupo_cuenta_id
      end
      errores << 'La línea de tránsito debe usar una cuenta auxiliar fija del grupo 1.' unless transito_elegible
    end
    if %w[deposito_traslado_caja deposito_cobro_vinculado deposito_otro].include?(key)
      banco = lineas.select { |linea| linea.rol_contable_semantico == 'banco_deposito' }
      contrapartida = lineas.select { |linea| linea.rol_contable_semantico == 'cuenta_contrapartida_deposito' }
      errores << 'La plantilla de depósito debe tener exactamente dos líneas: débito al banco y crédito al origen explícito.' unless
        lineas.length == 2 && banco.one? && contrapartida.one? &&
        banco.first.ambito == 'documento' && banco.first.lado == 'debito' && banco.first.importe_key == 'total' &&
        banco.first.selector_tipo == 'cuenta_bancaria' && banco.first.selector_key == 'banco_deposito' &&
        banco.first.omitir_si_cero == false && banco.first.cuenta_contable_id.nil? &&
        contrapartida.first.ambito == 'documento' && contrapartida.first.lado == 'credito' &&
        contrapartida.first.importe_key == 'total' && contrapartida.first.selector_tipo == 'cuenta_origen' &&
        contrapartida.first.selector_key == 'cuenta_contrapartida_deposito' && contrapartida.first.omitir_si_cero == false &&
        contrapartida.first.cuenta_contable_id.nil?
    end
    if %w[deposito_fx_traslado_caja deposito_fx_cobro_vinculado deposito_fx_otro].include?(key)
      banco = lineas.select { |linea| linea.rol_contable_semantico == 'banco_deposito' }
      contrapartida = lineas.select { |linea| linea.rol_contable_semantico == 'cuenta_contrapartida_deposito' }
      diferencias = lineas.select { |linea| %w[ganancia_realizada perdida_realizada].include?(linea.rol_contable_semantico) }
      diferencias_validas = diferencias.all? do |linea|
        linea.ambito == 'documento' && linea.selector_tipo == 'cuenta_politica_fx' &&
          linea.importe_key == 'ganancia_perdida_realizada' && linea.omitir_si_cero == true &&
          ((linea.rol_contable_semantico == 'ganancia_realizada' && linea.lado == 'credito') ||
            (linea.rol_contable_semantico == 'perdida_realizada' && linea.lado == 'debito'))
      end
      forma_fx = lineas.length == 4 && banco.one? && contrapartida.one? && diferencias.map(&:rol_contable_semantico).sort == %w[ganancia_realizada perdida_realizada].sort &&
        banco.first.ambito == 'documento' && banco.first.lado == 'debito' && banco.first.importe_key == 'total' &&
        banco.first.selector_tipo == 'cuenta_bancaria' && banco.first.selector_key == 'banco_deposito' &&
        banco.first.omitir_si_cero == false && banco.first.cuenta_contable_id.nil? &&
        contrapartida.first.ambito == 'documento' && contrapartida.first.lado == 'credito' &&
        contrapartida.first.importe_key == 'valor_funcional_origen_fx' && contrapartida.first.selector_tipo == 'cuenta_origen' &&
        contrapartida.first.selector_key == 'cuenta_contrapartida_deposito' && contrapartida.first.omitir_si_cero == false &&
        contrapartida.first.cuenta_contable_id.nil? && diferencias_validas
      errores << 'La plantilla FX requiere banco, contrapartida por valor de origen y líneas opcionales para diferencias realizadas.' unless forma_fx
    end
    if %w[inventario_ajuste_entrada inventario_ajuste_salida produccion_conversion produccion_desperdicio].include?(key)
      roles_ajuste = lineas.map(&:rol_contable_semantico)
      errores << 'El ajuste requiere exactamente inventario por artículo y una contrapartida fija, por valor funcional.' unless
        roles_ajuste.sort_by(&:to_s) == %w[contrapartida_ajuste inventario] &&
          lineas.all? { |linea| linea.ambito == 'documento' && linea.importe_key == 'valor_funcional' &&
            !linea.omitir_si_cero && linea.error_rol_contable_semantico.nil? }
    elsif key == 'conduce_independiente_costo_diferido'
      debit = lineas.select { |linea| linea.rol_contable_semantico == 'mercancia_entregada_no_facturada' }
      credit = lineas.select { |linea| linea.rol_contable_semantico == 'inventario' }
      errores << 'El despacho diferido requiere exactamente débito a una cuenta fija elegible del grupo 1 y crédito a articulo/inventario.' unless
        lineas.length == 2 && debit.one? && credit.one? && debit.first.ambito == 'detalle' &&
          debit.first.lado == 'debito' && debit.first.importe_key == 'valor_funcional' &&
          debit.first.selector_tipo == 'cuenta_fija' && credit.first.ambito == 'detalle' &&
          credit.first.lado == 'credito' && credit.first.importe_key == 'valor_funcional' &&
          credit.first.selector_tipo == 'entidad_configurada' && credit.first.selector_entidad == 'articulo' && credit.first.selector_key == 'inventario'
    elsif key == 'factura_venta_costo_conduce_independiente'
      debit = lineas.select { |linea| linea.rol_contable_semantico == 'costo_ventas' }
      credit = lineas.select { |linea| linea.rol_contable_semantico == 'mercancia_entregada_no_facturada' }
      errores << 'La reclasificación requiere exactamente débito a articulo/costo_ventas y crédito a la cuenta transitoria histórica de la asignación.' unless
        lineas.length == 2 && debit.one? && credit.one? && debit.first.ambito == 'documento' &&
          debit.first.lado == 'debito' && debit.first.importe_key == 'valor_funcional' &&
          debit.first.selector_tipo == 'entidad_configurada' && debit.first.selector_entidad == 'articulo' && debit.first.selector_key == 'costo_ventas' &&
          credit.first.ambito == 'documento' && credit.first.lado == 'credito' && credit.first.importe_key == 'valor_funcional' &&
          credit.first.selector_tipo == 'cuenta_origen' && credit.first.selector_key == 'mercancia_entregada_no_facturada'
    elsif key == 'factura_venta_costo_conduce_independiente_directo'
      debit = lineas.select { |linea| linea.rol_contable_semantico == 'costo_ventas' }
      credit = lineas.select { |linea| linea.rol_contable_semantico == 'inventario' }
      errores << 'El COGS directo requiere exactamente débito a articulo/costo_ventas y crédito a articulo/inventario.' unless
        lineas.length == 2 && debit.one? && credit.one? && [debit.first, credit.first].all? { |linea| linea.ambito == 'documento' && linea.importe_key == 'valor_funcional' } &&
          debit.first.lado == 'debito' && debit.first.selector_tipo == 'entidad_configurada' && debit.first.selector_entidad == 'articulo' && debit.first.selector_key == 'costo_ventas' &&
          credit.first.lado == 'credito' && credit.first.selector_tipo == 'entidad_configurada' && credit.first.selector_entidad == 'articulo' && credit.first.selector_key == 'inventario'
    elsif key == 'regularizacion_faltante_compra'
      costo = lineas.select { |linea| linea.rol_contable_semantico == 'costo_ventas' }
      inventario = lineas.select { |linea| linea.rol_contable_semantico == 'inventario' }
      errores << 'La regularización requiere exactamente dos líneas por asignación: débito a COGS histórico del faltante y crédito a inventario histórico de la compra.' unless
        lineas.length == 2 && costo.one? && inventario.one? &&
          [costo.first, inventario.first].all? { |linea| linea.ambito == 'documento' && linea.importe_key == 'valor_funcional' && linea.selector_tipo == 'cuenta_origen' && linea.omitir_si_cero == false } &&
          costo.first.lado == 'debito' && costo.first.selector_key == 'costo_ventas_faltante' &&
          inventario.first.lado == 'credito' && inventario.first.selector_key == 'inventario_compra_fuente'
    end
    errores.uniq
  end

  def errores_roles_contables
    lineas = lineas_plantillas_asientos_automaticos.to_a
    roles = lineas.map(&:rol_contable_semantico).compact
    errores = lineas.map(&:error_rol_contable_semantico).compact
    duplicados = contar_roles(roles).select { |_rol, cantidad| cantidad > 1 }.keys
    duplicados.each { |rol| errores << "El rol contable #{rol} aparece en más de una línea de la plantilla." }

    if %w[factura_venta_credito factura_venta_contado].include?(key)
      errores << 'La plantilla debe incluir una línea identificable de ingreso de ventas.' unless roles.count('ingreso_ventas') == 1
      lineas.each do |linea|
        next unless linea.ambito == 'detalle' && %w[base_neta base_bruta descuento_valor].include?(linea.importe_key)
        next if linea.rol_contable_semantico

        errores << "La línea #{linea.orden} usa un importe de venta o descuento sin una cuenta histórica identificable."
      end
      lineas.each do |linea|
        next unless linea.importe_key == 'itbis' && linea.ambito != 'documento'

        errores << "La línea #{linea.orden} usa ITBIS fuera del ámbito documento; no puede etiquetarse como ITBIS de ventas."
      end
    elsif key == 'factura_venta_costo_ventas'
      %w[costo_ventas inventario].each do |rol|
        errores << "La plantilla debe incluir una línea identificable con el rol #{rol}." unless roles.count(rol) == 1
      end
      lineas.each do |linea|
        next unless linea.ambito == 'detalle' && linea.importe_key == 'valor_funcional'
        next if linea.rol_contable_semantico

        errores << "La línea #{linea.orden} usa costo valorizado sin una cuenta histórica identificable."
      end
    elsif key == 'transferencia_inventario_produccion'
      %w[inventario_terminado inventario_ingrediente].each do |rol|
        errores << "La plantilla debe incluir una línea identificable con el rol #{rol}." unless roles.count(rol) == 1
      end
      errores << 'La transferencia solo admite débito de WAC terminado y crédito de WAC ingrediente sobre articulo/inventario.' if
        lineas.length != 2 || lineas.any? do |linea|
          importe_y_lado = { 'wac_producto_terminado' => 'debito', 'wac_ingrediente' => 'credito' }
          linea.ambito != 'detalle' || importe_y_lado[linea.importe_key] != linea.lado || linea.omitir_si_cero != true ||
            linea.selector_tipo != 'entidad_configurada' || linea.selector_entidad != 'articulo' || linea.selector_key != 'inventario'
        end
    elsif key == 'conduce_independiente_costo_diferido'
      %w[mercancia_entregada_no_facturada inventario].each do |rol|
        errores << "La plantilla debe incluir una línea identificable con el rol #{rol}." unless roles.count(rol) == 1
      end
      errores << 'El despacho diferido solo admite débito transitorio grupo 1 y crédito de inventario WAC, ambos por detalle y valor_funcional.' if
        lineas.length != 2 || lineas.any? do |linea|
          linea.ambito != 'detalle' || linea.importe_key != 'valor_funcional' ||
            linea.error_rol_contable_semantico.present?
        end
    elsif key == 'factura_venta_costo_conduce_independiente'
      %w[costo_ventas mercancia_entregada_no_facturada].each do |rol|
        errores << "La plantilla debe incluir una línea identificable con el rol #{rol}." unless roles.count(rol) == 1
      end
      errores << 'La reclasificación solo admite débito de COGS configurado y crédito de la cuenta transitoria histórica, por valor_funcional.' if
        lineas.length != 2 || lineas.any? do |linea|
          linea.ambito != 'documento' || linea.importe_key != 'valor_funcional' ||
            linea.error_rol_contable_semantico.present?
        end
    elsif key == 'factura_venta_costo_conduce_independiente_directo'
      %w[costo_ventas inventario].each do |rol|
        errores << "La plantilla debe incluir una línea identificable con el rol #{rol}." unless roles.count(rol) == 1
      end
      errores << 'El COGS directo solo admite débito de costo configurado y crédito de inventario configurado, por valor_funcional.' if
        lineas.length != 2 || lineas.any? do |linea|
          linea.ambito != 'documento' || linea.importe_key != 'valor_funcional' || linea.error_rol_contable_semantico.present?
        end
    elsif key == 'regularizacion_faltante_compra'
      %w[costo_ventas inventario].each do |rol|
        errores << "La plantilla de regularización debe incluir exactamente una línea con el rol #{rol}." unless roles.count(rol) == 1
      end
      errores << 'La regularización solo admite dos cuentas históricas de origen por valor_funcional.' if
        lineas.length != 2 || lineas.any? do |linea|
          linea.ambito != 'documento' || linea.importe_key != 'valor_funcional' ||
            linea.selector_tipo != 'cuenta_origen' || linea.omitir_si_cero != false || linea.error_rol_contable_semantico.present?
        end
    elsif key == 'nota_credito_venta'
      {
        'ingreso_ventas' => 'debito',
        'descuento_ventas' => 'credito',
        'itbis_ventas' => 'debito',
        'cuenta_por_cobrar' => 'credito',
        'costo_ventas' => 'credito',
        'inventario' => 'debito'
      }.each do |rol, lado|
        next unless roles.include?(rol)
        next if lineas.any? { |linea| linea.rol_contable_semantico == rol && linea.lado == lado }

        errores << "El rol #{rol} debe estar configurado en #{lado} para invertir la venta histórica."
      end
    elsif %w[factura_compra factura_compra_contado factura_compra_contado_efectivo factura_compra_credito_extranjera].include?(key)
      lineas_inventario = lineas.select { |linea| linea.rol_contable_semantico == 'inventario' }
      compras = lineas.select { |linea| linea.rol_contable_semantico == 'compras' }
      descuentos = lineas.select { |linea| linea.rol_contable_semantico == 'descuento_compras' }
      impuestos = lineas.select { |linea| linea.rol_contable_semantico == 'itbis_compras' }
      errores << 'La compra admite una sola línea de servicios, descuento e ITBIS por rol.' if
        [compras, descuentos, impuestos].any? { |grupo| grupo.length > 1 }
      errores << 'El descuento de servicios requiere una base bruta por detalle.' if
        descuentos.any? && (descuentos.first.ambito != 'detalle' || compras.first&.importe_key != 'base_bruta')
      if lineas_inventario.any?
        linea = lineas_inventario.first
        errores << 'El débito verificable de inventario debe ser una única línea por detalle con valor_funcional WAC, omitir_si_cero y cuenta articulo/inventario.' unless
          lineas_inventario.one? && linea.ambito == 'detalle' && linea.lado == 'debito' &&
          linea.importe_key == 'valor_funcional' && linea.omitir_si_cero == true &&
          linea.selector_tipo == 'entidad_configurada' && linea.selector_entidad == 'articulo' &&
          linea.selector_key == 'inventario'
      end
      if %w[factura_compra factura_compra_credito_extranjera].include?(key)
        cxp = lineas.select { |linea| linea.rol_contable_semantico == 'cuenta_por_pagar' }
        errores << 'La plantilla de compra a crédito debe conservar exactamente una línea de crédito total a la cuenta configurada del suplidor.' unless
          cxp.one? && cxp.first.ambito == 'documento' && cxp.first.lado == 'credito' &&
          cxp.first.importe_key == 'total' && cxp.first.omitir_si_cero == false &&
          cxp.first.selector_tipo == 'entidad_configurada' && cxp.first.selector_entidad == 'suplidor' &&
          cxp.first.selector_key == 'pagar' && cxp.first.cuenta_contable_id.nil? &&
          cxp.first.configuracion_entidad_cuenta&.entidad == 'suplidor' &&
          cxp.first.configuracion_entidad_cuenta&.key == 'pagar'
      end
    end

    errores.uniq
  end

  def validar_completa!
    errores = errores_de_completitud
    raise Contabilidad::AsientosAutomaticos::ReglaIncompletaError, errores if errores.any?
    true
  end

  def contar_roles(roles)
    roles.each_with_object(Hash.new(0)) { |rol, conteo| conteo[rol] += 1 }
  end

  private

  def vigencia_valida
    errors.add(:vigente_hasta, 'debe ser igual o posterior a la fecha inicial.') if vigente_hasta && vigente_desde && vigente_hasta < vigente_desde
  end

  def vigencia_no_solapada
    return unless estado && key.present? && vigente_desde

    otras = self.class.activas.where(key: key).where.not(id: id)
    otras = otras.where('vigente_hasta IS NULL OR vigente_hasta >= ?', vigente_desde)
    otras = otras.where('vigente_desde <= ?', vigente_hasta) if vigente_hasta
    errors.add(:base, 'La vigencia se solapa con otra versión activa de esta plantilla.') if otras.exists?
  end

  def no_activar_incompleta
    return unless estado && (new_record? || will_save_change_to_estado?)
    (errores_de_completitud + errores_roles_contables).each { |mensaje| errors.add(:base, mensaje) }
  end

  def version_activa_inmutable
    return unless publicada_at_in_database.present?
    cambios_protegidos = changes_to_save.keys - ['estado', 'updated_at']
    return if cierre_de_vigencia_valido?(cambios_protegidos)

    errors.add(:base, 'Una versión publicada es inmutable; cree una nueva versión para cambiar la regla.') if cambios_protegidos.any?
  end

  def cierre_de_vigencia_valido?(cambios_protegidos)
    return false unless cambios_protegidos == ['vigente_hasta'] && vigente_hasta.present? && vigente_desde.present?
    return false if vigente_hasta < vigente_desde

    vigente_hasta_in_database.nil? || vigente_hasta <= vigente_hasta_in_database
  end

  def proteger_version_publicada
    return unless publicada_at_in_database.present?
    errors.add(:base, 'Una plantilla publicada no se puede eliminar.')
    throw :abort
  end

  def registrar_publicacion
    self.publicada_at ||= Time.current if estado
  end
end
