import AsterKit
import Foundation

/// A feed card as a system notification, before it touches UserNotifications.
struct CardNotification: Sendable, Hashable {
    static let category = "aster.card"
    enum Level: Sendable, Hashable { case passive, active, timeSensitive }

    /// The card's id: showing the same card again replaces the notification on screen.
    var identifier: String
    /// Cards of one responsibility are grouped together.
    var thread: String
    var title: String
    var body: String
    var level: Level
    var relevance: Double
    var sound: Bool
    var userInfo: [String: String]

    /// `shown`: the same card is already on screen, so this only updates it, without sound or banner.
    init(_ card: FeedCard, sound: Bool, shown: Bool) {
        identifier = card.id.uuidString
        thread = card.responsibility?.uuidString ?? "aster.lumi"
        title = Self.plain(card.title, limit: 120)
        body = Self.plain(card.body, limit: 240)
        self.sound = sound && !shown
        level = shown ? .passive : card.kind == .decision && card.importance >= 0.8 ? .timeSensitive : sound ? .active : .passive
        relevance = min(1, max(0, card.importance))
        userInfo = ["card": card.id.uuidString]
        if let conversation = card.conversation { userInfo["conversation"] = conversation.uuidString }
        if let responsibility = card.responsibility { userInfo["responsibility"] = responsibility.uuidString }
    }

    /// Notifications show plain text: Markdown marks, links and line breaks only add noise.
    static func plain(_ text: String, limit: Int) -> String {
        let source = String(text.prefix(limit * 8))
        let unlinked = source.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        let marks = unlinked.replacingOccurrences(of: #"(?m)^\s*(#{1,6}|>|[-*+])\s+|\*\*|__|`+"#, with: "", options: .regularExpression)
        let line = marks.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= limit ? line : line.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// What the person did with a card's notification.
public struct CardResponse: Sendable, Hashable {
    public enum Action: String, Sendable, Hashable, CaseIterable {
        case open = "aster.open", done = "aster.done", lessLikeThis = "aster.less"
    }
    public var action: Action
    public var card: UUID
    public var conversation: UUID?
    public var responsibility: UUID?

    /// nil for closing the notification, or for one that Aster did not write.
    init?(actionIdentifier: String, isDefault: Bool, userInfo: [String: String]) {
        guard let action = isDefault ? .open : Action(rawValue: actionIdentifier), let card = userInfo["card"].flatMap(UUID.init) else { return nil }
        self.action = action; self.card = card
        conversation = userInfo["conversation"].flatMap(UUID.init); responsibility = userInfo["responsibility"].flatMap(UUID.init)
    }
}
