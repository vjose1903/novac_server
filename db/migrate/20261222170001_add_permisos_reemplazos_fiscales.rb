class AddPermisosReemplazosFiscales < ActiveRecord::Migration[7.2]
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
    admin = Role.find_by(key: 'admin') || Role.find_by(nombre: 'Administrador')
    { 'configuracion_reemplazo_fiscal_electronico' => ['política de reemplazo fiscal', %w[read_all create]],
      'reemplazo_fiscal_electronico' => ['reemplazo fiscal electrónico', %w[read_all create]] }.each do |key, (nombre, acciones)|
      permiso = Permiso.find_or_create_by!(descripcion: key) do |p|
        p.assign_attributes(nombre: nombre, controlador: key.start_with?('configuracion') ? 'ConfiguracionesReemplazoFiscalElectronico' : 'ReemplazosFiscalesElectronicos', mostrar_front: true)
      end
      acciones.each do |codigo|
        accion = Accion.find_or_create_by!(descripcion: codigo, metodo: codigo == 'read_all' ? 'index' : 'create') do |a|
          a.assign_attributes(nombre: codigo == 'read_all' ? 'ver todos' : 'crear', mostrar_front: true)
        end
        vinculo = PermisoAccion.find_or_create_by!(permiso_id: permiso.id, accion_id: accion.id)
        RolPermisoAccion.find_or_create_by!(role_id: admin.id, permiso_accion_id: vinculo.id) if admin
      end
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Los permisos pueden estar asignados a otros roles.'
  end
end
