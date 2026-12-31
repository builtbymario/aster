import AsterKit

/// A subscription a person may already have, and what its vendor lets other apps do with it.
/// Source of each verdict: docs/research/providers.md, "Plans".
nonisolated struct PlanOffer: Identifiable, Hashable, Sendable {
    enum Way: Hashable, Sendable {
        /// The vendor's own page or installed app deals with the sign-in.
        case signIn
        /// A key of the plan itself.
        case preset(String)
        /// The vendor does not allow it. `instead` is the preset that does work.
        case notAllowed(instead: String)
    }
    var id: String
    var name: String
    var way: Way
    /// How it connects, or why it cannot.
    var how: String
    /// What it spends and what Aster can show about it.
    var quota = ""

    var allowed: Bool { if case .notAllowed = way { false } else { true } }

    static var known: [PlanOffer] {
        [
            PlanOffer(id: "chatgpt", name: "ChatGPT", way: .signIn, how: L("Inicias sesión en la página de OpenAI y Aster usa tu plan."), quota: L("Gasta el límite de tu plan. Aster te enseña lo que queda.")),
            PlanOffer(id: "copilot", name: "GitHub Copilot", way: .signIn, how: L("A través de la app oficial de Copilot instalada en este Mac."), quota: L("Gasta las peticiones de tu plan.")),
            PlanOffer(id: "antigravity", name: "Google AI Pro y Ultra", way: .signIn, how: L("A través de Antigravity, la app oficial de Google."), quota: L("Gasta el límite de tu plan.")),
            PlanOffer(id: "grok", name: "SuperGrok y X Premium", way: .signIn, how: L("A través de Grok Build, la app oficial de xAI."), quota: L("Gasta el límite de tu plan.")),
            PlanOffer(id: "mistral-vibe", name: "Mistral Pro y Team", way: .signIn, how: L("A través de Mistral Vibe, la app oficial."), quota: L("Gasta el límite de tu plan.")),
            PlanOffer(id: "kimi-code", name: "Kimi Code", way: .preset("kimi-code"), how: L("Con una clave de tu plan."), quota: L("Gasta el límite de tu plan.")),
            PlanOffer(id: "minimax-plan", name: "MiniMax M Plan", way: .preset("minimax-plan"), how: L("Con una clave de tu plan, para uso personal."), quota: L("Aster te enseña lo que queda.")),
            PlanOffer(id: "opencode-go", name: "OpenCode Go", way: .preset("opencode-go"), how: L("Con una clave de tu plan."), quota: L("Aster te enseña lo que queda.")),
            PlanOffer(id: "claude", name: "Claude Pro y Max", way: .notAllowed(instead: "anthropic"), how: L("Anthropic no permite usar este plan desde otras apps. Usa una clave de API: algunos planes incluyen crédito mensual.")),
            PlanOffer(id: "glm", name: "GLM Coding Plan", way: .notAllowed(instead: "zai"), how: L("Z.ai solo permite este plan en sus herramientas. Usa una clave «Standard API».")),
        ]
    }
}
