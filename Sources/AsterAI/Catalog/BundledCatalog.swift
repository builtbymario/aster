import AsterKit
import Foundation

/// Facts about known models that travel with the app: `Resources/catalog.json`, made by
/// `scripts/update-catalog.py`. Vendors' own lists rarely give prices or capabilities.
struct BundledCatalog: Sendable {
    static let shared: BundledCatalog = {
        guard let url = ResourceLocator.url("catalog.json", in: "AsterAI"), let data = try? Data(contentsOf: url), let value = try? JSONValue(parsing: data) else { return BundledCatalog([:]) }
        return BundledCatalog(value)
    }()
    let source: String
    let date: String
    private let providers: [String: [String: ModelRecord]]
    /// The same model under another seller's name.
    private let byName: [String: ModelRecord]
    private let tiers: [ModelTier: [TierPattern]]

    init(_ value: JSONValue) {
        let source = value["source"]?.string ?? "", date = value["date"]?.string ?? ""
        self.source = source; self.date = date
        providers = (value["providers"]?.object ?? [:]).mapValues { table in
            (table.object ?? [:]).reduce(into: [:]) { $0[$1.key] = Self.record($1.key, $1.value, source: source, date: date) }
        }
        var names: [String: ModelRecord] = [:]
        let vendors = ["anthropic", "openai", "google", "xai", "mistral", "deepseek", "moonshotai", "zai", "minimax", "alibaba", "cohere"]
        for vendor in vendors { for (id, record) in providers[vendor] ?? [:] where names[ModelNames.normal(id)] == nil { names[ModelNames.normal(id)] = record } }
        byName = names
        tiers = (value["tiers"]?.object ?? [:]).reduce(into: [:]) { result, entry in
            if let tier = ModelTier(rawValue: entry.key) { result[tier] = (entry.value.array ?? []).compactMap(\.string).map(TierPattern.init) }
        }
    }

    private static func record(_ id: String, _ entry: JSONValue, source: String, date: String) -> ModelRecord {
        func pricing(_ list: ArraySlice<JSONValue>) -> ModelPricing? {
            let numbers = list.map(\.number)
            guard numbers.count >= 2, let input = numbers[0], let output = numbers[1] else { return nil }
            return ModelPricing(input: input, output: output, cachedInput: numbers.count > 2 ? numbers[2] : nil, cacheWrite: numbers.count > 3 ? numbers[3] : nil)
        }
        let letters: [Character: ModelCapabilities] = ["t": .tools, "v": .vision, "r": .reasoning, "w": .webSearch, "s": .structuredOutput, "f": .files, "a": .audio]
        let capabilities = (entry["k"]?.string ?? "").reduce(into: ModelCapabilities()) { if let one = letters[$1] { $0.insert(one) } }
        let info = ModelInfo(ref: ModelRef(provider: "", model: id), name: entry["n"]?.string ?? id, contextWindow: entry["c"]?.int, maxOutput: entry["o"]?.int, capabilities: capabilities,
                             pricing: entry["p"]?.array.flatMap { pricing($0[...]) }, released: entry["r"]?.string.flatMap { HTTPDate.iso($0 + "T00:00:00Z") })
        var record = ModelRecord(info, wireEfforts: (entry["e"]?.array ?? []).compactMap(\.string), deprecated: entry["d"] == true, traits: Set((entry["x"]?.array ?? []).compactMap(\.string)))
        if info.pricing != nil { record.priceSource = source; record.priceDate = date }
        if let long = entry["l"]?.array, let above = long.first?.int, let price = pricing(long.dropFirst()) { record.longPricing = .init(above: above, pricing: price) }
        return record
    }

    func records(_ provider: String) -> [ModelRecord] { (providers[provider] ?? [:]).values.sorted { $0.info.ref.model < $1.info.ref.model } }
    func pattern(for model: String, tier: ModelTier) -> (index: Int, version: [Int])? {
        let name = ModelNames.last(model).lowercased()
        for (index, pattern) in (tiers[tier] ?? []).enumerated() { if let version = pattern.version(of: name) { return (index, version) } }
        return nil
    }

    /// Completes what the provider said about a model. Its own words always win.
    func complete(_ live: ModelRecord, provider: String, kind: ConnectionKind) -> ModelRecord {
        let own = providers[provider]?[live.info.ref.model]
        guard var known = own ?? byName[ModelNames.normal(live.info.ref.model)] else { return live }
        // Another seller's price says nothing about this one, and plans and local servers have none.
        if own == nil || kind != .apiKey { known.info.pricing = nil; known.longPricing = nil; known.priceSource = nil; known.priceDate = nil }
        if own == nil { known.deprecated = false }
        return live.completed(with: known)
    }
}

extension ModelRecord {
    /// Fills what is missing from another description of the same model.
    func completed(with known: ModelRecord) -> ModelRecord {
        var result = self
        if info.name == ModelNames.readable(info.ref.model) || info.name == info.ref.model { result.info.name = known.info.name }
        result.info.contextWindow = info.contextWindow ?? known.info.contextWindow
        result.info.maxOutput = info.maxOutput ?? known.info.maxOutput
        result.info.released = info.released ?? known.info.released
        if info.pricing == nil { result.info.pricing = known.info.pricing; result.longPricing = known.longPricing; result.priceSource = known.priceSource; result.priceDate = known.priceDate }
        if !isDescribed { result.info.capabilities.formUnion(known.info.capabilities); result.isDescribed = known.isDescribed }
        if wireEfforts.isEmpty { result.wireEfforts = known.wireEfforts; result.info.efforts = known.info.efforts }
        result.traits.formUnion(traits.contains("budget") ? known.traits.subtracting(["adaptive"]) : known.traits)
        result.deprecated = deprecated || known.deprecated
        return result
    }
}

/// "gpt-*-astra": a family whose `*` is a version, so the newest member is found without an update.
struct TierPattern: Sendable {
    private let before: String, after: String, isExact: Bool
    init(_ text: String) {
        let parts = text.split(separator: "*", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        before = parts[0]; after = parts.count > 1 ? parts[1] : ""; isExact = parts.count == 1
    }
    /// nil when the name is not of this family. Variants ("-preview", "-healthcare") are not.
    func version(of name: String) -> [Int]? {
        if isExact { return name == before ? [] : nil }
        guard name.hasPrefix(before), name.hasSuffix(after), name.count > before.count + after.count else { return nil }
        let middle = name.dropFirst(before.count).dropLast(after.count)
        guard middle.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == "-") }), middle.first?.isNumber == true else { return nil }
        // Numbers this large are dates of a snapshot, not versions.
        return middle.split { $0 == "." || $0 == "-" }.compactMap { Int($0) }.filter { $0 < 1000 }
    }
}
extension ModelNames {
    static func last(_ id: String) -> String { id.lastIndex(of: "/").map { String(id[id.index(after: $0)...]) } ?? id }
    /// One spelling for "anthropic/claude-opus-5.6", "claude-opus-5-6" and "claude-opus-5-6-20261221".
    static func normal(_ id: String) -> String {
        var parts = last(id).lowercased().replacingOccurrences(of: ".", with: "-").split(separator: "-")
        if let end = parts.last, end.count == 8, end.hasPrefix("20"), end.allSatisfy(\.isNumber) { parts.removeLast() }
        if parts.count > 3, parts[parts.count - 3].count == 4, parts[parts.count - 3].hasPrefix("20"), parts.suffix(3).allSatisfy({ $0.allSatisfy(\.isNumber) }) { parts.removeLast(3) }
        if parts.last == "latest" { parts.removeLast() }
        return parts.joined(separator: "-")
    }
}
