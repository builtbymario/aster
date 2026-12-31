import AsterKit
import AsterPolicy
import Testing
@testable import AsterFlow
@Test func debugOnly() async throws {
    let d = SimulatedDesktop(front: "Diana"); await d.jump(times: 5)
    let e = FlowEngine(driver: d, gate: PolicyEngine(), approvals: Approver())
    for await x in e.run(steps: Array(repeating: .press(Target("Diana"), .single), count: 4), title: "x") { if case .stepFinished(let r) = x { print("✘DBG", r.outcome, r.timing) } }
    let m = SimulatedDesktop(options: .init(messages: 480), front: "Mail")
    let e2 = FlowEngine(driver: m, gate: PolicyEngine(), approvals: Approver())
    for i in 0..<3 { for await x in e2.run("pulsa reunión del lunes \(i * 3 + 4)") { switch x { case .stepFinished(let r): print("✘DBG", r.outcome, r.timing); case .finished(let r): print("✘DBG", r.message); case .understood(_, let ms): print("✘DBG understood", ms); case .question(let q): print("✘DBG", q); e2.stop(); default: break } } }
}
