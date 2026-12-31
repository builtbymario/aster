import AsterKit
import Foundation

public enum LumiFeedback: String, Sendable, Codable, Hashable, CaseIterable { case useful, notUseful, lessLikeThis }

/// What the person thought of past cards, by responsibility, sender and kind. It fades with time.
struct FeedbackMemory: Sendable, Codable, Hashable {
    private struct Mark: Sendable, Codable, Hashable { var value: Double; var date: Date }
    private var marks: [String: Mark] = [:]
    private static let halfLife: TimeInterval = 60 * 86_400, limit = 300

    /// A sender below this is left out before any model reads it.
    static let muted = -0.6

    mutating func add(_ feedback: LumiFeedback, keys: [String], now: Date) {
        for key in keys {
            // "Less like this" is about the topic or the sender; a whole kind only drifts slowly.
            let broad = key.hasPrefix("kind:")
            let step = switch feedback { case .useful: broad ? 0.1 : 0.35; case .notUseful: broad ? -0.05 : -0.3; case .lessLikeThis: broad ? -0.1 : -0.8 }
            marks[key] = Mark(value: min(max(value(key, now: now) + step, -1), 1), date: now)
        }
        while marks.count > Self.limit, let oldest = marks.min(by: { $0.value.date < $1.value.date })?.key { marks[oldest] = nil }
    }
    func value(_ key: String, now: Date) -> Double {
        guard let mark = marks[key] else { return 0 }
        return mark.value * pow(0.5, max(0, now.timeIntervalSince(mark.date)) / Self.halfLife)
    }
    /// The strongest opinion wins; opinions on both sides cancel out.
    func affinity(_ keys: [String], now: Date) -> Double {
        let values = keys.map { value($0, now: now) }
        return max(-1, min(1, (values.max() ?? 0).clampedPositive + (values.min() ?? 0).clampedNegative))
    }
}
private extension Double {
    var clampedPositive: Double { max(0, self) }
    var clampedNegative: Double { min(0, self) }
}
