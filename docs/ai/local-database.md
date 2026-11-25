# Base de datos local (LOCAL)

Esta guía identifica la base de datos que usa la aplicación local y cómo conectarse a ella desde Docker. Consultarla directamente antes de buscar de nuevo el nombre del contenedor o de la base.

## Qué significa `LOCAL`

El frontend local usa `Environment.environment = 'LOCAL'` y llama a `http://localhost:9090`. El proxy de Docker dirige esa URL al backend `agrodemi-dev`; no existe una base PostgreSQL llamada `LOCAL`.

La configuración activa del backend es:

- Contenedor Rails: `agrodemi-dev`
- Contenedor PostgreSQL: `db-dev`
- Variable `ALMACEN`: `ADM`
- `RAILS_ENV`: `development`
- Nombre real de la base: **`ADM_development`**
- Usuario PostgreSQL: `novacSystem`
- Puerto publicado del PostgreSQL: `localhost:9731` (interno Docker: `5432`)

`novacSystem` también aparece como nombre de una base PostgreSQL en ese contenedor, pero no es la base activa de Rails. Usar `ADM_development`.

## Conexión directa

Desde el host, la forma preferida es ejecutar `psql` dentro del contenedor:

```sh
docker exec -it db-dev psql -U novacSystem -d ADM_development
```

Una consulta puntual se puede ejecutar así:

```sh
docker exec db-dev psql -U novacSystem -d ADM_development -c "SELECT current_database();"
```

También se puede abrir una consola Rails en el backend:

```sh
docker exec -it agrodemi-dev bundle exec rails console
```

El archivo `config/database.yml` deriva la base de desarrollo como `<ALMACEN>_development`; `docker-compose.yml` define `ALMACEN=ADM` y conecta Rails al servicio `db-dev`.

## Comprobación rápida antes de consultar o cambiar datos

```sh
docker context show
docker ps --format 'table {{.Names}}\t{{.Status}}'
docker exec agrodemi-dev sh -lc 'printf "ALMACEN=%s RAILS_ENV=%s\\n" "$ALMACEN" "$RAILS_ENV"'
docker exec db-dev psql -U novacSystem -d ADM_development -Atc "SELECT current_database();"
```

El contexto esperado en esta máquina es `desktop-linux`, y la última consulta debe imprimir `ADM_development`. Si el contenedor, `ALMACEN` o contexto no coinciden, detenerse y localizar el entorno correcto; no asumir que otro contenedor o base con nombre parecido es el local.

## Tablas del catálogo contable

Las tablas principales para revisar el catálogo y sus relaciones son:

- `grupos_de_cuentas`
- `cuentas_contables`
- `configuraciones_entidades_cuentas`
- `categorias_entidades_contables`
- `entidad_cuentas_contables`
- `tipo_articulo_cuentas_contables`
- `detalles_asientos_contables`, `cabezas_asientos_contables` y `cierre_cuentas`

Antes de borrar cuentas, inspeccionar las claves foráneas en la base actual. Entre otras, las cuentas tienen jerarquía propia y son referenciadas por configuraciones, categorías, entidades y asientos; por eso no se deben borrar con un `TRUNCATE` improvisado.

Las escrituras y borrados requieren una petición explícita del usuario. Confirmar primero `ADM_development`, revisar conteos y relaciones afectadas, usar una transacción y comprobar los datos al terminar. No borrar la base completa ni los registros generales de negocio cuando la petición se limita al catálogo contable.
