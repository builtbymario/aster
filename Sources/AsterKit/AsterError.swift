import Foundation

/// Errors a person may read. `message` is already localized and says what to do next.
public struct AsterError: LocalizedError, Sendable, Hashable {
    public enum Code: String, Sendable, Codable {
        case notConfigured, unauthorized, quotaExceeded, rateLimited, budgetExceeded, blockedByPolicy, denied
        case network, server, invalidResponse, modelUnavailable, contextTooLong, refused
        case notFound, invalidInput, unsupported, permissionMissing, timeout, storage, internalError
    }
    public var code: Code
    public var message: String
    /// When a rate limit or quota says how long to wait.
    public var retryAfter: TimeInterval?
    public init(_ code: Code, _ message: String, retryAfter: TimeInterval? = nil) { self.code = code; self.message = message; self.retryAfter = retryAfter }
    public var errorDescription: String? { message }
    /// Worth trying again, or trying another provider.
    public var isTransient: Bool { [.rateLimited, .network, .server, .timeout, .invalidResponse].contains(code) }
}
