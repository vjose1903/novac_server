class DgiiServiceStatus
  ENVIRONMENTS = {
    "1" => "PreCertificacion",
    "2" => "Produccion",
    "3" => "Certificacion"
  }.freeze

  def self.normalize_services(response)
    services = if response.is_a?(Array)
      response
    elsif response.is_a?(Hash)
      response["data"] || response["Data"] || []
    else
      []
    end

    normalized_services = Array(services).filter_map do |service|
      next unless service.is_a?(Hash)
      row = service.transform_keys { |key| key.to_s.downcase }
      { servicio: row['servicio'].to_s, ambiente: row['ambiente'].to_s, estatus: (row['estatus'] || row['status']).to_s.strip }
    end

    services_for_runtime(normalized_services)
  end

  def self.services_for_runtime(services)
    rows = Array(services)
    return rows unless Rails.env.production?

    rows.select do |service|
      next false unless service.is_a?(Hash)

      fields = service.transform_keys { |key| key.to_s.downcase }
      normalized_environment(fields['ambiente']) == 2
    end
  end

  def self.status_for_services(services)
    rows = Array(services)
    return 'unknown' if rows.empty?

    rows.all? { |service| service[:estatus].to_s.strip.casecmp?('disponible') } ? 'available' : 'degraded'
  end

  def self.snapshot_for_runtime(snapshot)
    return snapshot unless Rails.env.production? && snapshot.is_a?(Hash)

    normalized_snapshot = snapshot.with_indifferent_access.deep_dup
    services = services_for_runtime(normalized_snapshot[:services])
    normalized_snapshot[:services] = services
    normalized_snapshot[:status] = status_for_services(services)
    normalized_snapshot
  end

  def self.environment_available?(snapshot, environment)
    return false unless snapshot && %w[available degraded].include?(snapshot[:status])

    services = services_for_environment(snapshot, environment)
    services.any? && services.all? { |service| service[:estatus].to_s.strip.casecmp?('disponible') }
  end

  def self.environment_degraded?(snapshot, environment)
    services_for_environment(snapshot, environment).any? do |service|
      service[:estatus].to_s.strip.present? && !service[:estatus].to_s.strip.casecmp?('disponible')
    end
  end

  def self.services_for_environment(snapshot, environment)
    code = normalized_environment(environment)
    return [] unless code

    Array(snapshot&.[](:services)).filter_map do |item|
      next unless item.is_a?(Hash)

      fields = item.transform_keys { |key| key.to_s.downcase }.with_indifferent_access
      next unless normalized_environment(fields[:ambiente]) == code

      fields[:estatus] ||= fields[:status]
      fields
    end
  end

  def self.normalized_environment(value)
    normalized = value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').strip.downcase.delete(' _-')
    case normalized
    when '2', 'prod', 'production', 'ecf', 'produccion' then 2
    when '1', 'dev', 'test', 'testecf', 'precertificacion' then 1
    when '3', 'cert', 'certecf', 'certificacion' then 3
    end
  end

  def self.environment_code(value)
    code = value.to_s
    return code.to_i if ENVIRONMENTS.key?(code)

    normalized = code.downcase.delete(" _-")
    match = ENVIRONMENTS.find { |_key, name| name.downcase == normalized }
    return match.first.to_i if match

    raise ArgumentError, "Ambiente inválido. Use 1 (precertificación), 2 (producción) o 3 (certificación)."
  end
end
