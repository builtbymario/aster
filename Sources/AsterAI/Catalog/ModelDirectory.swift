import AsterKit
import Foundation

/// A model with what the picker and the adapters need beyond `ModelInfo`.
public struct ModelRecord: Sendable, Codable, Hashable, Identifiable {
    public var info: ModelInfo
    /// Effort levels exactly as the vendor writes them ("xhigh"). `info.efforts` is their translation.
    public var wireEfforts: [String]
    /// False for embeddings, images, speech… hidden unless the person asks for everything.
    public var isChat: Bool
    /// Who makes the model when the connection resells others (Hub, routers).
    public var vendor: String?
    public var deprecated: Bool
    /// Whether `info.capabilities` is known. When false, adapters send everything and let the server decide.
    public var isDescribed: Bool
    /// Small facts only an adapter needs, such as "adaptive" (thinking) or "remote" (a cloud model behind a local server).
    public var traits: Set<String>
    /// Where the price comes from and when it was checked; nil when the provider itself reports it.
    public var priceSource: String?
    public var priceDate: String?
    /// Some models cost more once the prompt passes a size.
    public var longPricing: LongPricing?
    public struct LongPricing: Sendable, Codable, Hashable {
        public var above: Int
        public var pricing: ModelPricing
    }
    public var id: String { info.id }
    /// US dollars; nil when the price is unknown.
    public func cost(_ usage: TokenUsage) -> Double? {
        if let longPricing, usage.input > longPricing.above { return usage.cost(longPricing.pricing) }
        return info.pricing.map(usage.cost)
    }
    public init(_ info: ModelInfo, wireEfforts: [String] = [], isChat: Bool = true, vendor: String? = nil, deprecated: Bool = false, isDescribed: Bool = true, traits: Set<String> = [], priceSource: String? = nil, priceDate: String? = nil) {
        self.info = info; self.wireEfforts = wireEfforts; self.isChat = isChat; self.vendor = vendor; self.deprecated = deprecated
        self.isDescribed = isDescribed; self.traits = traits
        self.priceSource = priceSource; self.priceDate = priceDate
        if info.efforts.isEmpty { self.info.efforts = EffortScale.efforts(from: wireEfforts) }
    }
}

/// What is known now about each model, readable without waiting. The catalog writes it; adapters and
/// the router read it for every request.
public final class ModelDirectory: Sendable {
    private let records = Locked<[String: [String: ModelRecord]]>([:])
    public init() {}
    public func record(_ ref: ModelRef) -> ModelRecord? { records.withLock { $0[ref.provider]?[ref.model] } }
    public func replace(_ list: [ModelRecord], connection: String) {
        let table = Dictionary(list.map { ($0.info.ref.model, $0) }, uniquingKeysWith: { $1 })
        records.withLock { $0[connection] = table }
    }
    public func remove(connection: String) { records.withLock { $0[connection] = nil } }
}

/// Aster's five effort levels against the names vendors use.
enum EffortScale {
    private static let names = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]
    private static func rank(_ effort: Effort) -> Int {
        switch effort { case .minimal: 1; case .low: 2; case .medium: 3; case .high: 4; case .max: 6 }
    }
    static func efforts(from wire: [String]) -> [Effort] {
        let ranks = Set(wire.compactMap(names.firstIndex(of:)))
        return Effort.allCases.filter { $0 == .max ? ranks.contains(5) || ranks.contains(6) : ranks.contains(rank($0)) }
    }
    /// The nearest level the model accepts, the lower one on a tie. With an unknown list, a level every
    /// reasoning model understands.
    static func wire(_ effort: Effort, supported: [String]) -> String {
        let wanted = rank(effort)
        let known = supported.compactMap { name in names.firstIndex(of: name).map { (name, $0) } }
        guard let best = known.min(by: { (abs($0.1 - wanted), $0.1) < (abs($1.1 - wanted), $1.1) }) else {
            return names[min(max(wanted, 2), 4)]
        }
        return best.0
    }
}
