import AsterKit
import Foundation

struct MailHeader: Sendable, Hashable, Identifiable {
    var id: MailID
    /// The RFC 5322 message id: the same in every mailbox and after a restart.
    var messageID: String
    var subject: String
    var sender: String
    var date: Date?
    var read: Bool
}

struct MailContent: Sendable, Hashable {
    var header: MailHeader
    var to: String
    var cc: String
    var replyTo: String
    var body: String
    var attachments: [String]
}

struct OutgoingMail: Sendable, Hashable {
    var to: [String]
    var cc: [String] = []
    var bcc: [String] = []
    var subject: String
    var body: String
    /// Real paths of files the person allowed.
    var attachments: [String] = []

    static let mostRecipients = 50, longestBody = 100_000

    /// Trims the addresses and refuses anything that is not a plain address: a name or a line break
    /// in there could add a recipient nobody approved.
    func checked() throws -> OutgoingMail {
        var copy = self
        copy.to = Self.trimmed(to); copy.cc = Self.trimmed(cc); copy.bcc = Self.trimmed(bcc)
        copy.subject = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        for address in copy.to + copy.cc + copy.bcc where !Self.isAddress(address) { throw AsterError(.invalidInput, LF("«%@» no es una dirección de correo válida.", address.brief(80))) }
        guard copy.to.count + copy.cc.count + copy.bcc.count <= Self.mostRecipients else { throw AsterError(.invalidInput, LF("Son demasiados destinatarios. El máximo es %@.", "\(Self.mostRecipients)")) }
        guard body.count <= Self.longestBody, copy.subject.count <= 900 else { throw AsterError(.invalidInput, L("El correo es demasiado largo.")) }
        return copy
    }
    private static func trimmed(_ list: [String]) -> [String] { list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    static func isAddress(_ text: String) -> Bool {
        text.count <= 254 && text.wholeMatch(of: /[^\s@<>()\[\],;:"\\]+@[^\s@<>()\[\],;:"\\.]+(\.[^\s@<>()\[\],;:"\\.]+)+/) != nil
    }
}

/// Where a message is: Mail numbers its messages, and finding one needs its mailbox.
struct MailID: Sendable, Hashable {
    var box: MailBox
    var number: Int
    init(box: MailBox, number: Int) { self.box = box; self.number = number }
    init?(_ text: String) {
        guard let split = text.firstIndex(of: ":"), let number = Int(text[..<split]), number > 0, let box = MailBox(String(text[text.index(after: split)...])) else { return nil }
        self.box = box; self.number = number
    }
    var text: String { "\(number):\(box.text)" }
}

enum MailBox: Sendable, Hashable {
    case inbox, sent
    /// Any other mailbox, by its name in Mail.
    case named(String)
    init?(_ text: String) {
        switch text {
        case "inbox": self = .inbox
        case "sent": self = .sent
        default:
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 200 else { return nil }
            self = .named(name)
        }
    }
    var text: String { switch self { case .inbox: "inbox"; case .sent: "sent"; case .named(let name): name } }
}

protocol MailService: Sendable {
    /// Newest messages of the inbox of every account, without opening Mail: empty when it is closed.
    func newest(limit: Int) async throws -> [MailHeader]
    func search(_ text: String, in box: MailBox, days: Int, unread: Bool) async throws -> [MailHeader]
    func read(_ id: MailID) async throws -> MailContent
    /// The beginning of the text of several messages, by id.
    func excerpts(_ ids: [MailID], length: Int) async throws -> [MailID: String]
    /// `shown`: opens the draft in a window. Otherwise it is saved in Drafts.
    func draft(_ mail: OutgoingMail, shown: Bool) async throws
    /// Opens a reply with the original quoted, for the person to review and send.
    func draftReply(to id: MailID, body: String, all: Bool, attachments: [String]) async throws
    func send(_ mail: OutgoingMail) async throws
    func changes() -> AsyncStream<Void>
}
