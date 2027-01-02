# Aster Hub: instalación y mantenimiento

Aster Hub es el servidor de Aster para empresas. Lo instalas tú, en tu máquina. Guarda las claves de los proveedores de modelos, decide quién puede usar qué, pone límites de gasto y reparte la política de la empresa a cada Mac.

Es un solo programa de Node.js, sin dependencias, con una base de datos SQLite en un archivo. Nunca guarda lo que se escribe a los modelos ni lo que responden: solo quién, qué modelo, cuántos tokens, cuánto costó y cuánto tardó.

## Qué necesitas

- Una máquina Linux con Docker y Docker Compose. Con 1 CPU y 512 MB de memoria basta para empezar.
- Un nombre de dominio que apunte a ella, como `hub.empresa.com`, y los puertos 80 y 443 abiertos.
- La clave de API de al menos un proveedor.

## Instalar con Docker

1. Copia la carpeta `services/hub` a la máquina y entra en ella.
2. Prepara la configuración y crea la clave maestra:

   ```sh
   cp .env.example .env && chmod 600 .env
   docker compose build hub
   docker run --rm aster-hub:1.0.0 node server.mjs --generate-key
   ```

3. En `.env`, escribe la clave en `HUB_MASTER_KEY`, tu dirección en `HUB_PUBLIC_URL` (`https://hub.empresa.com`) y el nombre en `HUB_DOMAIN` (`hub.empresa.com`).

   **Guarda la clave maestra también fuera del servidor**, por ejemplo en el gestor de contraseñas de la empresa. Cifra las claves de los proveedores. Sin ella, una copia de seguridad no se puede abrir.

4. Crea la primera persona, que será propietaria:

   ```sh
   docker compose run --rm --no-deps hub node server.mjs --setup \
     --email tu@empresa.com --name "Tu nombre" --company "Tu empresa"
   ```

   Escribe un enlace que sirve una vez. Todavía no lo abras.

5. Arranca y abre el enlace. Elegirás contraseña y guardarás un segundo factor y diez códigos de recuperación.

   ```sh
   docker compose up -d
   docker compose ps      # hub debe aparecer como «healthy»
   ```

`compose.yaml` pone delante Caddy, que consigue y renueva el certificado. El contenedor del Hub funciona sin permisos de administrador y con el disco en solo lectura, salvo `/data`.

### Con otro proxy

Quita el servicio `proxy` y publica el puerto del Hub solo en la propia máquina (`ports: ["127.0.0.1:8080:8080"]`). El proxy debe pasar las respuestas sin acumularlas y esperar respuestas largas. En nginx:

```nginx
location / {
    proxy_pass http://127.0.0.1:8080;
    proxy_http_version 1.1;
    proxy_set_header Connection "";
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_buffering off;
    proxy_read_timeout 600s;
    client_max_body_size 32m;
}
```

Escribe en `HUB_TRUSTED_PROXIES` la dirección desde la que llega ese proxy. Sin eso, el Hub cree que todas las personas vienen de la misma dirección, y los intentos fallidos de una frenan a las demás. No pongas direcciones que no sean de tu proxy: cualquiera desde ellas podría fingir su origen.

### Sin Docker

Con Node.js 22.13 o posterior: exporta las variables de `.env.example` y ejecuta `node server.mjs`. Usa un usuario sin privilegios y un servicio que lo reinicie si se para, como systemd.

## Primeros pasos en el panel

El panel está en la dirección del Hub, en español o inglés.

1. **Conexiones.** Elige el proveedor y pega la clave. El Hub la cifra, no la vuelve a mostrar y trae la lista de modelos. Los precios vienen incluidos o del proveedor; si falta alguno, escríbelo tú. Una conexión puede ser para toda la empresa o para algunos equipos.
2. **Personas y equipos.** Al añadir a alguien, el panel da un enlace y un código que sirven una vez. Envíaselos por un canal seguro. En el Mac se abre el enlace, o se escribe el código en Ajustes → Empresa.
3. **Política.** Qué modelos, apps y webs se permiten, qué puede hacer Lumi y qué se pregunta siempre. Un equipo puede tener reglas propias, que solo pueden ser más estrictas que las de la empresa. Los Mac la aplican en unos minutos.
4. **Presupuestos y uso.** Un límite de gasto al mes para la empresa, cada equipo o cada persona. El Hub aparta el coste máximo de cada petición antes de enviarla, así que muchas a la vez no se saltan el límite. Avisa al 80 % y al 100 %.

### Quién puede hacer qué

| Permiso | Puede |
|---|---|
| Miembro | Usar los modelos desde su Mac. No entra en el panel. |
| Auditoría | Ver todo el panel y exportar. No cambia nada. |
| Administración | Además, gestionar personas (menos administradores y propietarios), equipos, conexiones, política y límites. |
| Propiedad | Además, administradores y propietarios, ajustes, acceso con cuenta de empresa y destinos. |

Si alguien pierde el acceso, crea un enlace nuevo desde su ficha. Si lo pierde la única persona propietaria, repite `--setup` con su correo desde el servidor.

### Servidores de modelos dentro de tu red

El Hub no se conecta a direcciones privadas, para que nadie lo use como puerta a tu red. Permite las que necesites con `HUB_PRIVATE_HOSTS`, por nombre o por rango: `HUB_PRIVATE_HOSTS=ollama.interno,10.0.8.0/24`. Solo esas pueden usar `http`. Los encargos de Lumi nunca leen direcciones privadas, ni siquiera estas.

## Entrar con la cuenta de la empresa (SSO)

Funciona con cualquier proveedor de OpenID Connect. En él, crea una aplicación web con esta dirección de vuelta:

```
https://hub.empresa.com/v1/sso/callback
```

Después, en **Ajustes → Acceso con cuenta de empresa**, escribe el emisor, el ID de cliente y el secreto.

| Proveedor | Emisor | Ten en cuenta |
|---|---|---|
| Google Workspace | `https://accounts.google.com` | Escribe tu dominio en «Dominios permitidos»: Google acepta cualquier cuenta, también las que no son de tu empresa. |
| Microsoft Entra | `https://login.microsoftonline.com/ID-DEL-INQUILINO/v2.0` | Entra no confirma los correos. Marca «Dar por buenos los correos sin verificar» y usa el ID de tu inquilino, nunca `common`. |
| Okta | `https://empresa.okta.com` | Si usas un servidor de autorización propio, su dirección completa. |
| Keycloak | `https://id.empresa.com/realms/NOMBRE` | Si está dentro de tu red, añádelo a `HUB_PRIVATE_HOSTS`. |

- **Altas.** Por defecto solo entra quien ya está en «Personas». Con «Crear la cuenta al entrar por primera vez», también cualquiera de los dominios permitidos, como miembro.
- **Equipos.** Si tu proveedor envía los grupos, relaciónalos con equipos, uno por línea: `grupo = equipo`. En Entra, el grupo es su identificador.
- **Bajas.** Quitar a alguien en tu proveedor le impide volver a entrar, pero no corta los Mac ya conectados. Desactiva a esa persona en el panel: su acceso se corta al momento.

La contraseña y las llaves de acceso siguen funcionando, para que un fallo del proveedor no te deje fuera.

## Copias de seguridad

Todo está en un archivo, pero no lo copies a mano con el Hub en marcha. Pide una copia completa:

```sh
docker compose exec hub node server.mjs --backup /data/copia.sqlite
docker compose cp hub:/data/copia.sqlite ./hub-$(date +%F).sqlite
```

Hazlo cada noche con cron y lleva el archivo a otra máquina. Contiene nombres, correos, uso y auditoría: guárdalo cifrado. Las claves de los proveedores van dentro, cifradas con la clave maestra. **Guarda la clave maestra en un sitio distinto de las copias.**

### Restaurar

Pon la copia en una carpeta nueva. Así la base de datos anterior no se toca y puedes volver atrás.

```sh
docker compose stop hub
docker compose run --rm -T --no-deps hub \
  sh -c 'mkdir -p /data/restaurada && cat > /data/restaurada/hub.sqlite' < hub-2027-01-05.sqlite
echo 'HUB_DATA_DIR=/data/restaurada' >> .env
docker compose up -d
docker compose exec hub node server.mjs --verify-audit
```

Necesitas la misma `HUB_MASTER_KEY`. Los Mac siguen conectados. Lo que cambió después de la copia se pierde, así que revisa la política, los límites y las personas desactivadas. Prueba una restauración antes de necesitarla.

## Mantenimiento

**Actualizar.** Haz una copia, cambia los archivos de `services/hub` por los nuevos y ejecuta `docker compose up -d --build`. La base de datos se adapta sola al arrancar. Una versión anterior no abre una base de datos más nueva: para volver, restaura la copia.

**Cambiar la clave maestra.** Haz una copia. En `.env`, pasa la clave actual a `HUB_MASTER_KEY_PREVIOUS` y escribe la nueva en `HUB_MASTER_KEY`. Después:

```sh
docker compose up -d
docker compose exec hub node server.mjs --rotate-key
```

Cuando termine, borra `HUB_MASTER_KEY_PREVIOUS` y repite `docker compose up -d`. Las copias antiguas siguen necesitando la clave antigua. La clave que firma la política no cambia, así que nadie tiene que volver a darse de alta.

**Comprobar la auditoría.** Cada entrada va encadenada a la anterior con una clave del Hub, así que cambiar o borrar una se nota. Compruébalo desde el panel o con `--verify-audit`. Quien controle a la vez el servidor y la clave maestra podría rehacer la cadena: para tener una prueba fuera de su alcance, envía la auditoría a otro sistema.

**Vigilar.**

- `GET /healthz`: el proceso responde. `GET /readyz`: además, la base de datos funciona. Ninguna pide acceso.
- `GET /metrics`: formato Prometheus, con `Authorization: Bearer` y el valor de `HUB_METRICS_TOKEN`. Incluye peticiones, errores, tiempos, tokens y coste. Sin esa variable no existe.
- El registro sale por la salida estándar en JSON, una línea por petición, sin contenido ni claves.

**Parar.** El Hub deja terminar las respuestas en curso hasta `HUB_SHUTDOWN_SECONDS`. Si se corta de golpe, al volver cobra al presupuesto el coste previsto de lo que quedó a medias.

## Enviar la auditoría y los avisos a otro sistema

En **Ajustes** puedes añadir destinos: tu SIEM, un canal de avisos o un programa propio. Cada envío es un `POST` en JSON con estas cabeceras:

```
X-Aster-Event: audit.events | budget.alert | test
X-Aster-Signature: t=1798794000,v1=9f86d081…
```

`v1` es HMAC-SHA256 en hexadecimal de `t`, un punto y el cuerpo exacto, con el secreto que el panel muestra al crear el destino. Rechaza los envíos con firma distinta o con `t` de hace más de cinco minutos. Si tu sistema no responde con 2xx, el Hub lo reintenta entre un minuto y seis horas después, sin perder nada. Un envío puede llegar dos veces: usa el `id` de cada entrada para no repetirla.

## Encargos de Lumi en el Hub

Un encargo guardado en el Hub sigue funcionando con el Mac apagado. Cada persona lo decide en Aster, en **Encargos**, con **Seguir con el Mac apagado**; aparece en todos sus Mac y se puede devolver a uno cuando quiera. Lo que encuentra llega a **Hoy** con las reglas de avisos de siempre, en la siguiente conexión de Aster (cada 15 minutos como mucho, con 5 de margen). Lee páginas web públicas, RSS y Atom, y avisa solo de lo nuevo. En **Ajustes**, elige un modelo pequeño para que decida si algo importa; su gasto cuenta en el presupuesto de cada persona. Sin modelo, avisa de cualquier cambio.

## Rendimiento medido

Con `npm run bench`, en una máquina de 4 núcleos compartida, con todo en local y un proveedor simulado:

| | Directo | A través del Hub |
|---|---|---|
| Primer byte, de una en una (p50 / p95) | 0,2 / 0,3 ms | 1,0 / 1,4 ms |
| Primer byte, 16 a la vez (p50 / p95) | 1,3 / 3,6 ms | 12,5 / 19,5 ms |
| 200 respuestas en streaming a la vez, de 2 s (p95) | 2.135 ms | 2.312 ms |

Memoria: 60 MB en reposo y 88 MB con las 200 a la vez.

## Límites

- Un Hub es un proceso y una empresa. No se reparte entre varias máquinas; si se para, los Mac conservan su política y usan lo que ella permita, pero no los modelos de la empresa.
- El gasto se calcula con los precios que conoce el Hub. Solo cuenta aparte las búsquedas web; otras herramientas que cobre el proveedor no aparecen. La factura del proveedor es la que vale.
- Cerca del límite, una sola petición puede pasar con su coste esperado y excederlo un poco.
- Quien controla el servidor puede ver las peticiones al pasar, aunque no se guarden.
- La ocultación de datos personales ocurre en el Mac, no en el Hub.
- El Hub se conecta directamente a los proveedores: no admite un proxy de salida.
- Lumi en el Hub no usa conectores MCP ni páginas que pidan acceso.
