# Datos sinteticos para E2E (BD novac_e2e). Idempotente. Contrasenas por ENV E2E_PASSWORD.
pass = ENV.fetch('E2E_PASSWORD')
mk = lambda do |usuario, roles|
  u = User.find_by(usuario: usuario) || User.create!(nombre: usuario, apellido: 'E2E', usuario: usuario, uid: usuario, email: "#{usuario}@e2e.local", sexo: 'i', telefono: '(809) 000-0000', fecha_nacimiento: '2000-01-01', role: 'A', password: pass, password_confirmation: pass, estado: true)
  u.roles = roles
  u
end
admin = mk.call('e2e_admin', Role.where(key: 'admin'))
lector = mk.call('e2e_lector', [])
# rol sin permiso de cobrar: solo ver
rol_ver = Role.find_by(nombre: 'e2e-solo-ver') || Role.create!(nombre: 'e2e-solo-ver', key: 'e2e_solo_ver', descripcion: 'sin cobrar', ruta_defecto: '/', estado: true)
permiso = Permiso.find_by(descripcion: 'recibo_ingreso')
accion = Accion.find_by(nombre: 'ver todos')
pa = PermisoAccion.find_or_create_by!(permiso_id: permiso.id, accion_id: accion.id)
RolPermisoAccion.find_or_create_by!(role_id: rol_ver.id, permiso_accion_id: pa.id)
sin_permiso = mk.call('e2e_sinpermiso', [rol_ver])

hoy = Date.current
cliente = Cliente.find_by(nombre: 'Cliente E2E') || Cliente.create!(nombre: 'Cliente E2E', apellido: 'Sintetico', telefono: '8090000001', sexo: 'M', direccion: 'Calle 1', limite_credito: 30, maximo_credito: 1_000_000, estado: true, vendedor_id: admin.id)
DocumentoDeIdentidad.find_or_create_by!(documento: '00100000002') { |d| d.descripcion = 'cedula'; d.principal = true; d.origen = cliente; d.cliente_id = cliente.id }
tipo = TipoFactura.find_by(key: 'venta_credito')
facturas = [[49_350.0, 6, 'E3200000001'], [10_000.0, 10, 'E3200000002'], [5_000.0, 3, 'E3200000003']]
facturas.each do |total, dias, ncf|
  next if CabeceraFactura.find_by(numero_comprobante: ncf)
  f = CabeceraFactura.new(tipo_factura_id: tipo.id, user_id: admin.id, cliente_id: cliente.id, vendedor_id: admin.id, balance: total, total_factura: total, Bruto: total, estado: true, pagada: false, tipo: 'venta',
                          condicion: 'Credito', forma_pago: 'Credito', numero_comprobante: ncf, numero_factura: ncf, fecha_equivalente: (hoy - dias - 1).to_time + 10.hours, fecha_vencimiento: hoy - dias, identificador: ncf)
  f.save!(validate: false)
end
cliente.update_columns(balance: CabeceraFactura.where(cliente_id: cliente.id, pagada: false).sum(:balance))
puts "seed ok: cliente #{cliente.id}, balance #{cliente.reload.balance}, facturas #{CabeceraFactura.where(cliente_id: cliente.id).count}"
