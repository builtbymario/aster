import AsterKit
import Foundation
@testable import AsterAI

/// Time that never passes: only a cancellation ends a wait.
struct NeverClock: Clock {
    typealias Instant = ContinuousClock.Instant
    let now = ContinuousClock.now
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        // Ends only by cancellation: no test lasts an hour.
        try await Task.sleep(for: .seconds(3600))
    }
}
/// Time that passes at once.
struct ImmediateClock: Clock {
    typealias Instant = ContinuousClock.Instant
    let now = ContinuousClock.now
    var minimumResolution: Duration { .zero }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws { try Task.checkCancellation() }
}

/// A Keychain that can be told to refuse writes.
final class FragileSecrets: SecretStore {
    let base: MemorySecrets
    let fails = Locked(false)
    init(_ base: MemorySecrets) { self.base = base }
    func secret(_ account: String) async throws -> String? { base.secret(account) }
    func setSecret(_ value: String?, for account: String) async throws {
        if fails.current { throw AsterError(.storage, "locked") }
        base.setSecret(value, for: account)
    }
}
