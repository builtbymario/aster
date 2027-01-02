# API de Aster Hub (v1)

Contrato entre las apps y el Hub. JSON en UTF-8, fechas ISO 8601 UTC, errores `{"error":{"code","message","retry_after"?}}`. Los códigos son los de `AsterError.Code` en `snake_case`. Autenticación de dispositivos: `Authorization: Bearer <token>`; en las rutas compatibles con Anthropic se acepta el mismo token en `x-api-key`. Los mensajes salen en español o en inglés según `Accept-Language`.

En las rutas de modelos, los errores llevan además `type: "error"` y `error.type`, que es lo que leen los SDK. Si el fallo llega con la respuesta ya empezada, viaja como un evento `error` dentro del stream. `Retry-After` acompaña a los errores cuya espera se conoce. `testing/record.mjs` graba respuestas reales del Hub en `Tests/AsterPolicyTests/HubAnswers.swift`, y el cliente del Mac se prueba con ellas.

## Alta

- `GET /v1/info` → `{name, version, sso: bool, enrollment: ["code","sso"]}`. Pública.
- `POST /v1/enroll` `{code, device:{name, platform, app_version}}` → `{token, expires, user:{id,name,email,team}, organization:{id,name}, policy_key}`. El código es de un solo uso y caduca. `team` es el nombre del equipo o `null`. `policy_key`: clave pública Ed25519 (los 32 bytes en base64) con la que se firma la política.
- `GET /v1/sso/start?redirect=aster://enroll` → OIDC (PKCE) → vuelve a `aster://enroll?hub=…&code=…`; ese código se canjea en `/v1/enroll`. Opcional y recomendado: `challenge` (SHA-256 en base64url de un secreto que crea la app) al empezar y `verifier` (el secreto, de 43 a 128 caracteres) en `/v1/enroll`; así otra app que intercepte el enlace no puede usar el código.
- `POST /v1/token/refresh` → `{token, expires}` y revoca el anterior tras 5 minutos. `POST /v1/signout`.

## Política

- `GET /v1/policy` (admite `If-None-Match`) → `{policy: ManagedPolicy, issued, expires, version, payload, signature}`. `signature`: Ed25519 en base64 sobre los bytes UTF-8 de `payload`, que también se devuelve como cadena; el cliente verifica `payload` y decodifica la política desde él. `payload` contiene `{policy, issued, expires, version, user, organization:{id,name}}`: el cliente rechaza el de otra persona u organización y cualquier `version` menor que la que ya tiene. `version` solo crece, también al reiniciar el Hub o restaurar una copia. Caduca a los 7 días y se renueva cada día. Las listas de patrones no distinguen mayúsculas. Tras `expires` sin conexión se mantiene la última política válida, nunca una más laxa.

## Modelos (compatibles)

- `GET /v1/models` → lista al estilo OpenAI; cada elemento añade `aster:{name, vendor, connection, context, max_output, capabilities:["tools","vision","reasoning","web_search","structured_output","files","audio"], pricing:{input,output,cached_input,cache_write}|null, apis:["chat","responses","messages"], local:bool}`. Precios en dólares por millón de tokens; `null` si se desconocen. `apis` dice qué rutas acepta ese modelo. `id` es `conexión/modelo`. Solo los que la política permite a ese usuario.
- `POST /v1/chat/completions`, `POST /v1/responses`, `POST /v1/messages`: se reenvían al proveedor con la clave de la empresa, en streaming, sin guardar el contenido. Cabeceras opcionales `x-aster-feature`, `x-aster-project`. Se comprueban política, presupuesto y límite antes de enviar. Si la app se desconecta, el Hub corta la petición al proveedor y cobra lo consumido.
- `GET /v1/quota` → `{plan, windows:[{label, used, resets}], balance}` con el presupuesto mensual del usuario y de su equipo. `used` va de 0 a 1; `balance` son los dólares que le quedan, o `null` si no tiene límite propio.

## Auditoría y uso

- `POST /v1/audit` `{events:[{id, date, action, actor, target, outcome, detail}]}` → `{accepted, duplicates}`. Idempotente por `id`, que es propio de cada persona. Hasta 500 por petición.
- El Hub registra por su cuenta cada petición a modelos: quién, modelo, tokens, coste y duración; nunca el contenido.

## Lumi en el Hub

Para encargos que deben seguir con el Mac apagado (solo con páginas web, RSS y Atom públicos, sin acceso).

- `GET /v1/responsibilities` → `{responsibilities:[Responsibility]}`. `POST /v1/responsibilities` y `PATCH /v1/responsibilities/{id}` reciben un `Responsibility` y lo devuelven guardado. `DELETE /v1/responsibilities/{id}` y `POST /v1/responsibilities/{id}/run` → `{}`.
- El Hub añade `sources` (las direcciones que mira: las de `sources` o, si no hay, las que aparezcan en `brief`) y `problem` (por qué falló la última vez). Sin ninguna dirección responde `invalid_input`; con un disparador `signal` que no sea `web`, `unsupported`.
- `GET /v1/feed?since=` → `{cards:[FeedCard]}`, las cambiadas después de `since`, hasta 500 y de la más antigua a la más nueva. `POST /v1/feed/{id}` `{state: open|done|dismissed}` → `{}`.

## Administración

Panel en `/` y API en `/admin/v1/*`, con sesión en una cookie `HttpOnly` y `SameSite=Strict`. Todo cambio exige la cabecera `x-aster-csrf` con el valor que da `GET /session`. Cada ruta pide un permiso mínimo y cada cambio queda en la auditoría.

| Permiso | Rutas |
|---|---|
| Ninguno | `GET /start`, `POST /login`, `/login/code`, `/login/passkey/start`, `/login/passkey`, `GET /login/sso`, `POST /welcome`, `/welcome/finish` |
| Propio | `GET /session`, `POST /logout`, `GET /account`, `DELETE /account/sessions/{id}`, `POST /account/password`, `/account/passkeys/start`, `/account/passkeys`, `DELETE /account/passkeys/{id}` |
| `auditor` | `GET /overview`, `/users`, `/users/{id}`, `/teams`, `/connections`, `/connections/{id}/models`, `/policy/{ámbito}`, `/budgets`, `/usage`, `/usage/export`, `/audit`, `/audit/export`, `/responsibilities`, `/settings`; `POST /audit/verify` |
| `admin` | `POST /users`, `PATCH\|DELETE /users/{id}`, `POST /users/{id}/code`, `/users/{id}/link`, `DELETE /devices/{id}`, `POST /teams`, `PATCH\|DELETE /teams/{id}`, `POST /connections`, `PATCH\|DELETE /connections/{id}`, `POST /connections/{id}/sync`, `/connections/{id}/models`, `PATCH\|DELETE /connections/{id}/models/{modelo}`, `PUT /policy/{ámbito}`, `PUT /budgets/{ámbito}/{destino}`, `PATCH /responsibilities/{id}` |
| `owner` | `PATCH /settings`, `PUT /settings/sso`, `POST /webhooks`, `PATCH\|DELETE /webhooks/{id}`, `POST /webhooks/{id}/test`; crear, cambiar o quitar administradores y propietarios |

El ámbito de la política es `company` o el identificador de un equipo. `PUT /policy` lleva en `base` la versión que se editaba y responde 409 si alguien la cambió antes. Las claves de los proveedores se cifran y ninguna ruta las devuelve.

`GET /healthz`, `GET /readyz` y `GET /metrics` (Prometheus, con `Authorization: Bearer`): ver [hub.md](hub.md).
