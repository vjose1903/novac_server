require 'test_helper'
require_relative '../support/cobros_helper'

# La creacion de facturas y de notas se serializa con pg_advisory_xact_lock(874310237) (reserva del numero de comprobante entre procesos).
# Se verifica la sentencia emitida y, con una segunda conexion real que retiene ese lock, que la creacion ESPERA de verdad.
# Los parametros vacios bastan: el lock es lo primero que ocurre dentro de la transaccion (el resto falla o se rechaza sin escribir).
class SerializacionDocumentosTest < ActiveSupport::TestCase
  include CobrosHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  CLAVE = 874_310_237

  setup { crear_base_cobros(balance_cliente: 0.0, balances_facturas: [0.0]) }
  teardown { limpiar_cobros }

  CREADORES = {
    'factura' => ->(p) { CabeceraFactura.create_factura(p, false) },
    'nota' => ->(p) { Nota.create_nota(p) }
  }.freeze

  def invocar(nombre)
    CREADORES.fetch(nombre).call(ActiveSupport::HashWithIndifferentAccess.new)
  rescue StandardError
    nil
  end

  CREADORES.each_key do |nombre|
    test "B29 crear #{nombre} emite pg_advisory_xact_lock(#{CLAVE}) al abrir la transaccion" do
      hilo = Thread.current
      sqls = []
      suscriptor = ->(*, payload) { sqls << payload[:sql] if Thread.current == hilo }
      ActiveSupport::Notifications.subscribed(suscriptor, 'sql.active_record') { invocar(nombre) }
      assert_includes sqls, "SELECT pg_advisory_xact_lock(#{CLAVE})"
    end

    test "B29 crear #{nombre} espera mientras otra conexion retiene el advisory lock y continua al liberarlo" do
      espera = false
      hilo = nil
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.connection.execute("SELECT pg_advisory_xact_lock(#{CLAVE})")
        hilo = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Thread.current[:current_user] = { id: @user.id }
            invocar(nombre)
            :terminado
          end
        end
        limite = Time.now + 10
        until espera || Time.now > limite
          espera = ActiveRecord::Base.connection.select_value(
            "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND NOT granted AND objid = #{CLAVE}"
          ).to_i.positive?
          sleep 0.05 unless espera
        end
        assert espera, "crear #{nombre} debio esperar el advisory lock #{CLAVE}"
        assert hilo.alive?, 'la creacion debe seguir bloqueada mientras el lock este retenido'
      end
      assert_equal :terminado, hilo.value
    end
  end
end
