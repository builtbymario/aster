# API de Aster Hub (v1)

Contrato entre las apps y el Hub. JSON en UTF-8, fechas ISO 8601 UTC, errores `{"error":{"code","message","retry_after"?}}`. Los códigos son los de `AsterError.Code` en `snake_case`. Autenticación de dispositivos: `Authorization: Bearer <token>`; en las rutas compatibles con Anthropic se acepta el mismo token en `x-api-key`.

## Alta

- `GET /v1/info` → `{name, version, sso: bool, enrollment: ["code","sso"]}`. Pública.
- `POST /v1/enroll` `{code, device:{name, platform, app_version}}` → `{token, expires, user:{id,name,email,team}, organization:{id,name}, policy_key}`. El código es de un solo uso y caduca. `policy_key`: clave pública Ed25519 (base64) con la que se firma la política.
- `GET /v1/sso/start?redirect=aster://enroll` → OIDC (PKCE) → vuelve a `aster://enroll?hub=…&code=…`; ese código se canjea en `/v1/enroll`.
- `POST /v1/token/refresh` → `{token, expires}` y revoca el anterior tras 5 minutos. `POST /v1/signout`.

## Política

- `GET /v1/policy` (admite `If-None-Match`) → `{policy: ManagedPolicy, issued, expires, signature}`. `signature`: Ed25519 en base64 sobre los bytes UTF-8 de `payload`, que también se devuelve como cadena; el cliente verifica `payload` y decodifica la política desde él. Tras `expires` sin conexión se mantiene la última política válida, nunca una más laxa.

## Modelos (compatibles)

- `GET /v1/models` → lista al estilo OpenAI; cada elemento añade `aster:{name, vendor, context, max_output, capabilities:["tools","vision","reasoning","web_search","structured_output","files","audio"], pricing:{input,output,cached_input,cache_write}|null, local:bool}`. `id` es `conexión/modelo`. Solo los que la política permite a ese usuario.
- `POST /v1/chat/completions`, `POST /v1/responses`, `POST /v1/messages`: se reenvían al proveedor con la clave de la empresa, en streaming, sin guardar el contenido. Cabeceras opcionales `x-aster-feature`, `x-aster-project`. Se comprueban política, presupuesto y límite antes de enviar.
- `GET /v1/quota` → `{plan, windows:[{label, used, resets}], balance}` con el presupuesto mensual del usuario y de su equipo.

## Auditoría y uso

- `POST /v1/audit` `{events:[{id, date, action, actor, target, outcome, detail}]}` → `{accepted}`. Idempotente por `id`. Hasta 500 por petición.
- El Hub registra por su cuenta cada petición a modelos: quién, modelo, tokens, coste y duración; nunca el contenido.

## Lumi en el Hub

Para encargos que deben seguir con el Mac apagado (solo con fuentes que el Hub alcanza: web y conectores MCP HTTP de la empresa).

- `GET|POST /v1/responsibilities`, `PATCH|DELETE /v1/responsibilities/{id}`, `POST /v1/responsibilities/{id}/run`.
- `GET /v1/feed?since=` → tarjetas (`FeedCard`), `POST /v1/feed/{id}` `{state}`.

## Administración

Panel en `/` y API en `/admin/v1/*` con sesión y rol (`owner`, `admin`, `auditor`): usuarios, equipos, invitaciones, conexiones a proveedores (la clave se cifra y no se vuelve a mostrar), política, presupuestos, uso y coste, auditoría (verificar cadena, exportar JSONL/CSV) y ajustes. `GET /healthz`, `GET /readyz`, `GET /metrics` (Prometheus, con token).
