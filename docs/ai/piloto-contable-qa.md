# Piloto contable sintético

Desde la raíz del backend, con Docker y OpenSSL disponibles:

```sh
./scripts/contabilidad/piloto_qa.sh
```

El script requiere las imágenes locales `novac-server-agrodemi-dev:latest` y `postgres:18.6`. Se pueden seleccionar otras imágenes locales compatibles con `NOVAC_QA_RAILS_IMAGE` y `NOVAC_QA_POSTGRES_IMAGE`. No descarga imágenes. Crea una red interna sin puertos publicados y PostgreSQL en memoria, prepara una base vacía de nombre aleatorio y ejecuta el piloto con el repositorio montado en lectura. Al terminar elimina los contenedores y la red que creó. Requiere espacio temporal suficiente para PostgreSQL y las imágenes existentes.

El preparador comprueba entorno Rails, usuario, nombre y dirección del servidor y se niega a sobrescribir una base con tablas. El piloto usa datos sintéticos y activa solo la capacidad de revaluación de su proceso aislado. Comprueba apertura y liquidación de auxiliares, venta/compra, conciliación bancaria y FX, evidencia fiscal, estados y cierres y reaperturas. El resultado esperado termina con `0 failures, 0 errors, 0 skips`.

La ruta real de migraciones se valida por separado en una base nueva y en una copia sintética del esquema ADM. Para instalaciones existentes, seguir [la guía de adopción](../adopcion-migraciones-contables.md): la evidencia y las aprobaciones humanas son obligatorias. El piloto no habilita producción ni sustituye la aceptación del contador.
