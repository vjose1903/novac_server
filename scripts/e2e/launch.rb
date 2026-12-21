# Arranque del BE para E2E: igual que `rails s`, pero redirige las lecturas de Firestore al proxy/emulador local (nunca Firebase real).
# CORS de pruebas: el FE de E2E se sirve en otro puerto (E2E_FE_ORIGIN) sin tocar config/initializers/cors.rb.
require '/usr/src/novac_server/config/application'
Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins ENV.fetch('E2E_FE_ORIGIN', 'http://localhost:5230')
    resource '*', headers: :any, expose: %w[access-token expiry token-type uid client], methods: %i[get post put patch delete options head]
  end
end
# Barrera de salida del BE de pruebas: cualquier TCPSocket (Net::HTTP incluido) hacia un host que no sea el proxy local o la BD FALLA y queda registrado.
# (La resolucion DNS externa ya esta anulada con --dns 127.0.0.1; esto es defensa adicional y evidencia verificable.)
require 'socket'
module E2EEgressGuard
  # host => puertos permitidos (nil = cualquiera). host.docker.internal solo al puerto del proxy de Firestore de pruebas.
  PORTS = { 'localhost' => nil, '127.0.0.1' => nil, '::1' => nil, 'host.docker.internal' => [ENV.fetch('E2E_PROXY_PORT', '8086').to_i], ENV['E2E_DB_HOST'].to_s => [5432] }.freeze
  def self.allowed?(host, port)
    return false unless PORTS.key?(host)
    PORTS[host].nil? || PORTS[host].include?(port.to_i)
  end
  LOG = '/usr/src/novac_server/tmp/e2e-egress.log'
  def initialize(host, *args, **kw, &blk)
    h = host.to_s; ok = E2EEgressGuard.allowed?(h, args.first)
    File.open(LOG, 'a') { |f| f.puts("#{ok ? 'ALLOW' : 'BLOCK'} #{h}:#{args.first}") }
    raise SocketError, "E2E: salida bloqueada hacia #{h}:#{args.first}" unless ok
    super
  end
end
TCPSocket.prepend(E2EEgressGuard)
require '/usr/src/novac_server/config/environment'
if defined?(FirebaseConfigurationService) # el BE anterior a la mora no tiene este servicio (matriz de compatibilidad)
  FirebaseConfigurationService # fuerza la carga de la clase antes de reabrirla
  class FirebaseConfigurationService
    def read_document(document_path)
      uri = URI("#{ENV.fetch('E2E_FIRESTORE_URL')}/v1/projects/#{@project_id}/databases/(default)/documents/#{document_path}")
      request = Net::HTTP::Get.new(uri)
      request['Authorization'] = 'Bearer owner'
      response = Net::HTTP.start(uri.hostname, uri.port, use_ssl: false, open_timeout: 3, read_timeout: 3) { |http| http.request(request) }
      return {} if response.code.to_i == 404
      return JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)

      raise "Firestore respondio #{response.code}: #{response.body.to_s[0, 500]}"
    end

    # Las escrituras y el token de la cuenta de servicio NO existen en E2E: fallan de forma explicita.
    def access_token(*)
      raise 'E2E: access_token bloqueado (no hay credenciales ni Google en pruebas)'
    end

    def commit_configuration(*)
      raise 'E2E: commit_configuration bloqueado (no se escribe en Firestore en pruebas)'
    end
    private :access_token, :commit_configuration
  end
end
APP_PATH = '/usr/src/novac_server/config/application' unless defined?(APP_PATH)
require 'rails/command'
Rails::Command.invoke :server, ['-b', '0.0.0.0', '-p', '3000', '--pid', '/tmp/e2e-server.pid']
