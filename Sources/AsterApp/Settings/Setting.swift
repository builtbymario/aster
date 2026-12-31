import AsterKit
import Foundation
import Observation

/// A value read from a service, edited on screen and saved a moment after the last change.
@Observable final class Setting<Value: Equatable & Sendable> {
    /// nil until it has been read.
    private(set) var value: Value?
    var problem: String?
    @ObservationIgnored private let write: @MainActor (Value) async throws -> Void
    @ObservationIgnored private let read: @MainActor () async -> Value
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// What is on disk, to go back to when saving fails.
    @ObservationIgnored private var stored: Value?

    init(delay: Duration = .milliseconds(350), read: @escaping @MainActor () async -> Value, write: @escaping @MainActor (Value) async throws -> Void) {
        self.read = read; self.write = write; self.delay = delay
    }
    /// Swift 6.3 crashes when it optimises the deinit of a generic class isolated to the main actor (swiftlang/swift#87462).
    nonisolated deinit {}

    func load() async { let fresh = await read(); stored = fresh; if value != fresh { value = fresh } }

    func set(_ new: Value) {
        guard new != value else { return }
        value = new; problem = nil
        saving?.cancel()
        // Holds itself on purpose: closing the window must not lose the last change.
        saving = Task { [self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            do { try await write(new); stored = new } catch { problem = error.localizedDescription; if value == new { value = stored } }
        }
    }
    func update(_ change: (inout Value) -> Void) { guard var copy = value else { return }; change(&copy); set(copy) }
    /// Waits for the pending save, if any.
    func settle() async { await saving?.value }
}
