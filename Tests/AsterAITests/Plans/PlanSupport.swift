import AsterKit
import Foundation
#if canImport(Glibc)
import Glibc
#endif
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

/// A folder for one test, with programs written in `sh`: the container has nothing else.
final class ProgramFolder: Sendable {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("aster-plans-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("bin"), withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    @discardableResult func program(_ name: String, _ script: String) throws -> String {
        let file = url.appendingPathComponent("bin/" + name)
        try Data(("#!/bin/sh\n" + script).utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #if canImport(Glibc)
        try waitUntilNobodyWrites(file.path)
        #endif
        return file.path
    }
    #if canImport(Glibc)
    /// Linux does not run a file that somebody has open for writing, and a process that another test was
    /// starting while we wrote keeps our descriptor for an instant. A read lease is only given without writers.
    private func waitUntilNobodyWrites(_ path: String) throws {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { throw AsterError(.storage, "cannot read " + path) }
        defer { close(file) }
        let setLease: Int32 = 1024 // F_SETLEASE, which Glibc does not show to Swift.
        while fcntl(file, setLease, Int32(F_RDLCK)) != 0 {
            guard errno == EAGAIN else { throw AsterError(.storage, "no lease for \(path): \(errno)") }
            usleep(200)
        }
        _ = fcntl(file, setLease, Int32(F_UNLCK))
    }
    #endif
    /// What a program wrote with `echo … >> "$HOME/log"`.
    var log: [String] { ((try? String(contentsOf: url.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var environment: [String: String] { ["HOME": url.path, "PATH": url.path + "/bin:/usr/bin:/bin", "SECRET_KEY": "no"] }

    func configuration(clock: any Clock<Duration> = NeverClock(), openURL: @escaping @Sendable (URL) async -> Bool = { _ in true },
                       approve: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision = { _ in .deny }) -> PlanConfiguration {
        var configuration = PlanConfiguration(appVersion: "1.0", folder: url.appendingPathComponent("work"), environment: environment, openURL: openURL, approve: approve)
        configuration.time.clock = clock
        return configuration
    }
}
extension ModelProvider {
    func answer(_ request: ModelRequest) async throws -> [ModelEvent] {
        var events: [ModelEvent] = []
        for try await event in stream(request) { events.append(event) }
        return events
    }
}
func errorCode(_ work: () async throws -> Void) async -> AsterError.Code? {
    do { try await work(); return nil } catch { return (error as? AsterError)?.code }
}
