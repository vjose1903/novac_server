class DgiiServiceStatus
  ENVIRONMENTS = {
    "1" => "PreCertificacion",
    "2" => "Produccion",
    "3" => "Certificacion"
  }.freeze

  def self.environment_code(value)
    code = value.to_s
    return code.to_i if ENVIRONMENTS.key?(code)

    normalized = code.downcase.delete(" _-")
    match = ENVIRONMENTS.find { |_key, name| name.downcase == normalized }
    return match.first.to_i if match

    raise ArgumentError, "Ambiente inválido. Use 1 (precertificación), 2 (producción) o 3 (certificación)."
  end
end
