require 'csv'
require 'digest'

module Contabilidad
  class ImportadorExtractoBancario
    Error = ConciliacionBancaria::ErrorOperacion
    CABECERA = %w[fecha referencia descripcion monto].freeze

    def ejecutar!(conciliacion_id:, csv:, request_key:, confirmar:, actor:)
      raise Error, 'Se requiere un usuario activo.' unless actor&.estado?
      raise Error, 'Archivo CSV inválido o demasiado grande.' unless csv.is_a?(String) && csv.bytesize.between?(1, 1_000_000) && csv.valid_encoding?
      raise Error, 'Indique una clave de lote válida.' unless request_key.to_s.match?(/\A[a-zA-Z0-9_-]{1,100}\z/)
      huella = Digest::SHA256.hexdigest(csv)
      filas = parsear(csv)
      ::ConciliacionBancaria.transaction do
        conciliacion = ::ConciliacionBancaria.lock.find(conciliacion_id)
        anterior = ::ImportacionExtractoBancario.find_by(conciliacion_bancaria: conciliacion, request_key: request_key)
        if anterior
          raise Error, 'La clave de lote ya corresponde a otro archivo.' unless anterior.huella == huella
          next({ valido: true, importacion_id: anterior.id, partida_ids: anterior.partida_ids, filas: filas, errores: [] })
        end
        raise Error, 'La conciliación no está abierta.' unless conciliacion.estado == 'abierta'
        existentes = conciliacion.partidas_extractos_bancarios.pluck(:referencia).map(&:downcase)
        conteos = filas.filter_map { |f| f[:referencia]&.downcase }.tally
        filas.each do |f|
          f[:errores] << 'Referencia duplicada.' if f[:referencia].present? &&
            (existentes.include?(f[:referencia].downcase) || conteos[f[:referencia].downcase] > 1)
          if f[:fecha] && !(conciliacion.fecha_desde.iso8601..conciliacion.fecha_hasta.iso8601).cover?(f[:fecha])
            f[:errores] << 'Fecha fuera del rango conciliado.'
          end
        end
        valido = filas.all? { |f| f[:errores].empty? }
        resultado = { valido: valido, filas: filas, errores: [] }
        if confirmar
          raise Error, 'El archivo contiene errores; no se importó ninguna partida.' unless valido
          ids = filas.map do |f|
            ConciliacionBancaria.new.agregar_partida!(conciliacion_id: conciliacion.id, actor: actor,
              atributos: f.slice(:fecha, :referencia, :descripcion, :monto)).fetch(:partida).fetch(:id)
          end
          lote = ::ImportacionExtractoBancario.create!(conciliacion_bancaria: conciliacion, usuario: actor,
            request_key: request_key, huella: huella, archivo_csv: csv, partida_ids: ids)
          resultado.merge!(importacion_id: lote.id, partida_ids: ids)
        end
        resultado
      end
    rescue CSV::MalformedCSVError, ArgumentError, ActiveRecord::RecordInvalid => e
      raise Error, e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : e.message
    end

    private

    def parsear(csv)
      datos = CSV.parse(csv.delete_prefix("\uFEFF"), headers: false)
      raise Error, 'Encabezado CSV inválido.' unless datos.shift == CABECERA
      raise Error, 'El CSV debe contener entre 1 y 1000 filas.' unless datos.size.between?(1, 1000)
      datos.each_with_index.map do |columnas, i|
        fecha, referencia, descripcion, monto = columnas.map { |v| v.to_s.strip }
        errores = []
        errores << 'Se requieren cuatro columnas.' unless columnas.size == 4
        begin
          raise ArgumentError unless Date.iso8601(fecha).iso8601 == fecha
        rescue ArgumentError, TypeError
          errores << 'Fecha inválida (AAAA-MM-DD).'
        end
        errores << 'Referencia requerida (máximo 200).' if referencia.blank? || referencia.length > 200
        errores << 'Descripción requerida (máximo 500).' if descripcion.blank? || descripcion.length > 500
        errores << 'Monto inválido (decimal con punto, máximo dos decimales).' unless
          monto.to_s.match?(/\A-?\d{1,12}(?:\.\d{1,2})?\z/) && BigDecimal(monto).nonzero?
        { fila: i + 2, fecha: fecha, referencia: referencia, descripcion: descripcion, monto: monto, errores: errores }
      end
    end
  end
end
