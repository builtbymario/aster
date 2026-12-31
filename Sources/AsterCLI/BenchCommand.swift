import AsterAgent
import AsterAI
import AsterFlow
import AsterKit
import AsterPulse
import AsterStore
import Foundation

/// Runs every module's own benchmark and compares it with its budget.
struct BenchCommand {
    private static let all: [(name: String, run: @Sendable () async throws -> [BenchmarkResult])] = [
        ("store", { try await StoreBenchmark.run() }),
        ("ai", { try await AIBenchmark.run() }),
        ("agent", { try await AgentBenchmark.run() }),
        ("flow", { try await FlowBenchmark.run() }),
        ("pulse", { await PulseBenchmark.run() }),
    ]
    private let modules: [(name: String, run: @Sendable () async throws -> [BenchmarkResult])]
    private let json: Bool

    init(_ arguments: inout Arguments) throws {
        json = arguments.flag("--json")
        let name = try arguments.text()
        modules = name.isEmpty ? Self.all : Self.all.filter { $0.name == name }
        guard !modules.isEmpty else { throw AsterError(.invalidInput, LF("No hay medidas para «%@».", name)) }
    }

    func run() async throws -> Int32 {
        var results: [BenchmarkResult] = []
        for module in modules {
            let measured = try await module.run()
            results += measured
            if !json { measured.forEach { Terminal.line(Self.row($0)) } }
        }
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            Terminal.line(String(decoding: try encoder.encode(results), as: UTF8.self))
        }
        return results.allSatisfy(\.passed) ? 0 : 1
    }
    private static func row(_ result: BenchmarkResult) -> String {
        let budget = result.budgetMS.map { String(format: " / %.1f", $0) } ?? ""
        return (result.passed ? "ok   " : "MAL  ") + result.name + String(format: "  p50 %.3f  p95 %.3f", result.medianMS, result.p95MS) + budget + " ms"
    }
}
