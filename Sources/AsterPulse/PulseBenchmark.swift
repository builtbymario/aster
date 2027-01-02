import AsterKit
import Foundation

/// What Lumi costs the Mac each time it wakes up, without models or disk.
public enum PulseBenchmark {
    public static func run() async -> [BenchmarkResult] {
        let now = Date(timeIntervalSince1970: 1_800_000_000), zone = TimeZone(identifier: "Europe/Madrid") ?? .gmt
        let mails = (0..<5000).map { SignalItem(id: "message-\($0)@example.com", kind: .mail, title: "Weekly report number \($0)", detail: String(repeating: "Some lines of text from the body. ", count: 6), date: now.addingTimeInterval(Double(-$0) * 60), from: "person\($0 % 300)@example.com") }
        var seen = SeenSet(seed: 1)
        seen.insert(Array(mails.dropFirst(20)), now: now)
        let scope = ResponsibilityScope(people: ["person7@example.com"]), known = seen

        let list = (0..<500).map { i -> Responsibility in
            let trigger: Trigger = switch i % 4 {
            case 0: .schedule(hour: i % 24, minute: i % 60, weekdays: i % 8 == 0 ? [2, 4] : [], timeZone: i % 3 == 0 ? "America/Boise" : "Europe/Madrid")
            case 1: .interval(Double(1 + i % 12) * 3600)
            case 2: .adaptive(minimum: 900, maximum: 43_200)
            default: .signal([.mail])
            }
            return Responsibility(title: "Work \(i)", brief: "Brief", trigger: trigger, created: now.addingTimeInterval(-1e6), scope: i % 5 == 0 ? .init(from: 540, to: 1080, weekdays: [2, 3, 4, 5, 6], monthDays: i % 20 == 0 ? [-1] : []) : nil)
        }
        let planner = Planner(zone: zone, quiet: QuietHours()), pending = PendingSignal(first: now, last: now)
        let input = AttentionInput(importance: 0.7, deadline: now.addingTimeInterval(7200), now: now, interruptions: [now.addingTimeInterval(-7200)])

        return [
            await Benchmark.measure("Lumi: novedades entre 5.000 señales", count: 30, warmup: 2, budgetMS: 40, note: "Huella de cada señal, comparación con lo visto y filtro por persona. Sin leer el correo ni usar un modelo.") {
                blackHole(known.news(in: mails).filter { Relevance.passes($0.item, scope) }.count)
            },
            await Benchmark.measure("Lumi: planificar 500 encargos", count: 30, warmup: 2, budgetMS: 25, note: "Próximo momento de los 500, con zonas horarias, horas de silencio y una sola alarma. Sin disco.") {
                blackHole(Planner.alarm(list.compactMap { r in
                    var r = r; r.nextRun = Cadence.next(r, after: now, zone: zone)
                    return planner.wake(r, pending: pending)
                })?.tolerance ?? 0)
            },
            await Benchmark.measure("Lumi: 1.000 decisiones de atención", count: 30, warmup: 2, budgetMS: 5, note: "Interrumpir, esperar al resumen o callar, mil veces.") {
                var loud = 0
                for i in 0..<1000 { var one = input; one.importance = Double(i) / 1000; if case .interrupt = Attention.decide(one).delivery { loud += 1 } }
                blackHole(loud)
            },
            await Benchmark.measure("Lumi: frase a encargo", count: 30, warmup: 2, budgetMS: 10, note: "Leer una frase con horario, días y fin sin usar un modelo.") {
                blackHole(SentenceParser.parse("cada 2 horas en horario laboral hasta el 15 de marzo mira si hay plazas", now: now, zone: zone)?.title.count ?? 0)
            },
        ]
    }
    /// Keeps the optimiser from dropping work whose result nobody reads.
    @inline(never) private static func blackHole<T>(_ value: T) {}
}
