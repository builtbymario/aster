import AsterKit
import Foundation

/// Time and chance, so tests neither wait nor guess.
struct RouterTime: Sendable {
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// 0…1.
    var random: @Sendable () -> Double = { Double.random(in: 0...1) }
}

/// Limits how many requests a connection serves at once; the rest wait in order.
final class RequestSlots: Sendable {
    private struct State {
        var busy: [String: Int] = [:]
        var waiting: [String: [(id: UUID, resume: CheckedContinuation<Bool, Never>)]] = [:]
    }
    private let state = Locked(State())

    func acquire(_ key: String, limit: Int) async throws {
        let id = UUID()
        let isGranted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer: Bool? = state.withLock { state in
                    if Task.isCancelled { return false }
                    if state.busy[key, default: 0] < limit { state.busy[key, default: 0] += 1; return true }
                    state.waiting[key, default: []].append((id, continuation))
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let waiter = state.withLock { state in state.waiting[key]?.firstIndex { $0.id == id }.flatMap { state.waiting[key]?.remove(at: $0) } }
            waiter?.resume.resume(returning: false)
        }
        guard isGranted else { throw CancellationError() }
    }
    func release(_ key: String) {
        // The slot passes straight to the next one in line, so nobody can jump the queue.
        let next = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            if let first = state.waiting[key]?.first { state.waiting[key]?.removeFirst(); return first.resume }
            state.busy[key, default: 1] -= 1
            return nil
        }
        next?.resume(returning: true)
    }
}

/// Stops asking a connection that keeps failing, and tries it again after a pause with one request.
/// Being offline does not count: that fails at once and says nothing about the provider.
final class CircuitBreaker: Sendable {
    enum State: Sendable, Equatable {
        case ready
        /// The provider said how long to wait.
        case paused(TimeInterval)
        /// It keeps failing.
        case broken(TimeInterval)
    }
    private struct Circuit { var failures = 0; var pausedUntil: Date?; var brokenUntil: Date?; var isProbing = false }
    private static let limit = 5, pause: TimeInterval = 30
    private let circuits = Locked<[String: Circuit]>([:])

    /// Answering `.ready` on a broken connection lets this one request through as a probe: tell how it ended.
    func enter(_ connection: String, now: Date) -> State {
        circuits.withLock { circuits in
            guard var circuit = circuits[connection] else { return .ready }
            if let until = circuit.pausedUntil, until > now { return .paused(until.timeIntervalSince(now)) }
            guard let until = circuit.brokenUntil else { return .ready }
            if until > now || circuit.isProbing { return .broken(max(1, until.timeIntervalSince(now))) }
            circuit.isProbing = true
            circuits[connection] = circuit
            return .ready
        }
    }
    func succeeded(_ connection: String) { circuits.withLock { $0[connection] = nil } }
    func failed(_ connection: String, _ error: AsterError, now: Date) {
        circuits.withLock { circuits in
            var circuit = circuits[connection] ?? Circuit()
            circuit.isProbing = false
            if error.code == .rateLimited, let wait = error.retryAfter { circuit.pausedUntil = now.addingTimeInterval(min(wait, 300)) }
            if [.server, .timeout, .invalidResponse].contains(error.code) {
                circuit.failures += 1
                if circuit.failures >= Self.limit { circuit.brokenUntil = now.addingTimeInterval(Self.pause) }
            } else if error.code != .network {
                // It answered, so it is working.
                circuit.failures = 0; circuit.brokenUntil = nil
            }
            circuits[connection] = circuit
        }
    }
    /// The request ended without an answer about the provider.
    func abandoned(_ connection: String) { circuits.withLock { $0[connection]?.isProbing = false } }
}

/// This month's spending. Requests reserve their estimated cost before they start, so many at once
/// cannot pass the limit together.
actor BudgetLedger {
    private let storage: ModelStorage
    private var month: Date?
    private var spent = 0.0
    private var reserved = 0.0
    private var loading: Task<Double, Error>?
    init(storage: ModelStorage) { self.storage = storage }

    func reserve(_ estimate: Double, limit: Double, now: Date) async throws -> Bool {
        try await load(now)
        guard spent + reserved + estimate <= limit else { return false }
        reserved += estimate
        return true
    }
    func settle(reserved amount: Double, cost: Double) { reserved = max(0, reserved - amount); spent += cost }
    func total(now: Date) async throws -> Double { try await load(now); return spent }

    private func load(_ now: Date) async throws {
        let start = Calendar.current.dateInterval(of: .month, for: now)?.start ?? now
        guard month != start else { return }
        let task = loading ?? Task { [storage] in try await storage.spent(from: start, to: now) }
        loading = task
        do {
            let total = try await task.value
            // Of the callers that waited together, the first one writes; costs settled since then stay.
            if month != start { spent = total; month = start; loading = nil }
        } catch { loading = nil; throw error }
    }
}

enum TokenEstimate {
    /// Rough input size, in constant time per message part. Only used to reserve budget and when a provider reports nothing.
    static func input(_ request: ModelRequest) -> Int {
        var bytes = request.instructions.utf8.count, extra = request.tools.count * 150
        for message in request.messages {
            for part in message.parts {
                switch part {
                case .text(let text): bytes += text.utf8.count
                case .toolCall: extra += 100
                case .toolResult(let result): bytes += result.output.utf8.count; extra += result.images.count * 1500
                case .image: extra += 1500
                case .file(let blob): bytes += min(blob.data.count, 400_000)
                case .reasoning, .citation, .opaque: break
                }
            }
        }
        return bytes / 4 + extra
    }
}
