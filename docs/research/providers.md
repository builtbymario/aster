# Providers: APIs, plan quotas, on-device models, catalog

Checked against official pages on **2026-12-31 (UTC)**. Every claim links its source. **UNVERIFIED** means no official page confirming it was opened; do not hard-code it without a live test. **SECONDARY** means a third party reported it. No live API call was made with a key: shapes come from documentation.

Policies and model IDs move fast. Fetch models at runtime and re-read Part B before each release.

**Decisions this document supports**

1. Implement five wire protocols: Anthropic Messages, OpenAI Responses, OpenAI Chat Completions, Gemini Interactions, Ollama native (discovery only). Everything else is a preset on top of these.
2. Implement one **ACP client** (JSON-RPC over stdio). It covers the plan quotas of Google, GitHub, SpaceXSI/xAI, Mistral, Kimi, Qwen, MiniMax and OpenCode with one code path.
3. Implement **Sign in with ChatGPT** as a dedicated provider. It is the only first-party program that gives a local open-source app direct inference on a consumer plan.
4. Claude plans: never offer a Claude login. Use an API key, and tell Max, Ultra and Team subscribers about their included monthly API credits.

---

## Part A. API providers

### A0. Protocol cheat sheet

| Protocol | Request | Stream end | Text delta | Tool-call delta |
|---|---|---|---|---|
| Anthropic Messages | `POST {base}/v1/messages`, `stream:true` | `event: message_stop` | `content_block_delta` → `delta.type=text_delta`, `.text` | `content_block_start` with `tool_use{id,name}`, then `input_json_delta.partial_json` |
| OpenAI Responses | `POST {base}/responses`, `stream:true` | `response.completed` (or `response.failed` / `response.incomplete`) | `response.output_text.delta` | `response.function_call_arguments.delta` / `.done` |
| OpenAI Chat | `POST {base}/chat/completions`, `stream:true` | `data: [DONE]` | `choices[0].delta.content` | `choices[0].delta.tool_calls[index].function.arguments` (accumulate by `index`) |
| Gemini Interactions | `POST /v1beta/interactions`, `stream:true` | `event: done`, `data: [DONE]` | `step.delta` → `delta.type=text` | `step.start` with `function_call{id,name}`, then `delta.type=arguments_delta` |

The Responses and Chat event names in the first two OpenAI rows follow the [OpenAI API reference](https://developers.openai.com/api/reference); the individual event pages were not opened (UNVERIFIED at field level). The others are sourced below.

Client rules that apply everywhere:

- Ignore SSE lines starting with `:`. OpenRouter sends `: OPENROUTER PROCESSING` keep-alives ([docs](https://openrouter.ai/docs/api/reference/streaming)).
- Tolerate unknown event types and unknown JSON fields.
- An HTTP 200 stream can still carry an error object. Treat only the terminal success event as success.
- On 429/503, honour `Retry-After` when present; otherwise use exponential backoff with jitter. Never retry an exhausted-quota error in a loop.
- Do not send `temperature`, `top_p` or `top_k` by default (Anthropic now rejects them, see A1).

### A1. Anthropic

Sources: [versioning](https://platform.claude.com/docs/en/api/versioning), [2026-10-21 migration](https://platform.claude.com/docs/en/api/migration-2026-10-21), [rate limits](https://platform.claude.com/docs/en/api/rate-limits), [models list](https://platform.claude.com/docs/en/api/models/list).

| Item | Value |
|---|---|
| Base | `https://api.anthropic.com` |
| Auth | `x-api-key: KEY` (`Authorization: Bearer KEY` is also accepted and is what new SDKs send) |
| Version header | `anthropic-version: 2026-10-21` (required; `2023-06-01` still works) |
| Org-scoped key | also needs `anthropic-workspace-id: wrkspc_…` |
| Chat | `POST /v1/messages` |
| Models | `GET /v1/models?limit=1000&after_id=` (default 20, max 1000; follow `has_more` / `last_id`), `GET /v1/models/{id}` |
| Key page | https://platform.claude.com/keys/api-keys |

Model object: `id`, `display_name`, `created_at`, `line` (`haiku`, `sonnet`, `opus`, `fable`, `mythos` or null), `lifecycle` (`active`, `deprecated`, `retired`), `retires_at`, `max_input_tokens` (context, nullable), `max_tokens` (max output, nullable), `capabilities`. Each capability has `.supported`: `image_input`, `pdf_input`, `structured_outputs`, `thinking.types.{enabled,adaptive,disabled}`, `effort.{low,medium,high,xhigh,max}`, `context_management`, `server_tools.web_search`. No pricing. There is no client-tools flag in the documented example, so assume tool support.

SSE order: `message_start` → (`content_block_start` → `content_block_delta`* → `content_block_stop`)* → `message_delta` (`stop_reason`, `usage`) → `message_stop`. Deltas: `text_delta`, `input_json_delta`, `thinking_delta`.

Tools: `tools[{name,description,input_schema}]`; reply with `{"type":"tool_result","tool_use_id":…,"content":…}` in the next user message. Images: `{"type":"image","source":{"type":"base64","media_type":…,"data":…}}`.

**Breaking behaviour with version `2026-10-21`:** `temperature`/`top_p`/`top_k` return 400 on every model; a `document` block directly in an assistant message returns 400; `text` with non-empty `citations` in a user message returns 400. Also handle `stop_reason: "refusal"`. Editing earlier turns invalidates their thinking blocks on newer models, so drop thinking blocks when the user edits history.

Rate headers: `retry-after` (absent on spend-cap 429s), `anthropic-ratelimit-{requests,tokens,input-tokens,output-tokens}-{limit,remaining,reset}`. `reset` is RFC 3339; `remaining` is rounded to the nearest thousand; `tokens-*` reports the most restrictive limit. No balance endpoint for an ordinary key was found.

| Model | Context / output | Input / output per 1M | Notes |
|---|---|---|---|
| `claude-fable-5-2` | 1M / 128K | $8 / $40 | most capable generally available |
| `claude-opus-5-6` | 1M / 128K | $4 / $20 | recommended default; thinking always on (omit `thinking`); effort default `medium`; forced `tool_choice` returns 400 |
| `claude-sonnet-5-6` | see `/v1/models` | $2 / $10 | |
| `claude-haiku-5-5` | see `/v1/models` | $0.10 / $0.50 up to 100K prompt, $0.50 / $2.50 above | fast tasks |

Effort: `output_config: {"effort":"low|medium|high|xhigh|max"}`. Visible reasoning: `thinking: {"type":"adaptive","display":"summarized"}` where the model allows it. Opus 4.5 retires 2027-01-22.

### A2. OpenAI

Sources: [models list](https://developers.openai.com/api/reference/resources/models/methods/list), [rate limits](https://platform.openai.com/docs/guides/rate-limits).

| Item | Value |
|---|---|
| Base | `https://api.openai.com/v1` |
| Auth | `Authorization: Bearer KEY` |
| Chat | `POST /responses` (primary), `POST /chat/completions` |
| Models | `GET /models?after=&limit=` |
| Key page | https://platform.openai.com/api-keys (UNVERIFIED URL) |

List shape: `{object:"list", first_id, last_id, has_more, data:[{id, object, created, owned_by, shutdown_date}]}`. No context, price or capability fields, so join with the catalog in Part D. Example IDs: `gpt-6.3-astra`, `gpt-6.2-sol`, `gpt-6-luna`.

Rate headers: `x-ratelimit-{limit,remaining,reset}-{requests,tokens}` (reset is a duration such as `6m0s`), `x-ratelimit-{limit,remaining,reset}-project-tokens`, `Retry-After`, `retry-after-ms`. 503 `server_is_overloaded` is retryable. No ordinary-key balance endpoint was found.

### A3. Google Gemini (AI Studio)

Sources: [Interactions overview](https://aistudio.google.com/docs/interactions-overview), [streaming](https://aistudio.google.com/docs/streaming), [generateContent](https://ai.google.dev/api/generate-content), [models](https://ai.google.dev/api/models), [OpenAI compatibility](https://ai.google.dev/gemini-api/docs/openai), [keys](https://ai.google.dev/gemini-api/docs/api-key), [rate limits](https://ai.google.dev/gemini-api/docs/rate-limits).

**The recommended protocol changed.** "As of June 2026, it is Generally Available and the recommended interface for all new projects. While it is now considered legacy, the original `generateContent` API remains fully supported." New capabilities will launch on Interactions.

| Item | Value |
|---|---|
| Base | `https://generativelanguage.googleapis.com` |
| Auth | `x-goog-api-key: KEY` |
| Chat (recommended) | `POST /v1beta/interactions` |
| Chat (legacy) | `POST /v1beta/models/{model}:generateContent`, `:streamGenerateContent` (`?alt=sse` for SSE: SECONDARY) |
| OpenAI-compatible | base `/v1beta/openai/`, Bearer key |
| Models | `GET /v1beta/models` (`pageSize`, `pageToken`) |
| Key page | https://aistudio.google.com/apikey |

**Set `store:false`.** Interactions are stored by default: 55 days on paid projects, 1 day on free ones. `store:false` rules out `previous_interaction_id` and `background`, so send the full history as steps.

```http
POST /v1beta/interactions
{"model":"gemini-helium","input":"…","stream":true,"store":false,
 "tools":[{"type":"function","name":"get_weather","description":"…","parameters":{…JSON Schema…}}]}
```

Stream events: `interaction.created`, `interaction.status_update`, `step.start{index, step.type}`, `step.delta{index, delta}`, `step.stop`, `interaction.completed{interaction.usage}`, `error{error.message, error.code}`, then `done`. Step types: `model_output` (deltas `text`, `image`, `audio`), `thought` (`thought_signature`, `thought_summary`), `function_call` (`arguments_delta.arguments`, a partial JSON string). When the status is `requires_action`, reply with `{"type":"function_result","name":…,"call_id":<step.id>,"result":[{"type":"text","text":…}]}`. Image input: `{"type":"image","data":<base64>,"mime_type":"image/jpeg"}`. Usage: `total_input_tokens`, `total_output_tokens`, `total_thought_tokens`, `total_cached_tokens`.

Model object: `name` (`models/…`), `baseModelId`, `version`, `displayName`, `description`, `inputTokenLimit`, `outputTokenLimit`, `supportedGenerationMethods[]`, `thinking`, `temperature`, `maxTemperature`, `topP`, `topK`. No price or vision field. Current IDs: `gemini-4-carbon`, `gemini-4-neon`, `gemini-helium`, `gemini-4-hydrogen`, `gemini-3.8-flash`, `gemini-3.5-flash-lite`.

Keys: new AI Studio keys are "auth keys" since 2026-05-28, and unrestricted standard keys are rejected. Do not validate by prefix.

Quota: 429 `RESOURCE_EXHAUSTED`. The rate-limit page documents no remaining-quota headers; link to https://aistudio.google.com/rate-limit instead.

### A4. xAI (now "SpaceXSI", docs at docs.grok.com)

Sources: [models](https://docs.grok.com/developers/rest-api-reference/inference/models), [rate limits](https://docs.grok.com/developers/rate-limits), [model list](https://docs.grok.com/developers/models), [enterprise hosts](https://docs.grok.com/build/enterprise).

| Item | Value |
|---|---|
| Base | `https://api.grok.com/v1` (current docs). `https://api.x.ai/v1` is still listed as the direct API-key path in the enterprise doc |
| Auth | Bearer |
| Chat | `POST /responses` (primary), `POST /chat/completions` |
| Models | `GET /models` |
| Key page | https://console.x.ai/team/default/api-keys |

Model object: `id`, `aliases`, `context_length`, `created`, `owned_by`, `prompt_text_token_price`, `cached_prompt_text_token_price`, `prompt_image_token_price`, `completion_text_token_price`, `*_long_context`, `long_context_threshold`, `capabilities.{reasoning_effort[],default_reasoning_effort}`. **Prices are integers: divide by 10,000 to get USD per 1M tokens** (20000 = $2.00). A non-zero image price implies vision, but `0` does not prove its absence.

Responses are stored for 30 days by default, so send `store:false`. Reasoning output always includes `reasoning.encrypted_content`; echo it back for multi-turn. Images: JPEG, PNG, WebP or ICO up to 25 MiB. `grok-4.7`: 500K context, $2 / $6. On 429: `retry-after`; no remaining-quota headers are documented.

### A5. Mistral

Sources: [models endpoint](https://docs.mistral.ai/api/endpoint/models), [rate limits](https://docs.mistral.ai/inference/rate-limits).

Base `https://api.mistral.ai/v1` (regional: `api.eu.mistral.ai`, `api.us.mistral.ai`), Bearer, `POST /chat/completions`, `GET /models`.

Model object: `id`, `aliases`, `name`, `description`, `max_context_length`, `max_images`, `capabilities.{completion_chat,function_calling,vision,reasoning,ocr,audio}`, `reasoning_efforts[]`, `default_model_temperature`, `deprecation`, `deprecation_replacement_model`, `type`. No price. Filter on `capabilities.completion_chat`.

Images: `{"type":"image_url","image_url":"data:image/jpeg;base64,…"}` (a string, unlike OpenAI's object). "Every response also includes x-ratelimit-\* headers"; the page does not name them, so parse any `x-ratelimit-*remaining*` generically. Keys: Mistral admin/console (exact URL UNVERIFIED).

### A6. DeepSeek

Sources: [docs](https://api-docs.deepseek.com), [list models](https://api-docs.deepseek.com/api/list-models), [balance](https://api-docs.deepseek.com/api/get-user-balance).

Base `https://api.deepseek.com` (Chat and Responses), `https://api.deepseek.com/anthropic` (Messages). Bearer. Keys: https://platform.deepseek.com/api_keys.

`GET /models` → `data[]{id, name, context_window, max_output_tokens, input_modalities, output_modalities, effort.{supported_levels,default_level}}`. **`GET /user/balance`** works with an ordinary key → `{is_available, balance_infos:[{currency,total_balance,granted_balance,topped_up_balance}]}` (amounts are strings).

`deepseek-flash` (vision) and `deepseek-v4-pro` (no vision): 1M context, 384K output. Thinking: `thinking:{"type":"enabled"}` plus `reasoning_effort`. Prices double at peak (01:00–04:00 and 06:00–10:00 UTC, Mon–Fri): flash $0.15/$0.60, pro $0.66/$1.98 off-peak.

### A7. Groq

Sources: [OpenAI compatibility](https://console.groq.com/docs/openai), [rate limits](https://console.groq.com/docs/rate-limits), [models](https://console.groq.com/docs/models).

Base `https://api.groq.com/openai/v1`, Bearer, `/chat/completions`, `/responses`, `GET /models`. Keys: https://console.groq.com/keys.

**400 if you send** `logprobs`, `logit_bias`, `top_logprobs`, `messages[].name`, or `n` other than 1.

Headers: `x-ratelimit-{limit,remaining,reset}-requests` (per **day**), `…-tokens` (per **minute**), `retry-after` only on 429. Reset looks like `2m59.56s`. The models response fields for context length are UNVERIFIED; use the catalog as fallback.

### A8. Cerebras

Sources: [list models](https://inference-docs.cerebras.ai/api-reference/models/list-models), [rate limits](https://inference-docs.cerebras.ai/support/rate-limits).

Base `https://api.cerebras.ai/v1`, Bearer, `/chat/completions`, `GET /models` → only `id, object, created, owned_by`. Keys: https://cloud.cerebras.ai.

Set `max_completion_tokens`: about 16K output tokens are reserved against quota when it is missing. The current page no longer documents `x-ratelimit-*` headers (an archived 2025 copy did): read opportunistically, UNVERIFIED.

### A9. OpenRouter

Sources: [list models](https://openrouter.ai/docs/api/api-reference/models/get-models), [OAuth PKCE](https://openrouter.ai/docs/guides/overview/auth/oauth), [streaming](https://openrouter.ai/docs/api/reference/streaming), [limits](https://openrouter.ai/docs/api/reference/limits).

| Item | Value |
|---|---|
| Base | `https://openrouter.ai/api/v1`, Bearer |
| Chat | `/chat/completions`, `/responses` |
| Models | `GET /models` (public; text output only by default, `output_modalities=all` for everything) |
| Key info | **`GET /key`**, works with any key |
| Credits | `GET /credits` needs a management or org-owner key, otherwise 403 |

Model object: `id`, `name`, `context_length`, `architecture.input_modalities[]`, `pricing.{prompt,completion}` (**strings, USD per token**), `supported_parameters[]` (contains `tools`), `top_provider.{context_length,max_completion_tokens}`.

`GET /key` → `data.{label, limit, limit_remaining, limit_reset, usage, usage_daily, usage_weekly, usage_monthly, is_free_tier, expires_at, effective_budget{limit_usd,spend_usd,remaining_usd,resets_at}}`. Best quota display of any aggregator.

**One-click connect (OAuth PKCE):**

1. Open `https://openrouter.ai/auth?callback_url=http://localhost:PORT/callback&code_challenge=…&code_challenge_method=S256&key_label=Aster&state=…`.
2. `POST https://openrouter.ai/api/v1/auth/keys` with `{code, code_verifier, code_challenge_method:"S256"}` → `{key}`. Codes are single use and last 10 minutes.
3. Store the key in the Keychain.

Quirks: the terminal `finish_reason` appears twice on Chat streams (last content chunk and usage chunk); mid-stream failures arrive as an `error` object in a 200 stream. 402 = no credits, 403 = budget, 429 = rate.

### A10. Together

Sources: [OpenAI compatibility](https://docs.together.ai/docs/openai-api-compatibility), [serverless models](https://docs.together.ai/reference/models), [rate limits](https://docs.together.ai/docs/rate-limits).

Base `https://api.together.ai/v1` (US-only: `https://us-api.together.ai/v1`, 1.25× price), Bearer, `/chat/completions`. Keys: https://api.together.ai/settings/projects/~current/api-keys. `GET /models` exists for the OpenAI SDK, but its response shape is **UNVERIFIED** (older versions returned a bare array): decode both `[…]` and `{data:[…]}`. No remaining-quota headers documented.

### A11. Fireworks

Sources: [OpenAI compatibility](https://docs.fireworks.ai/tools-sdks/openai-compatibility), [list models](https://docs.fireworks.ai/api-reference/list-models), [quotas](https://docs.fireworks.ai/guides/quotas_usage/rate-limits).

Base `https://api.fireworks.ai/inference/v1`, Bearer. Model IDs look like `accounts/fireworks/models/…`. Rich listing: `GET https://api.fireworks.ai/v1/accounts/fireworks/models?pageToken=` → `contextLength`, `supportsImageInput`, `supportsTools`, `supportsServerless`, `nextPageToken` (keep only `supportsServerless`). Headers show limits, not remaining: `X-Ratelimit-Limit-Tokens-Prompt`, `-Uncached-Prompt`, `-Generated`; `Retry-After` on 429.

### A12. Perplexity

Sources: [Orchestrator quickstart](https://docs.perplexity.ai/docs/orchestrator/quickstart), [Orchestrator models](https://docs.perplexity.ai/docs/orchestrator/models), [Agent API](https://docs.perplexity.ai/docs/agent-api/quickstart).

Two products share one key (https://console.perplexity.ai/project/keys):

- **Orchestrator API** (direct model access, many vendors): `https://api.perplexity.ai/orchestrator/v1` with `/chat/completions`, `/responses`, `/messages`; Anthropic SDK base has no `/v1`. `GET /orchestrator/v1/models` → `data[]{id, owned_by, pricing{input,output,cache_read,unit:"usd_per_1m_tokens"}}`; no context window. The list depends on the key's usage tier.
- **Agent API** (web-grounded answers with citations): `POST https://api.perplexity.ai/v1/agent` (alias `/v1/responses`).

Perplexity's docs steer Sonar chat-completions users to the Agent API. Default to Orchestrator for chat, Agent for search answers.

### A13. Cohere

Sources: [compatibility API](https://docs.cohere.com/docs/compatibility-api), [list models](https://docs.cohere.com/reference/list-models).

Chat (OpenAI-compatible): `https://api.cohere.ai/compatibility/v1/chat/completions`, Bearer. Models: `GET https://api.cohere.com/v1/models?endpoint=chat&page_size=1000` → `{models:[{name, endpoints[], context_length, features[], is_deprecated}], next_page_token}`. Note the array key is `models`, the ID is `name`, and `context_length` is a double. Keys: https://dashboard.cohere.com/api-keys (UNVERIFIED URL).

### A14. Moonshot / Kimi Platform (pay as you go)

Sources: [list models](https://platform.kimi.ai/docs/api/list-models), [balance](https://platform.kimi.ai/docs/api/balance).

Base `https://api.moonshot.ai/v1` (China: `https://api.moonshot.cn/v1`; keys are not interchangeable: UNVERIFIED), Bearer. `GET /models` → `data[]{id, context_length, supports_image_in, supports_video_in, supports_reasoning}`. **`GET /users/me/balance`** → `{data:{available_balance, voucher_balance, cash_balance}}` in USD. The Kimi Code *plan* uses a different host, see B7.

### A15. Alibaba Model Studio (Qwen)

Sources: [OpenAI-compatible chat](https://www.alibabacloud.com/help/en/model-studio/compatibility-of-openai-with-dashscope), [generic integration guide](https://www.alibabacloud.com/help/en/model-studio/more-tools).

**The base URL is now per workspace:** `https://{WorkspaceId}.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1`; Anthropic protocol: `…/apps/anthropic`. Other regions: `us-east-1`, `cn-beijing`, `cn-hongkong`, `ap-northeast-1`. The old `https://dashscope-intl.aliyuncs.com/compatible-mode/v1` still works but the docs ask users to migrate. Keys are region-bound: https://modelstudio.console.alibabacloud.com/ap-southeast-1/model/settings/api-key.

Ask for Workspace ID and region. No list-models endpoint is documented (UNVERIFIED): try `GET /models`, then fall back to the catalog. IDs: `qwen4-max`, `qwen3.8-max`, `qwen3.8-flash`.

### A16. Z.ai (GLM)

Sources: [API introduction](https://docs.z.ai/api-reference/introduction), [key types](https://docs.z.ai/devpack/notice/api-key-management).

Standard API: `https://api.z.ai/api/paas/v4` (Chat), `https://api.z.ai/api/v1` (Responses), `https://api.z.ai/api/anthropic` (Messages). Bearer. Keys: https://z.ai/manage-apikey/apikey-list. No list-models page exists in the docs index, so seed `glm-5.4`, `glm-5.3`, `glm-5.3-flash` from the catalog.

**Since 2026-10-16 the key type decides billing, not the endpoint**: a Standard key never spends Coding Plan quota. In the UI say "Standard API key", see B7.

### A17. MiniMax

Sources: [OpenAI SDK](https://platform.minimax.io/docs/api-reference/text-openai-api), [Anthropic SDK](https://platform.minimax.io/docs/api-reference/text-anthropic-api), [list models](https://platform.minimax.io/docs/api-reference/models/openai/list-models).

`https://api.minimax.io/v1` (Chat), `https://api.minimax.io/anthropic` (Messages); US: `https://api-us.minimax.io/…`. Bearer on both. `GET /v1/models` → `id, object, created, owned_by` only. Images via `image_url`, up to 10 MB each.

### A18. NVIDIA NIM (hosted)

Source: [LLM APIs](https://docs.api.nvidia.com/nim/reference/llm-apis). `https://integrate.api.nvidia.com/v1/chat/completions`, Bearer; keys at https://build.nvidia.com. Self-hosted NIM documents [`GET /v1/models`](https://docs.nvidia.com/nim/large-language-models/latest/api-reference.html); the same path on the hosted API is UNVERIFIED.

### A19. Hugging Face Inference Providers

Source: [docs](https://huggingface.co/docs/inference-providers). Base `https://router.huggingface.co/v1`, Bearer fine-grained token with "Make calls to Inference Providers": https://huggingface.co/settings/tokens/new?ownUserPermissions=inference.serverless.write&tokenType=fineGrained.

`GET /v1/models` (public) → `data[]{id, architecture.input_modalities, reasoning, providers[]{provider, status, context_length, max_completion_tokens, pricing{input,output}, supports_tools, supports_structured_output, throughput, first_token_latency_ms}}`. Suffix a model with `:fastest`, `:cheapest` or `:<provider>`.

### A20. GitHub Models: do not implement

**Retired 2026-07-30** ([notice](https://docs.github.com/en/github-models)). Use GitHub Copilot, see B3.

### A21. Vercel AI Gateway

Source: [REST API](https://vercel.com/docs/ai-gateway/sdks-and-apis/rest-api). Base `https://ai-gateway.vercel.sh/v1`, Bearer. Chat, Responses and Anthropic-compatible endpoints.

`GET /models` (no auth) → `data[]{id, name, context_window, max_tokens, type, tags[], modalities.{input,output}, pricing{input,output,input_cache_read,input_cache_write}}` (prices are strings, USD per token). Keep `type=="language"`; `tags` contains `tool-use`, `vision`, `reasoning`. **`GET /credits`** → `{balance:"95.50", total_used:"4.50", token_pass:null|{remaining,resets_at,window}}`.

### A22. Cloudflare

Sources: [AI Gateway unified API](https://developers.cloudflare.com/ai-gateway/usage/chat-completion/), [Workers AI OpenAI compatibility](https://developers.cloudflare.com/workers-ai/configuration/open-ai-compatibility/), [model search](https://developers.cloudflare.com/api/resources/ai/subresources/models/methods/list/).

- AI Gateway: `https://gateway.ai.cloudflare.com/v1/{account_id}/{gateway_id|default}/compat/chat/completions`, Bearer Cloudflare token, model `{provider}/{model}`.
- Workers AI: `https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1/chat/completions`, models `@cf/…`.
- Models: `GET https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/models/search?per_page=100&page=1` (token needs Workers AI Read).

Both need an Account ID field.

### A23. Azure OpenAI / Microsoft Foundry (v1)

Source: [API lifecycle](https://learn.microsoft.com/en-us/azure/foundry/openai/api-version-lifecycle). Base `https://{resource}.openai.azure.com/openai/v1/`, `api-key: KEY` header (or Entra Bearer, scope `https://ai.azure.com/.default`). **No `api-version` parameter.** `/responses` and `/chat/completions`. `model` is the user's **deployment name**: let them type it. Whether `GET /models` lists deployments or the catalog is UNVERIFIED.

### A24. Amazon Bedrock

Sources: [endpoints](https://docs.aws.amazon.com/bedrock/latest/userguide/inference-responses-api.html), [API keys](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html).

Bearer with a **Bedrock API key**, no SigV4 needed. Short-term keys last up to 12 hours; AWS recommends long-term keys for exploration only.

| Endpoint | Base | `GET /models` |
|---|---|---|
| Runtime (recommended) | `https://bedrock-runtime.{region}.amazonaws.com/openai/v1` | no |
| Mantle (compatibility) | `https://bedrock-mantle.{region}.api.aws/v1` | yes |
| Anthropic Messages | `https://bedrock-runtime.{region}.amazonaws.com/anthropic` | no |

Some models need an inference-profile ID such as `us.openai.gpt-5.6-sol` or `global.anthropic.claude-opus-4-7`. Ask for a region; allow manual model IDs.

### A25. Google Vertex: skip in v1

`https://aiplatform.googleapis.com/v1/projects/{project}/locations/{location}/endpoints/openapi`. "Only Google Cloud Auth is supported" ([docs](https://docs.cloud.google.com/gemini/platform/models/start/openai)), meaning short-lived OAuth tokens from ADC. Impractical for a pasted key. Enterprise users can reach it through LiteLLM or Antigravity (`agent-platform`, B2).

### A26. SambaNova

Sources: [rate limits](https://docs.sambanova.ai/docs/en/models/rate-limits), [compatibility](https://docs.sambanova.ai/docs/en/features/openai-compatibility). OpenAI Chat and Responses, Bearer. The docs print a placeholder for the base URL; `https://api.sambanova.ai/v1` is **UNVERIFIED**, so leave the field editable. Headers: `x-ratelimit-{limit,remaining,reset}-requests` (per minute) and `…-requests-day`. `n>1` with tools, and non-zero presence/frequency penalties, return 400.

### A27. Local servers and proxies

| Server | Default | Discovery | Capabilities source | Protocols |
|---|---|---|---|---|
| Ollama ([API](https://github.com/ollama/ollama/blob/main/docs/api.md), [OpenAI compat](https://docs.ollama.com/openai)) | `http://localhost:11434` | `GET /api/tags` → `models[]{name,size,details}` | `POST /api/show {"model":…}` → `capabilities:["completion","vision",…]`, `model_info["<arch>.context_length"]` | `/v1/chat/completions`, `/v1/responses` (stateless), `/api/chat` |
| LM Studio ([REST](https://lmstudio.ai/docs/developer/rest)) | `http://localhost:1234` | `GET /api/v1/models` → `models[]{type,key,display_name,loaded_instances,max_context_length}` | same call: `capabilities.{vision,trained_for_tool_use,reasoning}` | `/v1/chat/completions`, `/v1/responses`, `/v1/messages`; optional Bearer |
| llama.cpp ([README](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md)) | **`http://localhost:9931`** (changed; Docker examples and older builds use 8080) | `GET /v1/models` → `data[]{id, architecture.input_modalities, meta.n_ctx_train}` | `GET /props` → `default_generation_settings.n_ctx`, `modalities.vision` | `/v1/chat/completions`, `/v1/responses`, `/v1/messages` |
| vLLM ([docs](https://docs.vllm.ai/en/latest/serving/openai_compatible_server.html)) | `http://localhost:8000/v1` (port UNVERIFIED) | `GET /v1/models` | `max_model_len` in the model object (UNVERIFIED) | `/v1/chat/completions`, `/v1/responses`, `/v1/messages` |
| LiteLLM ([proxy](https://docs.litellm.ai/docs/proxy/quick_start)) | `http://localhost:4000` | `GET /models` | `GET /model/info` (context, cost; keys masked) | OpenAI Chat and others |
| Generic OpenAI-compatible | user supplied | `GET {base}/models`; accept `{data:[]}`, `{models:[]}` or `[]` | catalog, else user toggles | Chat, with an option for Responses |

Probe `11434`, `1234`, `9931`, `8080` once at launch with a short timeout and again when the user opens the provider screen; do not poll. Ollama unloads a model after `keep_alive` (default 5 minutes). Ollama Cloud: `https://ollama.com/v1` with a key ([docs](https://docs.ollama.com/cloud)).

---

## Part B. "Connect the plan I already pay for"

### B0. Verdicts

| Plan | Direct inference from Aster with plan credentials | Through the vendor's own CLI | Ship as |
|---|---|---|---|
| **ChatGPT** (Free/Go/Plus/Pro/Business) | **ALLOWED** while Aster is open source and local, via Sign in with ChatGPT. Paid or hosted Aster needs OpenAI approval | Codex app-server works; new integrations should use SIWC | Native SIWC provider |
| **Claude** Pro/Max/Ultra/Team | **NOT ALLOWED** | Running the user's unmodified, self-signed-in Claude Code is permitted with conditions; a custom chat UI over it is **UNCLEAR** | API key and subscriber credits; optional terminal launch |
| **GitHub Copilot** | n/a | **ALLOWED** (Copilot SDK GA, CLI over ACP) | ACP `copilot --acp` |
| **Google AI Pro/Ultra** via Antigravity | **NOT ALLOWED** to reuse tokens | **ALLOWED** ("wrapping it with a third-party user interface (e.g., via agent client protocol)") | ACP `agy acp` |
| **Google AI Ultra** direct Gemini | **NOT ALLOWED unless Google lists Aster.** Pilot for 7 apps, ends 2027-01-09 | n/a | Apply; do not ship |
| **SuperGrok / X Premium / The X Subscription** | **UNCLEAR**: works for named partners, no public developer program found | **ALLOWED** | ACP `grok agent stdio` |
| **Cursor** | n/a | Merged into Grok Build on 2026-11-30 | Same as Grok |
| **Mistral** Pro/Max/Team | Works, but spends the **API** allowance, not the Vibe one | **ALLOWED** (reported: Mistral accepts ACP) | ACP `vibe-acp` |
| **Kimi Code** | **ALLOWED** with the user's own key and an honest User-Agent | ALLOWED | Key preset and ACP `kimi acp` |
| **MiniMax M Plan** | **ALLOWED** for individual, interactive use | ALLOWED | Key preset, quota endpoint |
| **OpenCode Go** | **ALLOWED** for coding-agent traffic with required headers | ALLOWED | Key preset, quota endpoint |
| **Alibaba Token / Coding Plan** | **UNCLEAR**: only "AI programming tools and OpenClaw-type agents" | ALLOWED via Qwen Code | ACP `qwen --acp` |
| **Z.ai GLM Coding Plan** | **NOT ALLOWED** unless Aster is on the supported list | Through a supported tool only | Host OpenCode |
| **Amp** | Not offered | Third-party ACP adapter only | Skip |

**ACP is the common denominator.** Almost every plan here is reachable through an official CLI that speaks ACP; Claude and Codex have adapters maintained by the ACP project, not by the vendors. The agent owns sign-in, tokens and its own model loop. Aster owns the UI, permission prompts and files.

Rules for every plan integration:

- Never read, copy or store another tool's credential files (`~/.codex/auth.json`, `~/.claude`, `~/.gemini`, `~/.grok`).
- Never send another product's User-Agent or client ID.
- Run the vendor binary unmodified, from its own installer. Show who is billed.
- No pooling, no account rotation, no exposing a plan as a local API proxy.
- Ask for explicit consent before proactive or background work spends a plan.

### B1. ChatGPT plan

#### Policy

- "ChatGPT plan usage is available to all open-source partners and selected private clients." and "These docs explain ChatGPT plan usage for open-source and locally hosted apps. If you're interested in offering it in a paid or remotely hosted app, complete the interest form" ([SIWC docs](https://developers.openai.com/siwc), [form](https://openai.com/form/sign-in-with-chatgpt-interest/)).
- [Terms](https://openai.com/policies/sign-in-with-chatgpt-terms/) (effective 2026-11-04), §3.1: "Use the user's plan only for the application they connected. Do not provide general-purpose API access for other tools", and "Users must be able to use their ChatGPT plan through SIWC without paying you or upgrading to a paid version". Tokens stay on the device, requests come from the user's own runtime, and background use needs express consent.
- App-server: "App-server authentication has never been permitted for commercial or hosted services", and OpenAI recommends migrating to SIWC ([docs](https://learn.chatgpt.com/docs/app-server)).

**Consequence:** if Aster ever becomes paid or closed source, this feature needs OpenAI's written approval first.

Eligibility text varies between pages: [Help](https://help.openai.com/en/articles/20001542) says open-source tools "remain available to all ChatGPT users"; commercial apps cover Go, Plus, Pro and Business. Let the server decide and render its error.

#### Sign in with ChatGPT flow

Authorize in the system browser at `https://auth.openai.com/api/accounts/authorize`:

| Parameter | Value |
|---|---|
| `client_id` | `dynamic_agent_client` the first time; the callback returns an issued `client_id` (`oaiapp_…`) to save and reuse |
| `agent_name_hint` | `Aster` (first registration only) |
| `ext_agent_host_id` | stable `urn:uuid:<uuid-v4>` per installation |
| `response_type` | `code` |
| `redirect_uri` | `http://127.0.0.1:<port>/auth/callback` (**127.0.0.1, not localhost**; only the port may vary) |
| `scope` | `openid profile email offline_access resource.invoke chatgpt.tokens.use.direct` |
| `resource` | `https://api.openai.com/v1` |
| `state`, `nonce`, `code_challenge`, `code_challenge_method=S256` | random per attempt |
| `id_token_hint`, `login_hint` | re-authentication only |

Token exchange, form-encoded `POST https://auth.openai.com/api/accounts/oauth/token`:

- Code: `grant_type=authorization_code`, `client_id`, `code`, `code_verifier`, `redirect_uri`, `resource`.
- Refresh: `grant_type=refresh_token`, `client_id`, `refresh_token`, `resource` (omit `scope`).

Access tokens last 1 hour. Refresh tokens last 30 days and **rotate**: persist the new one atomically, single-flight the refresh, and respect `earliest_refresh_at`. Validate the ID token by JWKS (issuer `https://auth.openai.com`) and confirm the granted scope contains `chatgpt.tokens.use.direct`. Revoke through `revocation_endpoint` from `https://auth.openai.com/.well-known/openid-configuration`.

#### Inference

- Models: `GET https://api.openai.com/v1/models` with the access token → **a different shape**: `{models:[{slug, display_name, visibility}]}`; keep `visibility=="list"`.
- Chat: `POST https://api.openai.com/v1/responses` with `store:false`, `stream:true`, `input` as an array.
- **Omit**: `background`, `conversation`, `previous_response_id`, `max_output_tokens`, `max_tool_calls`, `metadata`, `moderation`, `multi_agent`, `prompt`, `prompt_cache_retention`, `safety_identifier`, `temperature`, `top_p`, `top_logprobs`, `truncation`, `user`. No `system` role: use `instructions` or `developer`.
- Function tools go in namespaces or `additional_tools` input items. Web search works. Not available: image generation, file search, code interpreter, native computer use, hosted MCP, `tool_search`, audio, video, Files API.
- Never call `chatgpt.com/backend-api`.

| Error code | HTTP | Show |
|---|---|---|
| `subscription_sharing_usage_limit_exceeded` | 429, or `response.failed` mid-stream | "Plan limit reached" with a Manage usage link |
| `subscription_sharing_user_not_eligible` | 403 | not included in this plan or workspace |
| `subscription_sharing_unsupported_capability` | 400 | remove the parameter or tool |
| `subscription_sharing_route_not_supported` | 403 | bug in our request |
| `subscription_sharing_invalid_user` | 401 | sign in again |
| `subscription_sharing_usage_unavailable`, `…_user_unavailable` | 503 | retry later |
| `chatpass_v2_*` | 403 | show the message |
| `invalid_grant` (refresh) | 400 | sign in again |

Pre-stream errors may be `{"detail":"…"}`.

**Required UI:** button "Continue with ChatGPT"; first-use notice "You're using your ChatGPT plan"; "Using ChatGPT plan" near the composer; "Manage usage" → https://chatgpt.com/settings/usage. SIWC exposes no usage API, so do not draw a percentage meter for it.

#### Codex app-server (coding agent)

JSON-RPC 2.0 **without** the `"jsonrpc"` field, one JSON object per line on stdio ([docs](https://learn.chatgpt.com/docs/app-server), [README](https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md)). Generate exact types from the installed binary: `codex app-server generate-json-schema --out ./schemas`.

With a SIWC token instead of Codex's own login:

```sh
ACCESS_TOKEN=… codex app-server --listen stdio:// \
  -c 'model_provider="openai_chatgpt_plan"' \
  -c 'model_providers.openai_chatgpt_plan.name="ChatGPT plan"' \
  -c 'model_providers.openai_chatgpt_plan.base_url="https://api.openai.com/v1"' \
  -c 'model_providers.openai_chatgpt_plan.env_key="ACCESS_TOKEN"' \
  -c 'model_providers.openai_chatgpt_plan.wire_api="responses"' \
  -c 'model_providers.openai_chatgpt_plan.requires_openai_auth=false' \
  -c 'model_providers.openai_chatgpt_plan.supports_websockets=false'
```

Restart the process after a token refresh, then `thread/resume`. `clientInfo.name` must match `agent_name_hint`.

```jsonc
→ {"id":1,"method":"initialize","params":{"clientInfo":{"name":"Aster","title":"Aster","version":"1.0"}}}
→ {"method":"initialized"}
→ {"id":2,"method":"account/read","params":{"refreshToken":false}}
← {"id":2,"result":{"account":{"type":"chatgpt","email":"…","planType":"plus"},"requiresOpenaiAuth":true}}
→ {"id":3,"method":"model/list","params":{"limit":50}}
→ {"id":4,"method":"thread/start","params":{"model":"…","cwd":"/path","approvalPolicy":"on-request","sandbox":"workspace-write"}}
← {"id":4,"result":{"thread":{"id":"thr_…"}}}
→ {"id":5,"method":"turn/start","params":{"threadId":"thr_…","input":[{"type":"text","text":"…"},{"type":"localImage","path":"/a.png"}],"effort":"medium"}}
← {"method":"item/agentMessage/delta","params":{…}}
← {"method":"turn/completed","params":{"turn":{"status":"completed"}}}
```

| Need | Method |
|---|---|
| Login with Codex's own account | `account/login/start` `{type:"chatgpt"}` → `{loginId, authUrl}`; `{type:"chatgptDeviceCode"}` → `{loginId, verificationUrl, userCode}`; then `account/login/completed` `{loginId, success, error}` |
| Logout | `account/logout` |
| **Quota** | `account/rateLimits/read` → `{rateLimits:{limitId, limitName, primary:{usedPercent, windowDurationMins, resetsAt}, secondary}, rateLimitsByLimitId}` (`resetsAt` = unix seconds); pushed by `account/rateLimits/updated` |
| Token history | `account/usage/read` |
| Threads | `thread/resume`, `thread/fork`, `thread/list`, `thread/archive`, `thread/delete` |
| Steer / stop | `turn/steer {threadId, input, expectedTurnId}`, `turn/interrupt {threadId, turnId}` |
| Approvals (server requests) | `item/commandExecution/requestApproval`, `item/fileChange/requestApproval` → `accept`, `acceptForSession`, `decline`, `cancel` |
| Other server requests | `item/permissions/requestApproval`, `item/tool/requestUserInput`, `mcpServer/elicitation/request` |

Notifications to render: `item/started`, `item/completed`, `item/agentMessage/delta`, `item/reasoning/summaryTextDelta`, `item/commandExecution/outputDelta`, `turn/plan/updated`, `turn/diff/updated`, `thread/tokenUsage/updated`, `error{willRetry}`. Item types: `agentMessage`, `reasoning`, `plan`, `commandExecution`, `fileChange`, `mcpToolCall`, `webSearch`, `contextCompaction`. Error `-32001` = overloaded.

#### `codex exec` and the SDK

`codex exec --json "…"` prints JSONL ([docs](https://learn.chatgpt.com/docs/non-interactive-mode)):

```json
{"type":"thread.started","thread_id":"0199a213-…"}
{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"…"}}
{"type":"turn.completed","usage":{"input_tokens":24763,"cached_input_tokens":24448,"output_tokens":122,"reasoning_output_tokens":0}}
```

Default sandbox is read-only; add `--sandbox workspace-write`. Useful: `--ephemeral`, `--output-schema FILE`, `-o FILE`, `codex exec resume --last`. The [Codex SDK](https://learn.chatgpt.com/docs/codex-sdk) is TypeScript and Python only; from Swift use app-server. `codex mcp-server` was removed.

### B2. Google plans

#### Antigravity over ACP: ALLOWED

- **Gemini CLI no longer serves Free, Google AI Pro or Ultra accounts** since 2026-06-18; Google moved them to Antigravity CLI ([announcement](https://developers.googleblog.com/an-important-update-transitioning-gemini-cli-to-antigravity-cli/)). `gemini --acp` remains for Code Assist Standard/Enterprise and API keys.
- [Terms §6](https://antigravity.google/terms): prohibited: "using entitlements or credentials (such as OAuth tokens) provided by the Antigravity service directly within third-party software". Permitted: "running the unmodified Antigravity harness through its supported interfaces—such as wrapping it with a third-party user interface (e.g., via agent client protocol), calling it as a tool or subagent from another harness, using the Antigravity CLI in headless mode".
- Also prohibited: "repurposing the Antigravity harness to act as a raw model proxy for an external agent loop or inference backend". **Present it as the Antigravity agent. Do not route Aster's own chat loop, swarm or proactive engine through it as if it were a model API.**
- The [FAQ](https://antigravity.google/docs/faq) says the same today. Older quotes calling this unsupported on consumer plans are superseded.

Integration ([ACP](https://antigravity.google/docs/cli/acp/), [headless](https://antigravity.google/docs/cli/headless)):

- Launch `agy acp --process-per-session`. Resolve the absolute path (`~/.local/bin/agy`), since GUI apps lack the shell `PATH`. Flags: `--add-dir`, `--sandbox`, `--disable-telemetry`, `--login`.
- ACP `authMethods`: `oauth-personal`, `gemini-api-key`, `agent-platform`, `terminal-login`. Without credentials, requests fail with `-32000`.
- Headless: `agy -p "…" --output-format json|stream-json` → `{conversation_id, status, response, usage{input_tokens,output_tokens,thinking_tokens,…}}`.

#### Google AI Ultra in third-party apps: pilot, NOT ALLOWED for Aster today

New on 2026-12-09, runs to 2027-01-09. Only Amp, fx, Hermes Agent, omp, OpenClaw, OpenCode and Pi: "Using your subscription in unlisted apps, unofficial plugins, or proxies may result in permanent loss of access to this feature" ([docs](https://aistudio.google.com/docs/google-ai-plan-in-other-apps)). Google takes applications, names "Local desktop apps where Gemini is a core feature" as a fit and says "Open-source projects and commercial apps are both welcome" ([form](https://aistudio.google.com/docs/google-ai-ultra-coding-app-interest)). **Applying needs the project owner.** Keep the provider abstraction ready for an OAuth-token Gemini variant (DPoP-bound, reconnect every 7 days).

#### Credits

AI Pro and Ultra include monthly Google Cloud credits that work with a normal paid Gemini key, external apps included ([docs](https://aistudio.google.com/docs/google-ai-plans)). Mention this next to the Gemini key field.

### B3. GitHub Copilot: ALLOWED

- "You can embed GitHub Copilot's agentic engine into your own applications, services, and developer tools" ([SDK GA, 2026-06-02](https://github.blog/changelog/2026-06-02-copilot-sdk-is-now-generally-available)). Signed-in-user auth is documented for "Desktop applications where users interact directly" ([auth](https://docs.github.com/en/copilot/how-tos/copilot-sdk/auth/authenticate)); "Copilot usage is billed to each user's subscription" ([OAuth setup](https://docs.github.com/en/copilot/how-tos/copilot-sdk/setup/github-oauth)).
- SDKs: TypeScript, Python, Go, .NET, Java, Rust. **No Swift**, so use ACP.
- `copilot --acp --stdio` (or `npx @github/copilot --acp`). Public preview. Tool filters and effort are fixed at launch: `--effort=LEVEL`, `--available-tools=…`, `--excluded-tools=…` ([ACP server](https://docs.github.com/en/copilot/reference/copilot-cli-reference/acp-server)).
- Accepted tokens: `gho_`, `ghu_`, `github_pat_` (not classic `ghp_`), via `COPILOT_GITHUB_TOKEN` > `GH_TOKEN` > `GITHUB_TOKEN`. Prefer the CLI's own login.
- A programmatic quota method was not confirmed (UNVERIFIED).

### B4. Claude plans

#### Policy

From [Legal and compliance](https://code.claude.com/docs/en/legal-and-compliance):

- "Anthropic does not permit third-party developers to offer Claude.ai login into their own applications, or to route requests through Free, Pro, Max, or Ultra plan credentials on behalf of their users. Moreover, developers may not collect, store, or intermediate Claude.ai credentials or session tokens".
- "Nor does it prevent an end user from signing in to the unmodified Claude Code binary with their own Claude subscription, including where a platform hosts Claude Code".
- "preinstalling or running Claude Code in your products or services … requires agreeing to our Commercial Terms of Service"; the binary must not be modified and no authentication method may be removed or restricted; you may not pay for, resell or intermediate the usage.

From the [Agent SDK overview](https://code.claude.com/docs/en/agent-sdk/overview): "Unless previously approved, Anthropic does not allow third party developers to offer claude.ai login or rate limits for their products, including agents built on the Claude Agent SDK."

#### Verdict

| Approach | Verdict |
|---|---|
| "Sign in with Claude" button, pasted `setup-token`, or calling the API with plan tokens | **NOT ALLOWED** |
| Offering Claude plan usage or rate limits as part of Aster | **NOT ALLOWED** without prior approval |
| Opening the user's own installed Claude Code in a terminal pane; they run `/login` themselves | **ALLOWED** with the conditions above |
| Aster chat UI over `claude -p` or `claude-agent-acp` using a plan login | **UNCLEAR**. Such usage does draw from plan limits ([help article](https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan)), but metering is not permission. Do not ship by default; ask Anthropic |
| Any of the above with the user's **API key** | **ALLOWED** |

**Sanctioned way to use the plan's value:** monthly API credits. Max $100, Ultra $200, Team $20 per Standard seat or $100 per Premium seat (pooled, capped at $500). Claimed in claude.ai Settings → Billing, linked to a Console org, spent with a normal API key. Not for Free, Pro or Enterprise ([docs](https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers)). Put this text beside the Anthropic key field.

Branding: plain text "runs Claude Code" is fine; do not use the names or logos as part of Aster's own feature names.

#### Technical (API key, or the user's own terminal)

[Headless docs](https://code.claude.com/docs/en/headless):

```sh
claude -p "…" --output-format stream-json --verbose --include-partial-messages \
  --permission-mode default --permission-prompts none --max-budget-usd 2 [--resume SESSION]
```

- `--bare` is recommended for scripts and will become the default for `-p`; it ignores plan logins and needs `ANTHROPIC_API_KEY` or `apiKeyHelper`. **Without `--bare`, `-p` runs the project's hooks and MCP servers even in an untrusted folder**: pass `--bare`, or require folder trust in Aster first.
- Lines: `system` (init …), `stream_event` (`event.delta.type=="text_delta"`), `assistant`, `user` (tool results), `rate_limit_event`, `result {subtype, result, session_id, is_error, total_cost_usd, usage, permission_denials}`.
- `--input-format stream-json` keeps one process for several turns. SIGINT ends the turn; SIGTERM exits 143. Stdin cap: 10 MB.
- Status: `claude auth status` prints JSON and exits 0 or 1 ([CLI reference](https://code.claude.com/docs/en/cli-reference)). An `ANTHROPIC_API_KEY` in the environment outranks a plan login ([precedence](https://code.claude.com/docs/en/authentication)): do not leak Aster's key into a user terminal.

### B5. Grok / X plans and Cursor

- **Cursor became Grok Build on 2026-11-30** and the Cursor CLI merged into the Grok Build TUI ([news](https://grok.com/news/cursor-is-now-grok-build)). Do not build a separate Cursor provider. The ACP registry still lists `cursor-agent acp` for older installs.
- ALLOWED: "Use it interactively, headlessly in scripts or bots, or through the Agent Client Protocol (ACP) in other apps." ([Grok Build](https://docs.grok.com/build/overview)).
- Launch `grok agent stdio` (add `--no-auto-update`). Login: run `grok`, or `grok login --device-auth`, or `XAI_API_KEY`. Headless: `grok -p "…" --output-format streaming-json -m MODEL -r SESSION --cwd DIR` ([docs](https://docs.grok.com/build/cli/headless-scripting)).
- Direct "Grok OAuth": xAI announced it for named apps ([OpenCode](https://grok.com/news/grok-opencode), [Hermes](https://grok.com/news/grok-hermes)). No public registration program or terms for other developers were found, implementations reuse xAI's own CLI client ID, and accounts are [reported to hit 403](https://hermes-agent.nousresearch.com/docs/guides/xai-grok-oauth) by tier (SECONDARY). **UNCLEAR: do not ship** without written permission.

### B6. Mistral

- [Subscriptions](https://docs.mistral.ai/admin/billing-usage/subscriptions): "Usage made through non-Mistral products, such as third-party coding tools and harnesses, counts toward the API monthly usage." Pro, Max and Team include separate Vibe and API allowances; Free includes only Vibe usage.
- "The use of Mistral harnesses via ACP with third-party tools is accepted" is from a Mistral team post, quoted [here](https://github.com/yetone/magpie/issues/7727) (SECONDARY; no page on mistral.ai repeats it).
- So: ACP `vibe-acp` spends the Vibe allowance; a pasted key spends the API allowance. Say so in the UI. Never tag direct calls as Vibe traffic.
- Install: `curl -LsSf https://mistral.ai/vibe/install.sh | bash` provides `vibe` and `vibe-acp` ([CLI](https://docs.mistral.ai/vibe/code/cli)).

### B7. Coding plans with keys

**Kimi Code: ALLOWED** ([docs](https://www.kimi.com/code/docs/en/)). "Subscribers can also obtain an API Key to integrate Kimi Code's model capabilities into third-party development tools and platforms." Condition: "Please maintain the tool's real identity identifier when using. Tampering with the client identifier (User-Agent) is considered a violation". For product back ends they point to Kimi Platform (A14).

- OpenAI base `https://api.kimi.ai/coding/v1` (Chat, Responses); Anthropic base `https://api.kimi.ai/coding/`. Keys: https://www.kimi.ai/code/console (up to 5).
- IDs: `k3.2-flash`, `k3.1-pro`, `k3.1-pro-highspeed`, `k3`. The `kimi-for-coding*` aliases retire 2027-01-12.
- ACP: `kimi acp` ([reference](https://www.kimi.com/code/docs/en/kimi-code-cli/reference/kimi-acp.html)); keep listening for `session/update` after `end_turn`.

**MiniMax M Plan: ALLOWED** for "individual, interactive developer use" ([intro](https://platform.minimax.io/docs/m-plan/intro), [usage rules](https://platform.minimax.io/docs/m-plan/usage-rules)): "You can use M Plan through MiniMax Code or other supported AI tools."

- Same bases as A17 with the plan key from https://platform.minimax.io/console/plan.
- **Quota:** `GET https://api.minimax.io/backend/account/token_plan/remains_percent` → `model_remains[]{model_name, current_interval_used_percent:"8%", current_interval_status (1 active, 2 exhausted, 3 no limit), end_time (ms), current_weekly_used_percent, weekly_end_time}`.
- ACP: `npx @minimax-ai/code-acp acp`.

**OpenCode Go: ALLOWED with conditions** ([docs](https://opencode.ai/docs/console/go), [base URLs](https://opencode.ai/docs/console/harnesses)): "designed for OpenCode and other coding agents that produce similar types of requests".

- Base `https://opencode.ai/inference/go`; paths `/openai/v1/chat/completions`, `/openai/v1/responses`, `/anthropic/v1/messages`. Models: `GET …/go/v1/models`.
- **Send** `User-Agent: aster/<version>` and a stable `x-opencode-session` per conversation.
- **Quota:** `GET …/go/v1/usage` → `{usage:{rolling|weekly|monthly:{status:"ok"|"rate-limited", percent, resetsAt}}}`.

**Alibaba Token Plan / Coding Plan: UNCLEAR.** For: "Any tool that supports a custom Base URL and API key can connect" ([FAQ](https://www.alibabacloud.com/help/en/model-studio/token-plan-faq)). Against: the plans "support only AI programming tools and OpenClaw-type agents", not "Custom applications: automated scripts, application backends", and misuse can bring a key ban ([guide](https://www.alibabacloud.com/help/en/model-studio/more-tools)). Interactive only, so never for swarm or proactive work.

- If offered as a user-configured endpoint: Token Plan `https://token-plan.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1`; Coding Plan `https://coding-intl.dashscope.aliyuncs.com/v1`; keys `sk-sp-…`.
- Safer: Qwen Code over ACP.

**Z.ai GLM Coding Plan: NOT ALLOWED directly.** "The GLM Coding Plan is limited to use within the following officially supported tools" ([tools](https://docs.z.ai/devpack/tool/others)); the [terms](https://docs.z.ai/legal-agreement/subscription-terms) bar "directly invoking model APIs from your own applications", and more than three violations can mean a ban ([usage policy](https://docs.z.ai/devpack/usage-policy)). Offer the Standard API (A16), or let the user configure the plan inside OpenCode and host that over ACP. Do not preset `https://api.z.ai/api/coding/paas/v4`.

### B8. Agent Client Protocol

Sources: [protocol](https://agentclientprotocol.com/protocol/v1/overview), [repository](https://github.com/agentclientprotocol/agent-client-protocol), [registry](https://agentclientprotocol.com/get-started/registry).

**Stable version: integer `1`.** Version 2 has been a preview since 2026-11-20; send `1`. Real JSON-RPC 2.0 (`"jsonrpc":"2.0"` required, unlike Codex app-server), newline-delimited UTF-8 on stdio. Stderr is logs only.

```jsonc
→ {"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":1,
    "clientCapabilities":{"auth":{"terminal":true},"fs":{"readTextFile":true,"writeTextFile":true},"terminal":true,
      "session":{"configOptions":{"boolean":{}},"notices":{}},"elicitation":{"form":{},"url":{}}},
    "clientInfo":{"name":"aster","title":"Aster","version":"1.0"}}}
← {"jsonrpc":"2.0","id":0,"result":{"protocolVersion":1,"agentInfo":{…},
    "agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"embeddedContext":true},
      "mcpCapabilities":{"http":true},"sessionCapabilities":{"list":{},"resume":{},"close":{}}},
    "authMethods":[{"id":"…","name":"…","type":"terminal","args":["login"]}]}}
→ {"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/abs/path","mcpServers":[]}}
← {"jsonrpc":"2.0","id":1,"result":{"sessionId":"s1","configOptions":[…]}}
→ {"jsonrpc":"2.0","id":2,"method":"session/prompt","params":{"sessionId":"s1","prompt":[{"type":"text","text":"…"}]}}
← {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"…"}}}}
← {"jsonrpc":"2.0","id":9,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"t1"},
    "options":[{"optionId":"a","name":"Allow","kind":"allow_once"},{"optionId":"r","name":"Reject","kind":"reject_once"}]}}
→ {"jsonrpc":"2.0","id":9,"result":{"outcome":{"outcome":"selected","optionId":"a"}}}
← {"jsonrpc":"2.0","id":2,"result":{"stopReason":"end_turn"}}
```

| Topic | Detail |
|---|---|
| Updates | `agent_message_chunk`, `agent_thought_chunk`, `user_message_chunk`, `tool_call`, `tool_call_update`, `plan`, `available_commands_update`, `config_option_update`, `current_mode_update`, `session_info_update`, `usage_update{used,size,cost}`, `notice` |
| Cancel | notification `session/cancel {sessionId}`; answer pending permissions with `{"outcome":{"outcome":"cancelled"}}`; the prompt ends with `stopReason:"cancelled"` |
| Model picker | `session/set_config_option {sessionId, configId, value}`, using options whose `category` is `model`, `mode`, `thought_level`. `session/set_model` was never stabilised (some agents keep it as an extension) |
| Auth | error `-32000` → show `authMethods`. Type `agent`: call `authenticate {methodId}`. Type `terminal`: run the same binary with the given `args`/`env` in a terminal, exit 0 = signed in, reconnect. `auth/status` and `logout` when advertised |
| History | `session/load` replays, `session/resume` does not; `session/list`, `session/close`, `session/delete` when advertised |
| Client serves | `fs/read_text_file`, `fs/write_text_file`, `terminal/*`, `elicitation/create`: enforce workspace bounds and consent here |
| Quota | `quota/status` is an unstable draft: `{pools:[{label, meters:[{label, usedPercent, window:"PT5H", resetsAt}]}]}`. Feature-detect; otherwise link to the vendor usage page |
| Errors | `-32700`, `-32600…-32603`, `-32800` cancelled, `-32000` auth required, `-32002` not found |

**Registry** (Apache-2.0): `https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json`. Cache it, and treat it as data: show the command and ask before downloading or running anything.

| Agent | Maintained by | Command |
|---|---|---|
| GitHub Copilot CLI | GitHub | `copilot --acp` / `npx @github/copilot --acp` |
| Antigravity | Google | `agy acp --process-per-session` |
| Gemini CLI (enterprise or key) | Google | `gemini --acp` / `npx @google/gemini-cli --acp` |
| Grok Build | SpaceXSI | `grok agent stdio` / `npx @xai-official/grok agent stdio` |
| Mistral Vibe | Mistral | `vibe-acp` |
| Kimi Code | Moonshot | `kimi acp` / `npx @moonshot-ai/kimi-code acp` |
| Qwen Code | Alibaba | `npx @qwen-code/qwen-code --acp` |
| MiniMax Code | MiniMax | `npx @minimax-ai/code-acp acp` |
| OpenCode | Anomaly | `opencode acp` |
| Codex | ACP project adapter | `npx @agentclientprotocol/codex-acp` (native app-server is richer) |
| Claude Agent | ACP project adapter | `npx @agentclientprotocol/claude-agent-acp` (API key only, see B4) |
| Others in the registry | | Goose `goose acp`, Kiro `kiro-cli acp`, Junie `--acp=true`, Cline `--acp`, Auggie `--acp`, Devin `acp`, Droid `exec --output-format acp-daemon` |

**Seen in the real programs, signed out (2026-12-31).** Where this differs from the text above, this is what they do.

| Program | Version | Finding |
|---|---|---|
| Codex | 0.180.0 | `account/rateLimits/read` fails with `-32600` when signed out; `thread/start` works without an account |
| OpenCode | 1.19.6 | **Its default agent runs every tool without asking.** `OPENCODE_PERMISSION={"*":"ask"}` changes that, over the person's own rules. It opens sessions without an account and does not exit when its input closes |
| Grok Build | 1.0.122 | When it offers the method `cached_token`, call `authenticate` with it before `session/new` ([headless scripting](https://docs.grok.com/build/cli/headless-scripting)) |
| MiniMax Code | 0.9.4 | The binary is `code-acp` (`code-acp acp`, `code-acp login --region global`) |
| Copilot, Kimi, Qwen | 1.0.129, 2.9.1, 0.35.1 | `session/new` answers `-32000` until signed in |

Policy pages opened again that day: OpenAI, GitHub, Google, Grok and Anthropic. Those of Mistral, Kimi, MiniMax, OpenCode and Z.ai were read from copies saved the same day. That Mistral accepts ACP clients on its plans rests on a quote from its staff, not on a page of terms.

macOS note: GUI apps get a minimal `PATH`. Resolve binaries once through the login shell plus `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, and store absolute paths. Spawning other binaries also constrains App Sandbox choices.

---

## Part C. On-device: Apple Foundation Models

Sources: [framework](https://developer.apple.com/documentation/foundationmodels), [updates](https://developer.apple.com/documentation/updates/foundationmodels), [SystemLanguageModel](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel), [LanguageModelSession](https://developer.apple.com/documentation/foundationmodels/languagemodelsession), [Private Cloud Compute](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute), [images](https://developer.apple.com/documentation/foundationmodels/analyzing-images-with-multimodal-prompting), [Tool](https://developer.apple.com/documentation/foundationmodels/tool), [LanguageModel](https://developer.apple.com/documentation/foundationmodels/languagemodel).

| | On-device `SystemLanguageModel` | `PrivateCloudComputeLanguageModel` |
|---|---|---|
| OS | macOS 26.0+ (model changed in 26.4 and 27.0) | macOS 27.0+ |
| Context | 4–8K tokens; read `contextSize` | 32K tokens |
| Limits | none | daily per-person quota, larger with iCloud+ |
| Reasoning | no | `.light`, `.moderate`, `.deep` |
| Offline | yes | no |
| Needs | Apple Intelligence device and region | same, plus entitlement `com.apple.developer.private-cloud-compute` |

How Apple grants that entitlement, and whether it works outside the Mac App Store, is **UNVERIFIED**. Treat PCC as optional.

```swift
import FoundationModels

switch SystemLanguageModel.default.availability {
case .available: break
case .unavailable(.deviceNotEligible): hideFeature()
case .unavailable(.modelNotReady): showDownloading()          // still downloading, or system reasons
case .unavailable(let other): showUnavailable(other)          // includes Apple Intelligence turned off
}

let session = LanguageModelSession(instructions: "You title conversations in five words.")
session.prewarm(promptPrefix: nil)
for try await snapshot in session.streamResponse(to: prompt) {
    title = snapshot.content                                   // cumulative snapshot, not a delta
}
```

The cumulative-snapshot behaviour of `ResponseStream` is from prior API knowledge; its page was not opened (UNVERIFIED). Check it in Xcode.

**Guided generation**

```swift
@Generable struct Triage {
    @Guide(description: "Short title") let title: String
    @Guide(description: "Urgency", .range(1...5)) let urgency: Int
}
let triage = try await session.respond(to: text, generating: Triage.self).content
```

Runtime schemas: `DynamicGenerationSchema` → `GenerationSchema` → `respond(to:schema:…)`.

**Tools**

```swift
struct FindNotes: Tool {
    let name = "findNotes"
    let description = "Searches the user's notes"
    @Generable struct Arguments { @Guide(description: "Query") let query: String }
    func call(arguments: Arguments) async throws -> [String] { … }
}
let session = LanguageModelSession(model: SystemLanguageModel.default, tools: [FindNotes()], instructions: "…")
```

Tools must be `Sendable`, may run concurrently, and their definitions consume context.

**macOS 27 additions**

- Images: `session.respond { "List the items:"; Attachment(cgImage) }`. Accepts `CGImage`, `CIImage`, `CVPixelBuffer` and image URLs.
- PCC: `LanguageModelSession(model: PrivateCloudComputeLanguageModel())`, effort through `contextOptions: ContextOptions(reasoningLevel: .deep)`. Availability adds `.systemNotReady`. Quota: `model.quotaUsage.isLimitReached`, `.status` (`.belowLimit(info)`, `info.isApproachingLimit`), `.resetDate`, `.limitIncreaseSuggestion?.show()`. Error: `PrivateCloudComputeLanguageModel.Error.quotaLimitReached`.
- **`LanguageModel` protocol**: any provider can back a `LanguageModelSession`, with MLX and Core AI adapters published. Do not make it Aster's core abstraction while macOS 26 is supported.
- Also `DynamicProfile`, `GenerationOptions.ToolCallingMode`, `session.usage`; `tokenCount(for:)` and `contextSize` date from the 26.4 update.

**Errors:** macOS 27 `LanguageModelError` (for example `.contextSizeExceeded`), `SystemLanguageModel.Error`, `LanguageModelSession.Error`; macOS 26 `LanguageModelSession.GenerationError`: `assetsUnavailable`, `decodingFailure`, `exceededContextWindowSize`, `guardrailViolation`, `rateLimited`, `refusal`, `concurrentRequests`, `unsupportedGuide`, `unsupportedLanguageOrLocale`. One request at a time per session (`isResponding`).

**Use it for** titles, tagging, intent routing, short summaries, notification triage. Apple advises against using it for code, basic maths and logical reasoning. Never send a long chat to a 4K window.

---

## Part D. Pricing and capability catalog

| Source | URL | Licence | Bundle a snapshot? |
|---|---|---|---|
| **models.dev** (use this) | `https://models.dev/api.json` | [MIT](https://github.com/anomalyco/models.dev/blob/dev/LICENSE), © 2025 models.dev | **Yes**, keep the notice |
| **LiteLLM** (fallback) | `https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json` | [MIT](https://github.com/BerriAI/litellm/blob/main/LICENSE) outside `enterprise/` | **Yes**, keep the notice |
| OpenRouter | `https://openrouter.ai/api/v1/models` | none for this data; [terms](https://openrouter.ai/terms) reserve rights and bar scraping (its usage *datasets* are CC BY 4.0) | **No**. Fetch live for OpenRouter users |

**models.dev shape** ([README](https://github.com/anomalyco/models.dev)): a map of provider ID → provider.

```jsonc
{ "anthropic": { "name":"…", "npm":"@ai-sdk/…", "env":["…"], "doc":"…", "api":"https://…(optional)",
    "models": { "<model-id>": {
      "name":"…", "attachment":true, "reasoning":true, "tool_call":true, "structured_output":true,
      "release_date":"YYYY-MM-DD", "open_weights":false, "status":"alpha|beta|deprecated",
      "cost":  {"input":4, "output":20, "cache_read":0.2, "cache_write":5},   // USD per 1M tokens
      "limit": {"context":1000000, "input":1000000, "output":128000},
      "modalities": {"input":["text","image","pdf"], "output":["text"]} } } } }
```

(Values are illustrative. The `models` nesting was not checked against the live file, which was unreachable from the research environment.) Vision = `modalities.input` contains `image`. Leaner: `https://models.dev/experimental/v2.0/index.json` lists per-provider shards with hashes and supports `ETag`; experimental, so do not depend on it alone.

**LiteLLM shape** (downloaded: 7,954 entries, 6.8 MB): a map of model → `litellm_provider`, `mode` (`chat` …), `max_input_tokens`, `max_output_tokens`, `input_cost_per_token`, `output_cost_per_token`, `cache_read_input_token_cost` (**USD per token**), `supports_vision`, `supports_function_calling`, `supports_reasoning`, `deprecation_date`. Skip the `sample_spec` key, whose limits are strings.

**Merge order:** provider's live list → user override → downloaded catalog → bundled snapshot. The live list decides which models exist; the catalog only adds metadata. Trim the snapshot to needed fields at build time, refresh at most daily with `If-None-Match`, and label prices as estimates.

---

## Part E. Presets to implement

Protocol codes: `anthropic`, `responses`, `chat`, `gemini` (Interactions), `acp`, `siwc`, `apple`. "Bearer" = `Authorization: Bearer KEY`. Model paths are relative to the base unless absolute.

### API keys

| id | Name | Protocol | Base URL | Models path | Auth | Key URL | Notes |
|---|---|---|---|---|---|---|---|
| `anthropic` | Anthropic | anthropic | `https://api.anthropic.com` | `/v1/models` | `x-api-key` + `anthropic-version: 2026-10-21` | https://platform.claude.com/keys/api-keys | no sampling params; mention subscriber credits |
| `openai` | OpenAI | responses | `https://api.openai.com/v1` | `/models` | Bearer | https://platform.openai.com/api-keys (UNVERIFIED) | metadata from catalog |
| `gemini` | Google Gemini | gemini | `https://generativelanguage.googleapis.com` | `/v1beta/models` | `x-goog-api-key` | https://aistudio.google.com/apikey | `store:false` |
| `xai` | Grok API | responses | `https://api.grok.com/v1` | `/models` | Bearer | https://console.x.ai/team/default/api-keys | fallback `https://api.x.ai/v1`; `store:false`; price ÷ 10,000 |
| `openrouter` | OpenRouter | chat | `https://openrouter.ai/api/v1` | `/models` | Bearer or OAuth PKCE | https://openrouter.ai/keys | quota `GET /key` |
| `mistral` | Mistral | chat | `https://api.mistral.ai/v1` | `/models` | Bearer | UNVERIFIED | `image_url` is a string |
| `deepseek` | DeepSeek | chat | `https://api.deepseek.com` | `/models` | Bearer | https://platform.deepseek.com/api_keys | balance `GET /user/balance` |
| `groq` | Groq | chat | `https://api.groq.com/openai/v1` | `/models` | Bearer | https://console.groq.com/keys | drop unsupported fields |
| `cerebras` | Cerebras | chat | `https://api.cerebras.ai/v1` | `/models` | Bearer | https://cloud.cerebras.ai | always set `max_completion_tokens` |
| `together` | Together AI | chat | `https://api.together.ai/v1` | `/models` | Bearer | https://api.together.ai/settings/projects/~current/api-keys | decode array or `{data}` |
| `fireworks` | Fireworks | chat | `https://api.fireworks.ai/inference/v1` | `https://api.fireworks.ai/v1/accounts/fireworks/models` | Bearer | UNVERIFIED | filter `supportsServerless` |
| `perplexity` | Perplexity | responses | `https://api.perplexity.ai/orchestrator/v1` | `/models` | Bearer | https://console.perplexity.ai/project/keys | separate Agent API for search |
| `cohere` | Cohere | chat | `https://api.cohere.ai/compatibility/v1` | `https://api.cohere.com/v1/models?endpoint=chat` | Bearer | UNVERIFIED | `models[].name` |
| `moonshot` | Kimi Platform | chat | `https://api.moonshot.ai/v1` | `/models` | Bearer | https://platform.kimi.ai | balance `GET /users/me/balance` |
| `alibaba` | Alibaba Model Studio | chat | `https://{workspace}.{region}.maas.aliyuncs.com/compatible-mode/v1` | try `/models` (UNVERIFIED) | Bearer | https://modelstudio.console.alibabacloud.com/ap-southeast-1/model/settings/api-key | workspace and region fields |
| `zai` | Z.ai | chat | `https://api.z.ai/api/paas/v4` | none, use catalog | Bearer | https://z.ai/manage-apikey/apikey-list | Standard key, not Coding Plan |
| `minimax` | MiniMax | anthropic | `https://api.minimax.io/anthropic` | `https://api.minimax.io/v1/models` | Bearer | https://platform.minimax.io | Chat at `https://api.minimax.io/v1` |
| `nvidia` | NVIDIA NIM | chat | `https://integrate.api.nvidia.com/v1` | `/models` (UNVERIFIED) | Bearer | https://build.nvidia.com | |
| `huggingface` | Hugging Face | chat | `https://router.huggingface.co/v1` | `/models` | Bearer | see A19 | `:cheapest`, `:fastest` |
| `vercel` | Vercel AI Gateway | chat | `https://ai-gateway.vercel.sh/v1` | `/models` | Bearer | Vercel dashboard → AI Gateway | balance `GET /credits` |
| `cloudflare-workers` | Cloudflare Workers AI | chat | `https://api.cloudflare.com/client/v4/accounts/{account}/ai/v1` | `https://api.cloudflare.com/client/v4/accounts/{account}/ai/models/search` | Bearer | Cloudflare API tokens | account ID field |
| `cloudflare-gateway` | Cloudflare AI Gateway | chat | `https://gateway.ai.cloudflare.com/v1/{account}/{gateway}/compat` | manual | Bearer | Cloudflare API tokens | model `{provider}/{model}` |
| `azure` | Microsoft Foundry / Azure OpenAI | responses | `https://{resource}.openai.azure.com/openai/v1` | manual deployments | `api-key` | Azure portal | no `api-version` |
| `bedrock` | Amazon Bedrock | responses | `https://bedrock-runtime.{region}.amazonaws.com/openai/v1` | manual, or Mantle `/models` | Bearer | https://console.aws.amazon.com/bedrock | region field |
| `sambanova` | SambaNova | chat | `https://api.sambanova.ai/v1` (UNVERIFIED) | `/models` (UNVERIFIED) | Bearer | https://cloud.sambanova.ai | editable base |

### Plan keys

| id | Name | Protocol | Base URL | Models path | Auth | Key URL | Notes |
|---|---|---|---|---|---|---|---|
| `kimi-code` | Kimi Code plan | chat | `https://api.kimi.ai/coding/v1` | seed IDs (list UNVERIFIED) | Bearer | https://www.kimi.ai/code/console | honest User-Agent |
| `minimax-plan` | MiniMax M Plan | anthropic | `https://api.minimax.io/anthropic` | as `minimax` | Bearer | https://platform.minimax.io/console/plan | quota endpoint in B7; interactive only |
| `opencode-go` | OpenCode Go | chat | `https://opencode.ai/inference/go/openai/v1` | `https://opencode.ai/inference/go/v1/models` | Bearer | https://opencode.ai/console | `x-opencode-session`; quota `…/go/v1/usage` |

### Plans through sign-in or a local agent

| id | Name | Protocol | Command or endpoint | Quota source |
|---|---|---|---|---|
| `chatgpt` | ChatGPT plan | siwc | `https://api.openai.com/v1/responses` with OAuth | link to https://chatgpt.com/settings/usage |
| `codex` | Codex agent | app-server | `codex app-server --listen stdio://` | `account/rateLimits/read` |
| `copilot` | GitHub Copilot | acp | `copilot --acp --stdio` | vendor page |
| `antigravity` | Google Antigravity | acp | `agy acp --process-per-session` | `/usage` in the CLI |
| `grok-build` | Grok Build | acp | `grok agent stdio` | `/usage` in the CLI |
| `mistral-vibe` | Mistral Vibe | acp | `vibe-acp` | vendor page |
| `kimi-cli` | Kimi Code CLI | acp | `kimi acp` | vendor page |
| `qwen-code` | Qwen Code | acp | `npx @qwen-code/qwen-code --acp` | vendor page |
| `opencode` | OpenCode | acp | `opencode acp` | depends on its provider |
| `acp-custom` | Any ACP agent | acp | user supplied, or from the registry | `quota/status` if advertised |

### Local

| id | Name | Protocol | Base URL | Models | Notes |
|---|---|---|---|---|---|
| `apple` | Apple Intelligence | apple | on device | n/a | macOS 26+; PCC and images on 27+ |
| `ollama` | Ollama | chat | `http://localhost:11434/v1` | `http://localhost:11434/api/tags` + `/api/show` | no key |
| `lmstudio` | LM Studio | chat | `http://localhost:1234/v1` | `http://localhost:1234/api/v1/models` | optional Bearer |
| `llamacpp` | llama.cpp | chat | `http://localhost:9931/v1` | `/models` | also probe 8080 |
| `vllm` | vLLM | chat | `http://localhost:8000/v1` (port UNVERIFIED) | `/models` | optional Bearer |
| `litellm` | LiteLLM proxy | chat | `http://localhost:4000` | `/models`, `/model/info` | company gateway |
| `openai-compatible` | Custom | chat or responses | user supplied | `/models` | custom headers |

**Do not ship:** GitHub Models (retired), Vertex with a pasted key, "Sign in with Claude", Google AI Ultra direct (until Google lists Aster), direct Grok OAuth, a Z.ai Coding Plan preset.

---

## Open items

**Need the project owner** (outward-facing, not done):

1. Google AI Ultra pilot application: https://aistudio.google.com/docs/google-ai-ultra-coding-app-interest
2. If Aster will be paid or closed source: OpenAI's interest form, before release.
3. Ask Anthropic whether a third-party UI over the user's own signed-in Claude Code is acceptable, and accept the Commercial Terms if Aster runs that binary.
4. Written permission from SpaceXSI for direct Grok OAuth, if wanted.
5. Request the Apple Private Cloud Compute entitlement.

**UNVERIFIED, test with a real key or device:** SambaNova base URL; Together `/models` shape; NVIDIA hosted `/v1/models`; Alibaba `/models`; Kimi Code model listing; Azure `/models` semantics; vLLM port and `max_model_len`; Groq context field; exact Mistral and Cerebras rate-limit header names; Copilot quota method; key-page URLs marked above; OpenAI Responses and Chat event names; Apple `ResponseStream` snapshots and PCC entitlement rules; live models.dev JSON nesting.
