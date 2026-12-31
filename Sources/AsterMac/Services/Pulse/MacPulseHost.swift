import AsterKit
import AsterPulse
import Foundation
import Intents

/// What Lumi knows about this Mac and the person in front of it. Everything is read when asked or
/// reported by macOS; nothing runs on a timer.
public final class MacPulseHost: PulseHost {
    private let powerReader = PowerReader()
    private let presenceReader: PresenceReader
    private let awayAfter: TimeInterval
    private let environment = EnvironmentChanges.broadcaster()
    private let notifier = CardNotifier()

    /// `isListening` says whether Aster itself is using the microphone, which is not a call.
    public init(awayAfter: TimeInterval = 300, isListening: @escaping @Sendable () -> Bool = { false }) {
        self.awayAfter = awayAfter
        presenceReader = PresenceReader(isListening: isListening)
    }

    public func power() async -> PowerState { powerReader.read() }
    public func presence() async -> Presence { presenceReader.read().presence(awayAfter: awayAfter) }
    public func environmentChanges() -> AsyncStream<Void> { environment.stream() }
    public func now() -> Date { Date() }
    public func sleep(until date: Date, tolerance: TimeInterval) async throws { try await Alarm.sleep(until: date, tolerance: tolerance) }
    public func notify(_ card: FeedCard, sound: Bool) async { await notifier.show(card, sound: sound) }

    // MARK: Notifications

    /// Call it while the app launches: a click on a notification may be what opened Aster.
    public func activateNotifications() { notifier.activate() }
    public func requestNotifications() async -> Bool { await notifier.requestPermission() }
    public func notificationsAllowed() async -> Bool { await notifier.isAllowed() }
    /// Removes the notifications of cards that were answered inside Aster.
    public func withdrawNotifications(of cards: [UUID]) { notifier.withdraw(cards) }
    /// What the person chose on a notification. Subscribe before `activateNotifications()`.
    public func cardResponses() -> AsyncStream<CardResponse> { notifier.responses.stream(.unbounded) }

    // MARK: Focus

    /// Asks to know whether a Focus is on. Needs `NSFocusStatusUsageDescription` in the app; without it macOS would end the process.
    public func requestFocusAccess() async -> Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "NSFocusStatusUsageDescription") != nil else { return false }
        return await withCheckedContinuation { reply in
            INFocusStatusCenter.default.requestAuthorization { reply.resume(returning: $0 == .authorized) }
        }
    }
}
