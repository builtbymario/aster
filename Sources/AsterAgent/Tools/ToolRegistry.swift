import AsterKit
import Foundation

/// Every tool Aster can offer, from all its sources. When there are too many for one request, the ones that
/// come from connected services wait behind `find_tools`, and join the conversation once the model finds them.
public actor ToolRegistry: ToolProviding {
    private let core: [any ToolProviding], extra: [any ToolProviding]
    private let limit: Int
    /// What each conversation has found, oldest first so the list keeps its order between calls.
    private var found: [UUID: [String]] = [:]
    private var recent: [UUID] = []
    private static let foundLimit = 32, conversationLimit = 200
    /// Lumi must not give itself more work.
    private static let hidden: [String: Set<String>] = ["lumi": ["create_responsibility"]]

    /// `core` is always listed; `extra` only while the total stays within `limit`.
    public init(core: [any ToolProviding], extra: [any ToolProviding] = [], limit: Int = 64) { self.core = core; self.extra = extra; self.limit = limit }

    public func tools() async -> [any AgentTool] {
        let (core, extra) = await all()
        return core + extra
    }
    public func tools(feature: String, conversation: UUID) async -> [any AgentTool] {
        let hidden = Self.hidden[feature] ?? []
        var (core, extra) = await all()
        core.removeAll { hidden.contains($0.spec.name) }; extra.removeAll { hidden.contains($0.spec.name) }
        guard core.count + extra.count > limit else { return core + extra }
        let waiting = core.dropFirst(limit) + extra, byName = Dictionary(waiting.map { ($0.spec.name, $0) }, uniquingKeysWith: { first, _ in first })
        return core.prefix(limit) + [finder(Array(waiting), conversation)] + (found[conversation] ?? []).compactMap { byName[$0] }
    }

    /// The first source wins a name; a name no provider accepts would make the whole request fail.
    private func all() async -> (core: [any AgentTool], extra: [any AgentTool]) {
        var lists: [[any AgentTool]] = []
        for source in core + extra { lists.append(await source.tools()) }
        var used: Set<String> = ["find_tools"]
        let unique = lists.map { list in list.filter { ToolName.isValid($0.spec.name) && used.insert($0.spec.name).inserted } }
        return (unique.prefix(core.count).flatMap { $0 }, unique.dropFirst(core.count).flatMap { $0 })
    }

    private func finder(_ waiting: [any AgentTool], _ conversation: UUID) -> LocalTool {
        LocalTool("find_tools", "Hay \(waiting.count) herramientas más de los servicios conectados. Descríbelo con palabras clave (servicio, acción, objeto) y podrás usar las que encuentre.", effect: .readLocal,
                  [.text("query", "Qué necesitas hacer", max: 300)], title: { LF("Buscar herramientas para «%@»", $0.text("query")) }) { [weak self] arguments, _ in
            let matches = Self.rank(waiting, for: try arguments.required("query"))
            guard !matches.isEmpty else { return ToolOutput(L("Ninguna herramienta encaja. Prueba con el nombre del servicio o con otras palabras."), summary: L("Sin resultados")) }
            await self?.add(matches.map(\.spec.name), to: conversation)
            return ToolOutput(L("Ya puedes usar:") + "\n" + matches.map { "- \($0.spec.name): \($0.spec.description.oneLine.clipped(200))" }.joined(separator: "\n"), summary: LF("%@ herramientas", "\(matches.count)"))
        }
    }
    private func add(_ names: [String], to conversation: UUID) {
        let known = found[conversation] ?? []
        found[conversation] = Array((known + names.filter { !known.contains($0) }).suffix(Self.foundLimit))
        recent.removeAll { $0 == conversation }; recent.append(conversation)
        while recent.count > Self.conversationLimit { found[recent.removeFirst()] = nil }
    }
    static func rank(_ tools: [any AgentTool], for query: String, count: Int = 8) -> [any AgentTool] {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }
        }
        // The first letters are enough to join "crear", "crea" and "create".
        let wanted = Set(words(query).map { $0.prefix(5) })
        let scored = tools.enumerated().compactMap { index, tool -> (score: Int, index: Int)? in
            let name = words(tool.spec.name), text = words(tool.spec.description)
            let score = wanted.reduce(0) { total, word in total + (name.contains { $0.hasPrefix(word) } ? 4 : 0) + (text.contains { $0.hasPrefix(word) } ? 1 : 0) }
            return score > 0 ? (score, index) : nil
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }.prefix(count).map { tools[$0.index] }
    }
}

/// Names every model provider accepts: `[a-zA-Z0-9_-]{1,64}`.
enum ToolName {
    static func isValid(_ name: String) -> Bool { (1...64).contains(name.utf8.count) && name.utf8.allSatisfy(isPlain) }
    private static func isPlain(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte == 45 }
    /// A valid name from any text. When something had to be left out, a short mark of the original keeps two names apart.
    static func make(_ prefix: String, _ name: String) -> String {
        func clean(_ text: String) -> String { String(decoding: text.utf8.map { isPlain($0) ? $0 : 95 }, as: UTF8.self) }
        let head = clean(prefix), full = head + "_" + clean(name)
        if full.utf8.count <= 64, clean(name) == name { return full }
        return String(full.prefix(57)) + "_" + SHA256.hex(Array((prefix + "\n" + name).utf8)).prefix(6)
    }
}
