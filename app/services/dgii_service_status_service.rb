require "json"
require "net/http"
require "uri"

class DgiiServiceStatusService
  BASE_URL = "https://statusecf.dgii.gov.do".freeze
  OPEN_TIMEOUT = 5
  READ_TIMEOUT = 10

  class UpstreamError < StandardError; end
  class MissingApiKey < UpstreamError; end

  def obtener_estatus
    get("/api/EstatusServicios/ObtenerEstatus")
  end

  def obtener_ventanas_mantenimiento
    get("/api/EstatusServicios/ObtenerVentanasMantenimiento")
  end

  def verificar_estado(ambiente:)
    code = DgiiServiceStatus.environment_code(ambiente)
    get("/api/EstatusServicios/VerificarEstado", ambiente: code)
  end

  private

  def get(path, query = {})
    api_key = ENV["DGII_STATUS_API_KEY"].to_s.strip
    raise MissingApiKey, "Falta configurar la API key de estatus DGII." if api_key.empty?

    uri = URI.join(BASE_URL, path)
    uri.query = URI.encode_www_form(query) unless query.empty?
    request = Net::HTTP::Get.new(uri)
    request["Accept"] = "application/json"
    request["Authorization"] = "Apikey #{api_key}"

    response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: true, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT) do |http|
      http.max_retries = 0
      http.request(request)
    end
    raise UpstreamError, "DGII respondió HTTP #{response.code}." unless response.is_a?(Net::HTTPSuccess)

    JSON.parse(response.body)
  rescue JSON::ParserError
    raise UpstreamError, "DGII devolvió una respuesta no válida."
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, OpenSSL::SSL::SSLError => error
    raise UpstreamError, "No se pudo consultar el estatus de DGII: #{error.class}."
  end
end
