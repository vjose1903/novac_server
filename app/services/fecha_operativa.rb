class FechaOperativa
  # Las fechas de calendario recibidas sin hora pertenecen a la zona de la empresa.
  def self.en_zona(value)
    return nil if value.blank?
    if value.is_a?(Date) && !value.is_a?(DateTime)
      return Time.zone.local(value.year, value.month, value.day)
    end
    if value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      fecha = Date.iso8601(value)
      return Time.zone.local(fecha.year, fecha.month, fecha.day)
    end
    return value.in_time_zone if value.respond_to?(:in_time_zone) && !value.is_a?(String)

    Time.zone.parse(value.to_s)
  end
end
