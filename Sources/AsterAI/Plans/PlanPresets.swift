import AsterKit

// Verdicts and pages from docs/research/providers.md, part B, checked on 2026-12-31. A plan is here only
// if its vendor's published terms allow it in a third-party app.

extension AgentPlan {
    static let codex = AgentPlan(id: "codex", name: "Codex", plan: "Plan de ChatGPT", dialect: .codex, executables: ["codex"], arguments: ["app-server"], signIn: .browser,
                                 installURL: "https://learn.chatgpt.com/docs/codex", policyURL: "https://learn.chatgpt.com/docs/app-server",
                                 note: "Usa tu plan de ChatGPT con el Codex instalado en este Mac, y muestra lo que queda de cada límite.")
    static let all: [AgentPlan] = [
        codex,
        AgentPlan(id: "copilot", name: "GitHub Copilot", plan: "Plan de GitHub Copilot", executables: ["copilot"], arguments: ["--acp", "--stdio"], signIn: .terminal(["login"]),
                  installURL: "https://github.com/features/copilot/cli", policyURL: "https://docs.github.com/en/copilot/reference/copilot-cli-reference/acp-server",
                  note: "Usa tu plan de Copilot con su programa oficial. GitHub ofrece esta conexión en vista previa."),
        AgentPlan(id: "antigravity", name: "Google Antigravity", plan: "Google AI Pro o Ultra", executables: ["agy"], arguments: ["acp", "--process-per-session"], signIn: .method("oauth-personal"),
                  installURL: "https://antigravity.google/docs/cli", policyURL: "https://antigravity.google/terms",
                  note: "Usa tu plan de Google AI con su programa oficial. Google solo lo permite conversando.", isInteractiveOnly: true),
        AgentPlan(id: "grok-build", name: "Grok", plan: "SuperGrok o X Premium", executables: ["grok"], arguments: ["--no-auto-update", "agent", "stdio"], signIn: .terminal(["login"]),
                  installURL: "https://x.ai/cli", policyURL: "https://docs.grok.com/build/overview", note: "Usa tu plan de Grok con su programa oficial.",
                  savedSignIn: "cached_token", hasLateUpdates: true),
        AgentPlan(id: "mistral-vibe", name: "Mistral Vibe", plan: "Mistral Pro, Max o Team", executables: ["vibe-acp"], arguments: [], signIn: .terminal(["--setup"]),
                  installURL: "https://mistral.ai/vibe", policyURL: "https://docs.mistral.ai/admin/billing-usage/subscriptions",
                  note: "Usa tu plan de Mistral con su programa oficial. Su equipo acepta este uso, aunque sus condiciones no lo mencionan. Una clave de API gastaría otro cupo."),
        AgentPlan(id: "kimi-cli", name: "Kimi", plan: "Plan de Kimi", executables: ["kimi"], arguments: ["acp"], signIn: .terminal(["login"]),
                  installURL: "https://www.kimi.com/code/docs/en/", policyURL: "https://www.kimi.com/code/docs/en/kimi-code-cli/reference/kimi-acp.html",
                  note: "Usa tu plan de Kimi con su programa oficial.", hasLateUpdates: true),
        AgentPlan(id: "qwen-code", name: "Qwen Code", plan: "Plan de Alibaba Cloud", executables: ["qwen"], arguments: ["--acp"], signIn: .terminal([]),
                  installURL: "https://github.com/QwenLM/qwen-code", policyURL: "https://www.alibabacloud.com/help/en/model-studio/token-plan-overview",
                  note: "Usa tu plan de Alibaba con su programa oficial. Entra con la orden /auth."),
        AgentPlan(id: "minimax-code", name: "MiniMax Code", plan: "MiniMax M Plan", executables: ["code-acp"], arguments: ["acp"], signIn: .terminal(["login", "--region", "global"]),
                  installURL: "https://www.npmjs.com/package/@minimax-ai/code-acp", policyURL: "https://platform.minimax.io/docs/m-plan/usage-rules",
                  note: "Usa tu M Plan con su programa oficial. MiniMax solo lo permite conversando.", isInteractiveOnly: true),
        AgentPlan(id: "opencode", name: "OpenCode", plan: "OpenCode Go y otros planes", executables: ["opencode"], arguments: ["acp"],
                  // Out of the box OpenCode runs every tool without asking; the last rule wins, over the person's own too.
                  environment: ["OPENCODE_PERMISSION": #"{"*":"ask"}"#], signIn: .terminal(["auth", "login"]),
                  installURL: "https://opencode.ai/docs", policyURL: "https://opencode.ai/docs/acp", note: "Usa los planes que hayas conectado en OpenCode, como OpenCode Go o GLM."),
    ]
    /// Where the terminal command to sign in lives, when it is not the program Aster talks to.
    var signInExecutables: [String] { id == "mistral-vibe" ? ["vibe"] : executables }
}

/// A plan people ask about that no third-party app may use, with the honest reason and another way.
struct ForbiddenPlan: Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var plan: String
    var reason: String
    var policyURL: String
    /// The preset that does work, if any.
    var alternative: String?
    var alternativeURL: String?

    static let all: [ForbiddenPlan] = [
        .init(id: "claude-plan", name: "Claude", plan: "Claude Pro, Max, Ultra, Team o Enterprise",
              reason: "Anthropic no permite que otras apps usen la sesión de Claude ni la cuota de sus planes. La alternativa es una clave de API: Max, Ultra y Team incluyen cada mes crédito para la API, que se activa en Ajustes › Facturación de claude.ai.",
              policyURL: "https://code.claude.com/docs/en/legal-and-compliance", alternative: "anthropic", alternativeURL: "https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers"),
        .init(id: "glm-plan", name: "GLM Coding Plan", plan: "Z.ai",
              reason: "Z.ai limita este plan a las herramientas de programación de su lista, y Aster no está en ella. Puedes usarlo a través de OpenCode o conectar una clave de API estándar.",
              policyURL: "https://docs.z.ai/devpack/usage-policy", alternative: "zai", alternativeURL: "https://docs.z.ai/devpack/tool/others"),
        .init(id: "alibaba-plan", name: "Alibaba Coding Plan", plan: "Alibaba Cloud",
              reason: "Alibaba solo admite la clave de este plan en herramientas de programación. Úsalo a través de Qwen Code o conecta una clave de API.",
              policyURL: "https://www.alibabacloud.com/help/en/model-studio/coding-plan", alternative: "qwen-code", alternativeURL: nil),
    ]
}

/// Rules of the plans that work with a key of their own (their presets live with the other keys).
struct KeyPlan: Sendable, Hashable {
    var preset: String
    var plan: String
    var policyURL: String
    var isInteractiveOnly = false

    static let all: [KeyPlan] = [
        .init(preset: "kimi-code", plan: "Plan de Kimi", policyURL: "https://www.kimi.com/code/docs/en/third-party-tools/other-coding-agents.html"),
        .init(preset: "minimax-plan", plan: "MiniMax M Plan", policyURL: "https://platform.minimax.io/docs/m-plan/usage-rules", isInteractiveOnly: true),
        .init(preset: "opencode-go", plan: "OpenCode Go", policyURL: "https://opencode.ai/docs/console/go"),
    ]
}
