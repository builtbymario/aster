import Foundation

/// One measured thing. `aster bench` prints these and CI compares them with their budgets.
public struct BenchmarkResult: Sendable, Codable, Hashable {
    public var name: String
    public var samples: Int
    public var medianMS: Double
    public var p95MS: Double
    /// The limit for `p95MS`; nil when the result is informative.
    public var budgetMS: Double?
    /// What is and is not included in the measure.
    public var note: String
    public var passed: Bool { budgetMS.map { p95MS <= $0 } ?? true }
    public init(name: String, milliseconds: [Double], budgetMS: Double? = nil, note: String = "") {
        let sorted = milliseconds.sorted()
        func rank(_ q: Double) -> Double { sorted.isEmpty ? 0 : sorted[max(0, Int((Double(sorted.count) * q).rounded(.up)) - 1)] }
        self.name = name; samples = sorted.count; medianMS = rank(0.5); p95MS = rank(0.95); self.budgetMS = budgetMS; self.note = note
    }
}

public enum Benchmark {
    /// Runs `body` a few times to warm up and then `count` measured times.
    public static func measure(_ name: String, count: Int = 100, warmup: Int = 5, budgetMS: Double? = nil, note: String = "", _ body: () async throws -> Void) async rethrows -> BenchmarkResult {
        for _ in 0..<warmup { try await body() }
        var times: [Double] = []; times.reserveCapacity(count)
        let clock = ContinuousClock()
        for _ in 0..<count {
            let elapsed = try await clock.measure { try await body() }
            times.append(elapsed.milliseconds)
        }
        return BenchmarkResult(name: name, milliseconds: times, budgetMS: budgetMS, note: note)
    }
}

extension Duration {
    public var milliseconds: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}
