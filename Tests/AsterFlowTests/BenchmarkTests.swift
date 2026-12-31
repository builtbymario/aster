import Testing
@testable import AsterFlow

@Suite struct FlowBenchmarkTests {
    /// Budgets are for release builds; here it only has to run and say what it measures.
    @Test func everyResultSaysWhatItMeasures() async throws {
        let results = try await FlowBenchmark.run()
        for result in results { print("bench \(result.name) median \(result.medianMS) p95 \(result.p95MS) budget \(result.budgetMS ?? 0) n \(result.samples)") }
        #expect(results.map(\.name) == ["flow.reflex", "flow.stream", "flow.index", "flow.match", "flow.encode", "flow.diff", "flow.first-action", "flow.ten-steps", "flow.moving-target"])
        #expect(results.allSatisfy { !$0.note.isEmpty && $0.samples > 0 })
    }
}
