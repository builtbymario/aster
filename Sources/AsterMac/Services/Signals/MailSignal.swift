import AsterKit
import AsterPulse
import Foundation

/// Unread messages that arrived since the last look: who, what about and the first lines.
struct MailSignal: SignalSource {
    let service: any MailService
    var now: @Sendable () -> Date = { Date() }
    static let perAccount = 40, most = 30, excerpts = 10, excerptLength = 600
    /// After days without looking, old mail is not news.
    static let oldest: TimeInterval = 3 * 86_400
    let kind = SignalKind.mail
    func changes() -> AsyncStream<Void> { service.changes() }
    func items(since: Date?) async throws -> [SignalItem] {
        let from = max(since ?? .distantPast, now().addingTimeInterval(-Self.oldest))
        var seen: Set<String> = []
        // The same message can be in the inbox of two accounts.
        let fresh = try await service.newest(limit: Self.perAccount).filter { mail in !mail.read && (mail.date ?? .distantPast) > from && seen.insert(Self.key(mail)).inserted }.prefix(Self.most)
        let texts = (try? await service.excerpts(fresh.prefix(Self.excerpts).map(\.id), length: Self.excerptLength)) ?? [:]
        return fresh.map { SignalItem(id: Self.key($0), kind: .mail, title: $0.subject.brief(200), detail: (texts[$0.id] ?? "").brief(Self.excerptLength), date: $0.date, from: $0.sender.brief(150)) }
    }
    private static func key(_ mail: MailHeader) -> String { mail.messageID.isEmpty ? mail.id.text : mail.messageID }
}
