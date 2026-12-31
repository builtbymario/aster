import AsterKit
import Foundation

/// The few things the model layer keeps: settings, caches and usage. In the workspace, or only in
/// memory for benchmarks and tests.
struct ModelStorage: Sendable {
    private let workspace: (any WorkspaceStore)?
    private let memory = Locked<(values: [String: Data], usage: [UsageRecord])>(([:], []))
    init(_ workspace: (any WorkspaceStore)? = nil) { self.workspace = workspace }

    func value<T: Codable & Sendable>(_ type: T.Type, for key: String) async throws -> T? {
        if let workspace { return try await workspace.value(type, for: key) }
        return try memory.withLock { $0.values[key] }.map { try JSONDecoder().decode(type, from: $0) }
    }
    func set<T: Codable & Sendable>(_ value: T?, for key: String) async throws {
        if let workspace { return try await workspace.set(value, for: key) }
        let data = try value.map { try JSONEncoder().encode($0) }
        memory.withLock { $0.values[key] = data }
    }
    func record(_ usage: UsageRecord) async throws {
        if let workspace { return try await workspace.record(usage) }
        memory.withLock { $0.usage.append(usage) }
    }
    func spent(from: Date, to: Date) async throws -> Double {
        if let workspace { return try await workspace.usage(from: from, to: to, by: .provider).reduce(0) { $0 + $1.cost } }
        return memory.withLock { $0.usage }.filter { $0.date >= from && $0.date <= to }.reduce(0) { $0 + ($1.cost ?? 0) }
    }
    /// Only what was kept in memory.
    var recorded: [UsageRecord] { memory.withLock { $0.usage } }
}
