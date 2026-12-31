import AsterKit

// Vendor facts from docs/research/providers.md (parts A, B7 and E, checked 2026-12-31).
// `note` and field labels are Spanish keys; the interface shows them with `L`.

extension ProviderPreset {
    public static let builtIn: [ProviderPreset] = cloud + planKeys + local

    public static func builtIn(_ id: String) -> ProviderPreset? { builtIn.first { $0.id == id } }

    private static let region = "Región"
    private static let account = Field("account", label: "ID de cuenta")

    private static let cloud: [ProviderPreset] = [
        .init("anthropic", "Anthropic", wire: .anthropic(), baseURL: "https://api.anthropic.com", auth: .header("x-api-key"),
              keyURL: "https://platform.claude.com/keys/api-keys", docsURL: "https://platform.claude.com/docs/en/api/overview",
              models: .get("/v1/models", .anthropic), environmentKeys: ["ANTHROPIC_API_KEY"],
              note: "Pago por uso con una clave de API. Algunos planes de Claude incluyen crédito mensual para la API."),
        .init("openai", "OpenAI", wire: .responses(), baseURL: "https://api.openai.com/v1", keyURL: "https://platform.openai.com/api-keys",
              docsURL: "https://developers.openai.com/api/reference", environmentKeys: ["OPENAI_API_KEY"], note: "Pago por uso con una clave de API."),
        .init("gemini", "Google Gemini", wire: .gemini, baseURL: "https://generativelanguage.googleapis.com", auth: .header("x-goog-api-key"),
              keyURL: "https://aistudio.google.com/apikey", docsURL: "https://aistudio.google.com/docs", models: .get("/v1beta/models", .gemini),
              environmentKeys: ["GEMINI_API_KEY", "GOOGLE_API_KEY"], note: "Clave de Google AI Studio. Google muestra lo que queda de cuota solo en su página.", catalog: "google"),
        .init("xai", "Grok", wire: .responses(.init { $0.reasoningSummary = false }), baseURL: "https://api.grok.com/v1",
              keyURL: "https://console.x.ai/team/default/api-keys", docsURL: "https://docs.grok.com", models: .get("/models", .xai), environmentKeys: ["XAI_API_KEY"],
              note: "Pago por uso con una clave de API."),
        .init("openrouter", "OpenRouter", wire: .chat(.init {
                  $0.effort = .object; $0.search = .openRouter; $0.reasoning = .details; $0.files = true; $0.cacheMarks = true
              }), baseURL: "https://openrouter.ai/api/v1", keyURL: "https://openrouter.ai/keys", docsURL: "https://openrouter.ai/docs",
              models: .get("/models", .priced(perToken: true)), quota: .openRouter, environmentKeys: ["OPENROUTER_API_KEY"],
              note: "Cientos de modelos de muchos fabricantes con una sola clave y saldo de prepago."),
        .init("mistral", "Mistral", wire: .chat(.init { $0.streamUsage = false; $0.imageURLIsString = true; $0.callIDs = .nineAlphanumerics }),
              baseURL: "https://api.mistral.ai/v1", keyURL: "https://console.mistral.ai/api-keys", docsURL: "https://docs.mistral.ai", models: .get("/models", .mistral),
              environmentKeys: ["MISTRAL_API_KEY"], note: "Empresa europea. Pago por uso con una clave de API."),
        .init("deepseek", "DeepSeek", wire: .chat(.init { $0.effort = .thinkingAndField; $0.reasoning = .content; $0.schema = .jsonObject }),
              baseURL: "https://api.deepseek.com", keyURL: "https://platform.deepseek.com/api_keys", docsURL: "https://api-docs.deepseek.com",
              quota: .deepSeek, environmentKeys: ["DEEPSEEK_API_KEY"], note: "Saldo de prepago. En hora punta cuesta el doble."),
        .init("groq", "Groq", wire: .chat(.init { $0.maxTokensField = "max_completion_tokens" }), baseURL: "https://api.groq.com/openai/v1",
              keyURL: "https://console.groq.com/keys", docsURL: "https://console.groq.com/docs", environmentKeys: ["GROQ_API_KEY"],
              note: "Modelos abiertos con respuesta muy rápida."),
        .init("cerebras", "Cerebras", wire: .chat(.init { $0.maxTokensField = "max_completion_tokens"; $0.defaultMaxTokens = 8192 }), baseURL: "https://api.cerebras.ai/v1",
              keyURL: "https://cloud.cerebras.ai", docsURL: "https://inference-docs.cerebras.ai", environmentKeys: ["CEREBRAS_API_KEY"],
              note: "Modelos abiertos con respuesta muy rápida."),
        .init("together", "Together AI", wire: .chat(), baseURL: "https://api.together.ai/v1", keyURL: "https://api.together.ai/settings/projects/~current/api-keys",
              docsURL: "https://docs.together.ai", environmentKeys: ["TOGETHER_API_KEY"], note: "Modelos abiertos en la nube.", catalog: "togetherai"),
        .init("fireworks", "Fireworks", wire: .chat(), baseURL: "https://api.fireworks.ai/inference/v1", keyURL: "https://app.fireworks.ai/settings/users/api-keys",
              docsURL: "https://docs.fireworks.ai", models: .get("https://api.fireworks.ai/v1/accounts/fireworks/models?pageSize=200", .fireworks),
              environmentKeys: ["FIREWORKS_API_KEY"], note: "Modelos abiertos en la nube.", catalog: "fireworks-ai"),
        .init("perplexity", "Perplexity", wire: .responses(.init { $0.cacheKey = false; $0.search = false; $0.reasoningSummary = false; $0.encryptedReasoning = false; $0.files = false }),
              baseURL: "https://api.perplexity.ai/orchestrator/v1", keyURL: "https://console.perplexity.ai/project/keys", docsURL: "https://docs.perplexity.ai",
              models: .get("/models", .priced(perToken: false)), environmentKeys: ["PERPLEXITY_API_KEY"], note: "Modelos de varios fabricantes con tu clave de Perplexity."),
        .init("cohere", "Cohere", wire: .chat(), baseURL: "https://api.cohere.ai/compatibility/v1", keyURL: "https://dashboard.cohere.com/api-keys", docsURL: "https://docs.cohere.com",
              models: .get("https://api.cohere.com/v1/models?endpoint=chat&page_size=1000", .cohere), environmentKeys: ["COHERE_API_KEY"], note: "Pago por uso con una clave de API."),
        .init("moonshot", "Kimi", wire: .chat(.init { $0.reasoning = .content }), baseURL: "https://api.moonshot.ai/v1", keyURL: "https://platform.kimi.ai",
              docsURL: "https://platform.kimi.ai/docs", quota: .moonshot, environmentKeys: ["MOONSHOT_API_KEY"], note: "Saldo de prepago en la plataforma de Kimi. El plan Kimi Code es otra conexión.", catalog: "moonshotai"),
        .init("alibaba", "Alibaba Model Studio", wire: .chat(.init { $0.effort = .unsupported }), baseURL: "https://{workspace}.{region}.maas.aliyuncs.com/compatible-mode/v1",
              keyURL: "https://modelstudio.console.alibabacloud.com/ap-southeast-1/model/settings/api-key", docsURL: "https://www.alibabacloud.com/help/en/model-studio",
              fields: [Field("workspace", label: "ID del espacio de trabajo"), Field("region", label: region, value: "ap-southeast-1")],
              environmentKeys: ["DASHSCOPE_API_KEY"], note: "Modelos Qwen. La clave solo vale en su región."),
        .init("zai", "Z.ai", wire: .chat(.init { $0.effort = .unsupported; $0.schema = .jsonObject; $0.reasoning = .content }), baseURL: "https://api.z.ai/api/paas/v4",
              keyURL: "https://z.ai/manage-apikey/apikey-list", docsURL: "https://docs.z.ai", models: .catalog, environmentKeys: ["ZAI_API_KEY"],
              note: "Usa una clave «Standard API». Las del Coding Plan no se permiten fuera de sus herramientas."),
        .init("minimax", "MiniMax", wire: .anthropic(.init { $0.native = false; $0.files = false }), baseURL: "https://api.minimax.io/anthropic", keyURL: "https://platform.minimax.io",
              docsURL: "https://platform.minimax.io/docs", models: .get("https://api.minimax.io/v1/models", .openAI), environmentKeys: ["MINIMAX_API_KEY"], note: "Pago por uso con una clave de API."),
        .init("nvidia", "NVIDIA NIM", wire: .chat(), baseURL: "https://integrate.api.nvidia.com/v1", keyURL: "https://build.nvidia.com", docsURL: "https://docs.api.nvidia.com/nim",
              environmentKeys: ["NVIDIA_API_KEY"], note: "Modelos abiertos alojados por NVIDIA."),
        .init("huggingface", "Hugging Face", wire: .chat(), baseURL: "https://router.huggingface.co/v1",
              keyURL: "https://huggingface.co/settings/tokens/new?ownUserPermissions=inference.serverless.write&tokenType=fineGrained", docsURL: "https://huggingface.co/docs/inference-providers",
              models: .get("/models", .huggingFace), environmentKeys: ["HF_TOKEN"], note: "Modelos abiertos en varios proveedores. El token necesita el permiso «Make calls to Inference Providers»."),
        .init("vercel", "Vercel AI Gateway", wire: .chat(.init { $0.effort = .object; $0.reasoning = .details }), baseURL: "https://ai-gateway.vercel.sh/v1",
              keyURL: "https://vercel.com/dashboard/ai-gateway", docsURL: "https://vercel.com/docs/ai-gateway", models: .get("/models", .priced(perToken: true)), quota: .vercel,
              environmentKeys: ["AI_GATEWAY_API_KEY"], note: "Modelos de muchos fabricantes con el crédito de tu equipo de Vercel."),
        .init("cloudflare-workers", "Cloudflare Workers AI", wire: .chat(), baseURL: "https://api.cloudflare.com/client/v4/accounts/{account}/ai/v1",
              keyURL: "https://dash.cloudflare.com/profile/api-tokens", docsURL: "https://developers.cloudflare.com/workers-ai",
              models: .get("https://api.cloudflare.com/client/v4/accounts/{account}/ai/models/search?per_page=100", .cloudflare), fields: [account],
              note: "Modelos abiertos en Cloudflare. El token necesita el permiso «Workers AI».", catalog: "cloudflare-workers-ai"),
        .init("cloudflare-gateway", "Cloudflare AI Gateway", wire: .chat(), baseURL: "https://gateway.ai.cloudflare.com/v1/{account}/{gateway}/compat",
              keyURL: "https://dash.cloudflare.com/profile/api-tokens", docsURL: "https://developers.cloudflare.com/ai-gateway", models: .manual,
              fields: [account, Field("gateway", label: "Puerta de enlace", value: "default")], note: "Escribe los modelos como «proveedor/modelo»."),
        .init("azure", "Microsoft Foundry", wire: .responses(), baseURL: "https://{resource}.openai.azure.com/openai/v1", auth: .header("api-key"),
              keyURL: "https://portal.azure.com", docsURL: "https://learn.microsoft.com/azure/foundry", models: .manual, fields: [Field("resource", label: "Recurso de Azure", example: "mi-empresa")],
              environmentKeys: ["AZURE_OPENAI_API_KEY"], note: "Azure OpenAI. Añade los nombres de tus implementaciones."),
        .init("bedrock", "Amazon Bedrock", wire: .responses(.init { $0.search = false; $0.cacheKey = false }), baseURL: "https://bedrock-runtime.{region}.amazonaws.com/openai/v1",
              keyURL: "https://console.aws.amazon.com/bedrock", docsURL: "https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html", models: .manual,
              fields: [Field("region", label: region, value: "us-east-1")], environmentKeys: ["AWS_BEARER_TOKEN_BEDROCK"], note: "Usa una clave de API de Bedrock y añade los modelos por su identificador."),
        .init("sambanova", "SambaNova", wire: .chat(), baseURL: "https://api.sambanova.ai/v1", keyURL: "https://cloud.sambanova.ai", docsURL: "https://docs.sambanova.ai",
              environmentKeys: ["SAMBANOVA_API_KEY"], note: "Modelos abiertos con respuesta rápida. Si no conecta, copia la dirección de tu cuenta."),
        .init("litellm", "LiteLLM", wire: .chat(), baseURL: "http://localhost:4000", auth: .optionalBearer, docsURL: "https://docs.litellm.ai", ports: [4000],
              note: "La puerta de enlace de tu empresa. Puede reenviar las peticiones a la nube."),
        .init("openai-compatible", "Compatible con OpenAI", wire: .chat(), baseURL: "", auth: .optionalBearer, note: "Cualquier servidor con la API de Chat Completions."),
        .init("hub", "Aster Hub", kind: .hub, wire: .hub, baseURL: "", models: .get("/v1/models", .hub), quota: .hub, note: "Los modelos que tu empresa ha aprobado."),
    ]

    private static let planKeys: [ProviderPreset] = [
        .init("kimi-code", "Kimi Code", kind: .plan, wire: .chat(.init { $0.reasoning = .content }), baseURL: "https://api.kimi.ai/coding/v1",
              keyURL: "https://www.kimi.ai/code/console", docsURL: "https://www.kimi.com/code/docs/en/", models: .catalog, note: "Gasta tu plan Kimi Code con una clave del plan.", catalog: "kimi-code-plan-global"),
        .init("minimax-plan", "MiniMax M Plan", kind: .plan, wire: .anthropic(.init { $0.native = false; $0.files = false }), baseURL: "https://api.minimax.io/anthropic",
              keyURL: "https://platform.minimax.io/console/plan", docsURL: "https://platform.minimax.io/docs/m-plan/intro", models: .get("https://api.minimax.io/v1/models", .openAI),
              quota: .miniMax, note: "Gasta tu M Plan. MiniMax lo permite para uso personal e interactivo.", catalog: "minimax"),
        .init("opencode-go", "OpenCode Go", kind: .plan, wire: .chat(.init { $0.sessionHeader = "x-opencode-session" }), baseURL: "https://opencode.ai/inference/go/openai/v1",
              keyURL: "https://opencode.ai/console", docsURL: "https://opencode.ai/docs/console/go", models: .get("https://opencode.ai/inference/go/v1/models", .openAI),
              quota: .openCode, note: "Gasta tu plan OpenCode Go, pensado para agentes de programación."),
    ]

    private static let local: [ProviderPreset] = [
        .init("ollama", "Ollama", kind: .local, wire: .chat(), baseURL: "http://localhost:11434/v1", auth: .optionalBearer, docsURL: "https://docs.ollama.com",
              models: .ollama, ports: [11434], note: "Modelos en este Mac, sin clave ni coste."),
        .init("lmstudio", "LM Studio", kind: .local, wire: .chat(), baseURL: "http://localhost:1234/v1", auth: .optionalBearer, docsURL: "https://lmstudio.ai/docs/developer",
              models: .get("root:/api/v1/models", .lmStudio), ports: [1234], note: "Modelos en este Mac, sin clave ni coste."),
        .init("llamacpp", "llama.cpp", kind: .local, wire: .chat(), baseURL: "http://localhost:9931/v1", auth: .optionalBearer,
              docsURL: "https://github.com/ggml-org/llama.cpp/tree/master/tools/server", ports: [9931, 8080], note: "Modelos en este Mac, sin clave ni coste."),
        .init("vllm", "vLLM", kind: .local, wire: .chat(), baseURL: "http://localhost:8000/v1", auth: .optionalBearer, docsURL: "https://docs.vllm.ai", ports: [8000],
              note: "Un servidor de modelos en este Mac o en tu red."),
    ]
}
