import AsterKit
import Foundation

/// What plan connections need from the app. Nothing here is a secret.
public struct PlanConfiguration: Sendable {
    /// The app's real name and version: every vendor sees who is calling.
    public var appName: String
    public var appVersion: String
    /// The client OpenAI issued to whoever distributes this build. The free, open-source app does not
    /// need one: ChatGPT registers it during the first sign-in (docs/planes.md).
    public var chatGPTClientID: String?
    /// A paid or hosted edition may not register itself: it needs `chatGPTClientID`.
    public var isCommercialEdition: Bool
    /// Private folder where agents work. Each gets an empty one of its own.
    public var folder: URL
    /// Opens the browser. False when it could not.
    public var openURL: @Sendable (URL) async -> Bool
    /// Asks before an agent runs a command or changes a file. The app joins it to its policy and
    /// approval cards; without it, everything is refused.
    public var approve: @Sendable (ApprovalRequest) async -> ApprovalDecision
    /// Where to look for installed programs and the few variables they inherit.
    public var environment: [String: String]
    var time = PlanTime()

    public init(appName: String = "Aster", appVersion: String, folder: URL, chatGPTClientID: String? = nil, isCommercialEdition: Bool = false,
                environment: [String: String] = ProcessInfo.processInfo.environment, openURL: @escaping @Sendable (URL) async -> Bool,
                approve: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .deny }) {
        self.appName = appName; self.appVersion = appVersion; self.folder = folder; self.chatGPTClientID = chatGPTClientID
        self.isCommercialEdition = isCommercialEdition; self.environment = environment; self.openURL = openURL; self.approve = approve
    }
}

/// Time and chance, replaced in tests.
struct PlanTime: Sendable {
    var now: @Sendable () -> Date = { Date() }
    var clock: any Clock<Duration> = ContinuousClock()
    /// 256 random bits as URL-safe text.
    var random: @Sendable () -> String = {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64URL
    }
}

extension Connection {
    static let backgroundField = "background"
    /// Whether the person lets this plan work while they are away. Vendors require asking.
    public var allowsBackground: Bool {
        get { fields[Self.backgroundField] == "yes" }
        set { fields[Self.backgroundField] = newValue ? "yes" : nil }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL text: String) {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}
