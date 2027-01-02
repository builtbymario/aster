import AsterKit
import Foundation

// What Lumi needs from the computer. AsterMac implements it; tests use fakes and a manual clock.

/// One thing that changed in the person's world, already reduced to what matters.
public struct SignalItem: Sendable, Codable, Hashable, Identifiable {
    /// Stable: the same mail or event keeps its id between reads.
    public var id: String
    public var kind: SignalKind
    public var title: String
    public var detail: String
    /// When it happens or arrived.
    public var date: Date?
    /// Who it comes from, when it comes from somebody.
    public var from: String?
    public init(id: String, kind: SignalKind, title: String, detail: String = "", date: Date? = nil, from: String? = nil) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail; self.date = date; self.from = from
    }
}

public protocol SignalSource: Sendable {
    var kind: SignalKind { get }
    /// Fires when something may have changed. Based on system notifications, never on polling.
    func changes() -> AsyncStream<Void>
    /// Relevant items now (next days of calendar, unread mail since `since`, due tasks…).
    func items(since: Date?) async throws -> [SignalItem]
}

public struct PowerState: Sendable, Hashable {
    public var onBattery: Bool
    public var lowPower: Bool
    /// The Mac is hot; leave heavy work for later.
    public var constrained: Bool
    public init(onBattery: Bool = false, lowPower: Bool = false, constrained: Bool = false) { self.onBattery = onBattery; self.lowPower = lowPower; self.constrained = constrained }
}

public enum Presence: String, Sendable, Codable, Hashable {
    case active, away
    /// In a call or presenting: only urgent things interrupt. A Focus needs nothing here: macOS already silences.
    case busy
}

public protocol PulseHost: Sendable {
    func power() async -> PowerState
    func presence() async -> Presence
    /// Fires on wake, unlock, network back, power change, or when the clock or the time zone changes.
    func environmentChanges() -> AsyncStream<Void>
    /// Shows a system notification for a card, or updates the one already shown.
    func notify(_ card: FeedCard, sound: Bool) async
    /// Sleeps until the date with the tolerance the system may use to group wake-ups.
    func sleep(until date: Date, tolerance: TimeInterval) async throws
    func now() -> Date
    /// The person's time zone now: it changes when they travel.
    func timeZone() -> TimeZone
}
extension PulseHost {
    public func timeZone() -> TimeZone { .current }
}
