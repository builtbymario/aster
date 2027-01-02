import AsterPolicy
import Foundation

/// A checked `aster://` link. Any web page can open one, so a link only shows something or fills
/// something in: it never sends, enrolls or changes anything by itself.
public enum DeepLink: Sendable, Hashable {
    /// Ask the person before enrolling, showing the Hub's host.
    case enroll(hub: URL, code: String)
    case conversation(UUID), project(UUID)
    /// Text for the composer. Sending it is the person's choice.
    case compose(String)
    case today, activity, responsibilities

    public static let longestText = 4_000

    /// nil for a link Aster does not know or that is malformed.
    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "aster", url.absoluteString.utf8.count <= 32_000, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
        let path = parts.path.split(separator: "/")
        switch (parts.host?.lowercased(), path.count) {
        case ("enroll", 0):
            guard let (hub, code) = HubAddress.invitation(from: url), Self.isCode(code) else { return nil }
            self = .enroll(hub: hub, code: code)
        case ("chat", 1): guard let id = UUID(uuidString: String(path[0])) else { return nil }; self = .conversation(id)
        case ("project", 1): guard let id = UUID(uuidString: String(path[0])) else { return nil }; self = .project(id)
        case ("new", 0): self = .compose(TextIntake.clean(parts.queryItems?.first { $0.name == "text" }?.value ?? "", limit: Self.longestText))
        case ("today", 0): self = .today
        case ("activity", 0): self = .activity
        case ("responsibilities", 0): self = .responsibilities
        default: return nil
        }
    }
    private static func isCode(_ code: String) -> Bool {
        (4...256).contains(code.utf8.count) && code.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2D, 0x2E, 0x5F, 0x7E].contains($0) }
    }
}
