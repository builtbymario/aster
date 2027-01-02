# Aster Hub

El servidor propio para empresas que usan Aster: personas y equipos, claves de los proveedores en un solo sitio, límites de gasto, política firmada, auditoría y encargos de Lumi que siguen con los Mac apagados.

- Instalarlo y mantenerlo: [docs/hub.md](../../docs/hub.md)
- API para el Mac y para el panel: [docs/hub-api.md](../../docs/hub-api.md)

Node.js 22.13 o posterior, sin dependencias.

```sh
export HUB_MASTER_KEY="$(node server.mjs --generate-key)"
npm start            # http://localhost:8080
npm test             # sin red, en segundos
npm run bench        # lo que añade a cada petición y su memoria
npm run prices       # actualiza data/prices.json con los precios públicos
```

`src` está dividido por tema: `core` (configuración, base de datos, cifrado), `http`, `identity`, `providers`, `gateway`, `company` (política, auditoría, avisos), `lumi` y `admin`. `web` es el panel, sin paso de compilación. `testing/record.mjs` graba las respuestas con las que se prueba el cliente del Mac: ejecútalo si cambias la API de dispositivos.
