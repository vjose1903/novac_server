class AddPermisoRecepcionesCompra < ActiveRecord::Migration[7.2]
  class Permiso < ActiveRecord::Base
    self.table_name = 'permisos'
  end

  class Accion < ActiveRecord::Base
    self.table_name = 'acciones'
  end

  class PermisoAccion < ActiveRecord::Base
    self.table_name = 'permisos_acciones'
  end

  class RolPermisoAccion < ActiveRecord::Base
    self.table_name = 'roles_permisos_acciones'
  end

  class Role < ActiveRecord::Base
    self.table_name = 'roles'
  end

  def up
    permiso = Permiso.find_or_create_by!(descripcion: 'recepciones_compra') do |p|
      p.assign_attributes(nombre: 'recepciones de compra', controlador: 'RecepcionesCompras', mostrar_front: true)
    end
    administrador = Role.find_by(key: 'admin') || Role.find_by(nombre: 'Administrador')
    { 'read_all' => ['ver todos', 'index'], 'create' => ['crear', 'create'],
      'reverse' => ['reversar recepción de compra', 'reverse'] }.each do |descripcion, (nombre, metodo)|
      accion = Accion.find_or_create_by!(descripcion: descripcion, metodo: metodo) do |a|
        a.assign_attributes(nombre: nombre, mostrar_front: true)
      end
      vinculacion = PermisoAccion.find_or_create_by!(permiso_id: permiso.id, accion_id: accion.id)
      RolPermisoAccion.find_or_create_by!(role_id: administrador.id, permiso_accion_id: vinculacion.id) if administrador
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Los permisos pueden haber sido asignados a otros roles.'
  end
end
