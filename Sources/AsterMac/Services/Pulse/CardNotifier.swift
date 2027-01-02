import AsterKit
import Foundation
import UserNotifications

/// Shows cards through macOS's notification centre and reports what the person did with them.
public final class CardNotifier: NSObject, UNUserNotificationCenterDelegate, Sendable {
    /// nil outside an app bundle (tests, the command line), where UserNotifications stops the process.
    private static var center: UNUserNotificationCenter? { Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil }
    private let responses = Broadcaster<CardResponse> { _ in {} }

    /// What the person chooses on the notifications from now on. Call it before the app finishes
    /// launching, or a click that opened Aster is lost.
    public func listen() -> AsyncStream<CardResponse> {
        defer { activate() }
        return responses.stream(.unbounded)
    }
    private func activate() {
        guard let center = Self.center else { return }
        center.delegate = self
        let actions = [
            UNNotificationAction(identifier: CardResponse.Action.open.rawValue, title: L("Abrir"), options: [.foreground]),
            UNNotificationAction(identifier: CardResponse.Action.done.rawValue, title: L("Hecho"), options: []),
            UNNotificationAction(identifier: CardResponse.Action.lessLikeThis.rawValue, title: L("Menos como esto"), options: []),
        ]
        center.setNotificationCategories([UNNotificationCategory(identifier: CardNotification.category, actions: actions, intentIdentifiers: [])])
    }
    func requestPermission() async -> Bool {
        guard let center = Self.center else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
    func isAllowed() async -> Bool {
        guard let center = Self.center else { return false }
        return await withCheckedContinuation { reply in
            center.getNotificationSettings { reply.resume(returning: [.authorized, .provisional].contains($0.authorizationStatus)) }
        }
    }
    /// Without permission the card is only in Lumi's feed, which is where the person looks for it.
    func show(_ card: FeedCard, sound: Bool) async {
        guard let center = Self.center, await isAllowed() else { return }
        let shown = await delivered(center).contains(card.id.uuidString)
        let notification = CardNotification(card, sound: sound, shown: shown)
        try? await center.add(UNNotificationRequest(identifier: notification.identifier, content: Self.content(notification), trigger: nil))
    }
    func keep(_ cards: Set<UUID>) async {
        guard let center = Self.center else { return }
        let gone = await delivered(center).subtracting(cards.map(\.uuidString))
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: Array(gone)) }
    }

    private func delivered(_ center: UNUserNotificationCenter) async -> Set<String> {
        await withCheckedContinuation { reply in
            center.getDeliveredNotifications { reply.resume(returning: Set($0.map(\.request.identifier))) }
        }
    }
    static func content(_ notification: CardNotification) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title; content.body = notification.body
        content.threadIdentifier = notification.thread; content.categoryIdentifier = CardNotification.category
        content.relevanceScore = notification.relevance; content.userInfo = notification.userInfo
        content.sound = notification.sound ? .default : nil
        content.interruptionLevel = switch notification.level { case .passive: .passive; case .active: .active; case .timeSensitive: .timeSensitive }
        return content
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo as? [String: String] ?? [:]
        if let answer = CardResponse(actionIdentifier: response.actionIdentifier, isDefault: response.actionIdentifier == UNNotificationDefaultActionIdentifier, userInfo: info) {
            responses.emit(answer)
        }
        completionHandler()
    }
    /// With Aster in front, a card with sound still shows its banner; a quiet one only goes to the list.
    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.sound == nil ? [.list] : [.banner, .list, .sound])
    }
}
