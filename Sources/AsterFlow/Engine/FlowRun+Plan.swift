import AsterKit
import Foundation

// The model writes, the executor does. Each line runs as it arrives; the first surprise cuts the
// answer short and starts another round with what happened and what is on screen.
extension FlowRun {
    private enum Turn { case next, end(Ending) }

    mutating func plan(_ first: FlowPlanner, opening: AsyncThrowingStream<ModelEvent, Error>?) async throws -> Ending {
        var planner = first, stream = opening, notes = done.map { Self.note($0.report) }, wantsPicture = false, silent = 0
        var seen: [Int: Int] = [:]
        for round in 1...services.configuration.maximumRounds {
            emit(.thinking(round: round))
            // A request made while the person spoke saw the same window: nothing has been done since.
            if stream == nil || !done.isEmpty {
                try await control.waitUntilRunning()
                let screen: ElementIndex
                do { screen = try await services.eyes.look() } catch let error as AsterError where error.code == .notFound { throw AsterError(.notFound, L("No hay ninguna ventana delante. Abre la app y repite la orden.")) }
                if let reason = FlowPlanner.refusal(to: screen, gate: services.gate, state: caller) { return Ending(status: .stopped, message: reason) }
                var picture: Blob?
                if wantsPicture || screen.isMute, await planner.seesPictures() { picture = try? await services.driver.screenshot(maximumSide: 1280) }
                if wantsPicture, picture == nil { notes.append("no picture: use the text") }
                await planner.observe(screen, notes: notes, picture: picture)
                stream = planner.stream()
            }
            notes = []; wantsPicture = false
            var used: [FlowStep] = [], parser = StepStreamParser(), turn = Turn.next, count = 0, extra = 0
            let takeovers = control.takeoverCount

            answer: for try await event in stream ?? planner.stream() {
                // After "done" only the usage is of interest, unless the model goes on talking.
                if case .end = turn {
                    if case .usage(let usage) = event { emit(.usage(usage)) }
                    if case .text(let text) = event { extra += text.utf8.count; if extra > 200 { break } }
                    continue
                }
                let items: [StepStreamParser.Item]
                switch event {
                case .text(let text): items = parser.feed(text)
                case .usage(let usage): emit(.usage(usage)); continue
                case .finished(.refusal): return Ending(status: .failed, message: L("El modelo no ha querido hacer esta tarea. Prueba a decirla de otra forma o elige otro modelo."))
                case .finished: items = parser.finish()
                default: continue
                }
                for item in items {
                    guard case .step(let written) = item else {
                        // Whatever comes after a line that cannot be read counted on it.
                        if case .invalid(let reason) = item { notes.append("a line was refused: " + reason) }
                        break answer
                    }
                    used.append(written); count += 1
                    guard count <= services.configuration.stepsPerPlan, done.count < services.configuration.stepsPerTask else {
                        return Ending(status: .failed, message: L("La tarea necesita demasiados pasos. Pídela por partes."))
                    }
                    let step = planner.restored(written)
                    switch step {
                    case .say(let text): emit(.say(text)); continue
                    case .done(let text): turn = .end(completed(text)); continue answer
                    case .look(let image): wantsPicture = image; if image { notes.append("here is the picture") }; break answer
                    case .ask(let text, let options):
                        let question = FlowQuestion(text: text, options: options)
                        asked = true
                        control.beginYielding()
                        let answer = await ask(question)
                        control.endYielding()
                        try Task.checkCancellation()
                        switch answer {
                        case .option(let i) where options.indices.contains(i): notes.append("the person answered: " + options[i])
                        case .text(let reply): notes.append("the person answered: " + reply)
                        default: turn = .end(Ending(status: .stopped, message: L("Cancelado.")))
                        }
                        break answer
                    default: break
                    }
                    // The same step on the same window for the third time will not do anything new.
                    let key = await fingerprint(step)
                    seen[key, default: 0] += 1
                    if seen[key, default: 0] == 3 { notes.append(step.json.text() + " was already tried twice on this same window: find another way or finish"); break answer }
                    if seen[key, default: 0] > 3 { return Ending(status: .failed, message: L("No avanzo: el mismo paso no cambia nada. Prueba a decirlo de otra forma.")) }

                    guard let report = try await take(step, origin(.model, refs: planner.refs)) else {
                        notes.append("the person used the Mac in the meantime: check the window again"); break answer
                    }
                    notes.append(Self.note(report, as: written))
                    // What follows was written for a screen that the person has changed since.
                    if control.takeoverCount != takeovers, case .handedOff = report.outcome {} else if control.takeoverCount != takeovers {
                        try await control.waitUntilRunning()
                        notes.append("the person used the Mac in the meantime: check the window again"); break answer
                    }
                    switch report.outcome {
                    case .refused(let reason): return Ending(status: .stopped, message: reason)
                    case .failed: break answer
                    default: break
                    }
                }
            }
            try Task.checkCancellation()
            // Leaving the loop drops the stream, which cancels the rest of the answer.
            stream = nil
            if case .end(let ending) = turn { return ending }
            planner.answered(used)
            silent = used.isEmpty ? silent + 1 : 0
            if silent == 2 { return Ending(status: .failed, message: L("El modelo no ha dado pasos que se puedan seguir. Elige otro modelo o di la orden de otra forma.")) }
            if used.isEmpty, notes.isEmpty { notes.append("no steps arrived: answer only with JSON lines") }
        }
        return Ending(status: .failed, message: L("No he conseguido terminar la tarea. Pídela por partes o termínala tú."))
    }

    /// The model says it is over; steps that nothing confirmed stay visible.
    private func completed(_ text: String) -> Ending {
        let ending = finished(nil)
        return text.isEmpty ? ending : Ending(status: .completed, message: text)
    }
    private static func note(_ report: StepReport, as written: FlowStep? = nil) -> String {
        (written ?? report.step).json.text() + " → " + report.outcome.word + (report.outcome.note.isEmpty ? "" : ": " + SnapshotEncoder.clean(report.outcome.note, 300))
    }
    private func fingerprint(_ step: FlowStep) async -> Int {
        var hasher = Hasher()
        hasher.combine(step)
        if let snapshot = try? await services.eyes.look().snapshot { hasher.combine(snapshot.app); hasher.combine(snapshot.window); hasher.combine(snapshot.url); hasher.combine(snapshot.focused); hasher.combine(snapshot.nodes) }
        return hasher.finalize()
    }
}
