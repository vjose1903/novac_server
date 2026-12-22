class CreatePresentacionesFiscales < ActiveRecord::Migration[7.2]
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
    create_table :presentaciones_fiscales do |t|
      t.references :declaracion_fiscal, null: false, foreign_key: { to_table: :declaraciones_fiscales }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :formato, null: false
      t.date :fecha_presentacion, null: false
      t.string :referencia, null: false
      t.string :huella_declaracion, null: false
      t.string :huella_archivo, null: false
      t.binary :archivo, null: false
      t.string :huella_acuse, null: false
      t.binary :acuse_pdf, null: false
      t.timestamps
    end
    add_index :presentaciones_fiscales, [:declaracion_fiscal_id, :formato], unique: true, name: 'idx_presentacion_fiscal_version_formato'
    add_check_constraint :presentaciones_fiscales, "formato IN ('606', '607')", name: 'presentacion_fiscal_formato'

    permiso = Permiso.find_or_create_by!(descripcion: 'declaracion_fiscal') do |p|
      p.assign_attributes(nombre: 'declaraciones fiscales', controlador: 'DeclaracionesFiscales', mostrar_front: true)
    end
    admin = Role.find_by(key: 'admin') || Role.find_by(nombre: 'Administrador')
    { 'presentar' => 'registrar presentación externa', 'acuse' => 'consultar acuse externo' }.each do |key, nombre|
      accion = Accion.find_or_create_by!(descripcion: key, metodo: key == 'presentar' ? 'registrar_presentacion' : 'acuse') do |a|
        a.assign_attributes(nombre: nombre, mostrar_front: true)
      end
      vinculo = PermisoAccion.find_or_create_by!(permiso_id: permiso.id, accion_id: accion.id)
      RolPermisoAccion.find_or_create_by!(role_id: admin.id, permiso_accion_id: vinculo.id) if admin
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, 'Las presentaciones son evidencia fiscal histórica.'
  end
end
