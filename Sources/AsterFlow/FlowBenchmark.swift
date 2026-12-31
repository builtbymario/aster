import AsterKit
import AsterPolicy
import Foundation

/// How long Estela's own work takes. Every note says what is in the number: none includes a real
/// app, the network or a model.
public enum FlowBenchmark {
    public static func run() async throws -> [BenchmarkResult] {
        StepReviewer.warmUp()
        var results = try await language()
        results += try await screen()
        results += [try await firstAction(), try await tenSteps(), try await movingTarget()]
        return results
    }

    // MARK: Pure work

    private static func language() async throws -> [BenchmarkResult] {
        let parser = ReflexParser(), context = ReflexContext(apps: await SimulatedDesktop().apps())
        let command = "abre Safari, ve a tienda.example, pulsa añadir al carrito del teclado y pulsa pagar"
        let plan = (1...12).map { #"{"do":"press","target":"# + String($0) + #","why":"siguiente"}"# }.joined(separator: "\n") + "\n"
        let chunks = stride(from: 0, to: plan.count, by: 9).map { String(plan.dropFirst($0).prefix(9)) }
        return [
            try await Benchmark.measure("flow.reflex", count: 300, budgetMS: 2, note: "Texto de una orden de cuatro partes a pasos, sin modelo. No incluye reconocer la voz.") { try expect(parser.parse(command, context: context).steps.count == 4) },
            try await Benchmark.measure("flow.stream", count: 300, budgetMS: 2, note: "Leer y validar un plan de 12 pasos que llega en trozos de 9 letras. No incluye al modelo ni la red.") {
                var parser = StepStreamParser()
                try expect(chunks.reduce(0) { $0 + parser.feed($1).count } == 12)
            },
        ]
    }

    private static func screen() async throws -> [BenchmarkResult] {
        let desktop = SimulatedDesktop(options: .init(messages: 480), front: "Mail")
        let before = try await desktop.snapshot(of: nil, options: .init()), old = ElementIndex(before)
        try await desktop.perform(.press(old.snapshot.nodes.first { $0.role == .row }?.id ?? NodeID(0)))
        let new = ElementIndex(try await desktop.snapshot(of: nil, options: .init())), size = "\(before.nodes.count) elementos"
        return [
            try await Benchmark.measure("flow.index", count: 100, budgetMS: 16, note: "Preparar para buscar una ventana de \(size), ya leída. Se hace una vez por cambio.") { try expect(ElementIndex(before).snapshot.nodes.count == before.nodes.count) },
            try await Benchmark.measure("flow.match", count: 300, budgetMS: 1, note: "Encontrar un control por su descripción entre \(size) ya preparados.") {
                guard case .found = ElementMatcher.find("nuevo mensaje", purpose: .press, in: old) else { throw failure }
            },
            try await Benchmark.measure("flow.encode", count: 100, budgetMS: 16, note: "Resumir una ventana de \(size) en unas 2.000 fichas para el modelo.") {
                var refs = RefTable()
                try expect(!SnapshotEncoder.encode(old, refs: &refs, options: .init(task: "responde a Ana")).text.isEmpty)
            },
            try await Benchmark.measure("flow.diff", count: 100, budgetMS: 16, note: "Resumir solo lo que ha cambiado entre dos lecturas de \(size).") {
                var refs = RefTable()
                try expect(SnapshotEncoder.diff(from: old, to: new, refs: &refs) != nil)
            },
        ]
    }

    // MARK: Whole runs, on a pretend Mac that answers at once

    private static let pretend = "En un Mac simulado que responde al instante: no incluye el tiempo de las apps, la lectura real de la ventana ni la red."

    private static func engine(on desktop: SimulatedDesktop) -> FlowEngine { FlowEngine(driver: desktop, gate: PolicyEngine(), approvals: AlwaysNo()) }

    private static func firstAction() async throws -> BenchmarkResult {
        let desktop = SimulatedDesktop(options: .init(messages: 480), front: "Mail"), engine = engine(on: desktop)
        var times: [Double] = []
        for i in 0..<110 {
            let start = ContinuousClock.now
            try await finish(engine.run("pulsa reunión del lunes \(i * 3 + 4)"))
            if i >= 10 { times.append((await desktop.firstAction(after: start) ?? .seconds(1)).milliseconds) }
        }
        return BenchmarkResult(name: "flow.first-action", milliseconds: times, budgetMS: 50, note: "De recibir el texto de la orden a enviar la primera acción, en una ventana de unos 1.500 elementos que ha cambiado: entender, leer, buscar y revisar el permiso. " + pretend)
    }

    private static func tenSteps() async throws -> BenchmarkResult {
        let desktop = SimulatedDesktop(front: "Calculadora"), engine = engine(on: desktop)
        let result = try await Benchmark.measure("flow.ten-steps", count: 50, budgetMS: 100, note: "Diez pulsaciones en orden, cada una con su búsqueda, su permiso y su comprobación. " + pretend) { try await finish(engine.run(steps: tenPresses, title: "10")) }
        guard await desktop.state.display == "7" else { throw failure }
        return result
    }
    /// Every press changes the display: the wait for a silent one would measure patience, not work.
    private static let tenPresses: [FlowStep] = ["AC", "1", "2", "3", "4", "AC", "4", "5", "AC", "7"].map { .press(Target($0), .single) }

    /// Each target appears somewhere else once the previous one is hit.
    private static func movingTarget() async throws -> BenchmarkResult {
        let desktop = SimulatedDesktop(front: "Diana"), engine = engine(on: desktop), hits = 120
        await desktop.jump(times: hits)
        try await finish(engine.run(steps: Array(repeating: .press(Target("Diana"), .single), count: hits + 1), title: "Diana"))
        let times = await desktop.reactions.map(\.milliseconds)
        guard times.count == hits else { throw failure }
        return BenchmarkResult(name: "flow.moving-target", milliseconds: Array(times.dropFirst(10)), budgetMS: 16, note: "Desde que el blanco existe en la app hasta que se envía la pulsación, con el blanco saltando de sitio. Lee la estructura de la app, no la imagen, así que no se puede comparar con pruebas que miran la pantalla. " + pretend)
    }

    private static let failure = AsterError(.internalError, L("La prueba de velocidad no ha dado el resultado esperado."))
    private static func expect(_ condition: Bool) throws { if !condition { throw failure } }
    private static func finish(_ events: AsyncStream<FlowEvent>) async throws {
        for await event in events { if case .finished(let result) = event, result.status != .completed { throw failure } }
    }
    private struct AlwaysNo: ApprovalCenter { func ask(_ request: ApprovalRequest) async -> ApprovalDecision { .deny } }
}
