require 'test_helper'
require 'minitest/mock'

class GuardDocumentosElectronicosContablesTest < ActiveSupport::TestCase
  def con_contabilidad(activa)
    anterior = Thread.current[:has_contabilidad]
    Thread.current[:has_contabilidad] = activa
    yield
  ensure
    Thread.current[:has_contabilidad] = anterior
  end

  def tipos_notas
    TiposNotasId.stub(:credito, 1) do
      TiposNotasId.stub(:credito_electronica, 2) do
        TiposNotasId.stub(:debito, 3) do
          TiposNotasId.stub(:debito_electronica, 4) { yield }
        end
      end
    end
  end

  test 'venta electrónica contable se bloquea antes de consultar DGII o persistir' do
    con_contabilidad(true) do
      CabeceraFactura.stub(:dgii_microservice_enabled?, -> { flunk 'No debe llegar a DGII' }) do
        resultado = CabeceraFactura.create_factura({ tipo: 'venta', serie: 'electronica' })
        refute resultado.status_valid
        assert_match(/política aprobada/, resultado.get_msgs.join(' '))
      end
    end
  end

  test 'reemplazo electrónico contable se bloquea antes de DGII' do
    factura = Struct.new(:tipo) { def es_apertura_auxiliar? = false }.new('venta')
    con_contabilidad(true) do
      CabeceraFactura.stub(:dgii_microservice_enabled?, -> { flunk 'No debe llegar a DGII' }) do
        resultado = CabeceraFactura.encf_remplace(factura)
        refute resultado.status_valid
        assert_match(/reemplazo electrónico/, resultado.get_msgs.join(' '))
      end
    end
  end

  test 'conversiones vinculadas contables se bloquean antes de reservar o modificar origen' do
    con_contabilidad(true) do
      Inventario::Idempotency.stub(:key_from, ->(*) { flunk 'No debe reservar la conversión' }) do
        %i[pre_factura cotizacion].each do |origen|
          resultado = CabeceraFactura.create_factura({ tipo: 'venta', serie: 'normal', origen => 123 })
          refute resultado.status_valid
          assert_match(/política contable aprobada/, resultado.get_msgs.join(' '))
        end
      end
    end
  end

  test 'nota electrónica local contable se bloquea antes de reservar una clave' do
    con_contabilidad(true) do
      tipos_notas do
        PartidaCuentaCobrarDivisa.stub(:exists?, false) do
          Contabilidad::ReconocimientoNotaCreditoElectronicaLocal.stub(:habilitada?, false) do
            Nota.stub(:get_current_user, { id: 1 }) do
              Inventario::Idempotency.stub(:store_request!, ->(*) { flunk 'No debe reservar la nota' }) do
                resultado = Nota.create_nota(idempotency_key: 'qa-guard', tipo_factura_id: 2, serie: 'electronica', facturas_aplicadas: [{ cabecera_factura_id: 15 }])
                refute resultado.status_valid
                assert_match(/no se reservó secuencia/, resultado.get_msgs.join(' '))
              end
            end
          end
        end
      end
    end
  end

  test 'nota de crédito FX conserva el acceso al flujo existente' do
    con_contabilidad(true) do
      tipos_notas do
        PartidaCuentaCobrarDivisa.stub(:exists?, true) do
          Inventario::Idempotency.stub(:key_from, ->(*) { throw :flujo, :alcanzado }) do
            resultado = catch(:flujo) do
              Nota.create_nota(tipo_factura_id: 2, serie: 'electronica', facturas_aplicadas: [{ cabecera_factura_id: 15 }])
              :bloqueado
            end
            assert_equal :alcanzado, resultado
          end
        end
      end
    end
  end

  test 'sin contabilidad la venta electrónica y la nota siguen su flujo previo' do
    con_contabilidad(false) do
      CabeceraFactura.stub(:dgii_microservice_enabled?, false) do
        CabeceraFactura.stub(:validar_payload_asignaciones_conduces, ->(*) { throw :flujo, :alcanzado }) do
          assert_equal :alcanzado, catch(:flujo) { CabeceraFactura.create_factura({ tipo: 'venta', serie: 'electronica' }) }
        end
      end
      Inventario::Idempotency.stub(:key_from, ->(*) { throw :flujo, :alcanzado }) do
        assert_equal :alcanzado, catch(:flujo) { Nota.create_nota(tipo_factura_id: 2, serie: 'electronica') }
      end
    end
  end
end
