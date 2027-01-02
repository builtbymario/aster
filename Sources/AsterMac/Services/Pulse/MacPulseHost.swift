import AsterKit
import AsterPulse
import Foundation

/// What Lumi knows about this Mac and the person in front of it. Everything is read when asked or
/// reported by macOS; nothing runs on a timer.
public final class MacPulseHost: PulseHost {
    private let powerReader = PowerReader()
    private let presenceReader: PresenceReader
    private let awayAfter: TimeInterval
    private let environment = EnvironmentChanges.broadcaster()
    private let notifier: CardNotifier

    /// `isListening` says whether Aster itself is using the microphone, which is not a call.
    public init(notifier: CardNotifier = CardNotifier(), awayAfter: TimeInterval = 300, isListening: @escaping @Sendable () -> Bool = { false }) {
        self.notifier = notifier; self.awayAfter = awayAfter
        presenceReader = PresenceReader(isListening: isListening)
    }

    public func power() async -> PowerState { powerReader.read() }
    public func presence() async -> Presence { presenceReader.read().presence(awayAfter: awayAfter) }
    public func environmentChanges() -> AsyncStream<Void> { environment.stream() }
    public func now() -> Date { Date() }
    public func sleep(until date: Date, tolerance: TimeInterval) async throws { try await Alarm.sleep(until: date, tolerance: tolerance) }
    public func notify(_ card: FeedCard, sound: Bool) async { await notifier.show(card, sound: sound) }

    // MARK: Notifications

    public func requestNotifications() async -> Bool { await notifier.requestPermission() }
    public func notificationsAllowed() async -> Bool { await notifier.isAllowed() }
    /// Takes away the notifications of every other card.
    public func keepNotifications(of cards: Set<UUID>) async { await notifier.keep(cards) }
}
