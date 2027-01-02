import AppKit
import AsterFlow
import AsterKit
import AsterPolicy
import Foundation
import os
import Testing
@testable import AsterMac

/// Shared tools of the live tests.
enum Live {
    static let desktop = MacDesktop()
    static var work: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["ASTER_LIVE_WORK"] ?? NSTemporaryDirectory()) }
    static var seconds: Int { Int(ProcessInfo.processInfo.environment["ASTER_LIVE_SECONDS"] ?? "") ?? 8 }
    private static let results = OSAllocatedUnfairLock<[BenchmarkResult]>(initialState: [])

    static func add(_ result: BenchmarkResult) {
        results.withLock { $0.append(result) }
        print("BENCH \(line(result))")
    }
    private static func line(_ r: BenchmarkResult) -> String {
        func ms(_ v: Double) -> String { String(format: v < 10 ? "%.2f" : "%.1f", v) }
        return "| \(r.name) | \(r.samples) | \(ms(r.medianMS)) | \(ms(r.p95MS)) | \(r.budgetMS.map(ms) ?? "—") | \(r.note) |"
    }
    static func writeReport() throws {
        let rows = results.withLock { $0 }
        try JSONEncoder().encode(rows).write(to: work.appendingPathComponent("results.json"))
        try (["| Medida | Muestras | Mediana ms | p95 ms | Límite | Nota |", "|---|---:|---:|---:|---:|---|"] + rows.map(line)).joined(separator: "\n").write(to: work.appendingPathComponent("results.md"), atomically: true, encoding: .utf8)
    }

    struct Late: Error, CustomStringConvertible { var description: String }
    /// Asks again until the answer comes. The pauses count in every measure that uses it.
    static func until<T>(_ what: String, limit: Duration = .seconds(12), _ body: () async throws -> T?) async throws -> T {
        let end = ContinuousClock.now + limit
        var last: (any Error)?
        while ContinuousClock.now < end {
            do { if let value = try await body() { return value } } catch { last = error }
            try await Task.sleep(for: .milliseconds(1))
        }
        await showFailure(what)
        throw Late(description: "no llegó: \(what) \(last.map { "(\($0))" } ?? "")")
    }

    /// Quits politely and waits until the app is gone, so that the next launch is a real one.
    static func close(_ name: String, _ bundleID: String) async throws {
        try? await desktop.perform(.quitApp(name))
        let end = ContinuousClock.now + .seconds(10)
        while !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(500))
    }

    /// What is needed to understand a failure without running it again: the controls, the windows in
    /// front of each other and the whole screen.
    static func showFailure(_ name: String) async {
        if let shot = try? await desktop.snapshot(of: nil, options: .init(budget: .milliseconds(400))) { dump(shot) }
        showWindows(); await showFront(); await showRaw()
        let file = name.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        try? await shoot("fallo-" + file)
        let folder = work.appendingPathComponent("shots"), picture = folder.appendingPathComponent("pantalla-\(file).jpg")
        let camera = Process(); camera.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); camera.arguments = ["-x", "-t", "jpg", picture.path]
        try? camera.run(); camera.waitUntilExit()
    }
    /// The first controls of the front window, asked directly: tells what the app does not give from what the driver lost.
    static func showRaw() async {
        guard let front = await desktop.frontmost(), let window = AXElement.application(front.pid).read("AXFocusedWindow").element("AXFocusedWindow") else { return }
        var level = [window], shown = 0
        while !level.isEmpty, shown < 60 {
            var next: [AXElement] = []
            for element in level.prefix(60 - shown) {
                let reply = element.read(AXAttributes(["AXRole", "AXIdentifier", "AXChildren"])), children = reply.elements("AXChildren") ?? []
                print("RAW", reply.string("AXRole"), reply.string("AXIdentifier").prefix(40), "error \(reply.error.rawValue) children \(children.count)")
                shown += 1; next += children.prefix(20)
            }
            level = next
        }
    }
    /// Who is in front, according to each one that should know.
    static func showFront() async {
        func name(_ app: NSRunningApplication?) -> String { app?.localizedName ?? "-" }
        let workspace = name(NSWorkspace.shared.frontmostApplication), ours = await desktop.frontmost()?.name ?? "-"
        let asked = ContinuousClock.now
        let (onMain, menuBar) = await MainActor.run { (name(NSWorkspace.shared.frontmostApplication), name(NSWorkspace.shared.menuBarOwningApplication)) }
        let mainThread = (ContinuousClock.now - asked).milliseconds
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let owner = windows.first { $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowOwnerName as String] as? String ?? "-"
        let active = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }.map { app in
            "\(name(app)): isActive \(app.isActive), AXFrontmost \(AXElement.application(app.processIdentifier).read("AXFrontmost").bool("AXFrontmost").map(String.init) ?? "-")"
        }
        print("FACT front: ours \(ours), workspace \(workspace), on main \(onMain) (main answered in \(String(format: "%.1f", mainThread)) ms), menu bar \(menuBar), first window \(owner); \(active)")
    }
    /// Every window that is not part of the desktop, in a few words.
    static func windowsNow() -> String {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            let owner = window[kCGWindowOwnerName as String] as? String ?? "-", layer = window[kCGWindowLayer as String] as? Int ?? 0
            guard !["Window Server", "Dock", "Control Center"].contains(owner), let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return nil }
            return "\(owner) layer \(layer) \(Int(bounds["Width"] ?? 0))x\(Int(bounds["Height"] ?? 0))"
        }.joined(separator: " + ")
    }
    /// What appeared and disappeared on the screen while something ran.
    static func watchingWindows(_ body: () async throws -> Void) async -> (error: (any Error)?, story: [String]) {
        let story = Notes(), start = ContinuousClock.now
        let looking = Task.detached {
            var last = ""
            while !Task.isCancelled {
                let now = windowsNow()
                if now != last { story.add("+\(Int((ContinuousClock.now - start).milliseconds)) ms: \(now)"); last = now }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        var failure: (any Error)?
        do { try await body() } catch { failure = error }
        story.add("+\(Int((ContinuousClock.now - start).milliseconds)) ms: done")
        try? await Task.sleep(for: .milliseconds(600)); looking.cancel()
        return (failure, story.take())
    }
    static func showWindows() {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows.prefix(14) { print("WINDOW layer", window[kCGWindowLayer as String] ?? "-", window[kCGWindowOwnerName as String] ?? "-", "«\(window[kCGWindowName as String] ?? "")»", window[kCGWindowBounds as String] ?? "-") }
    }

    /// Every test starts without the apps of the one before: what one leaves behind is not the next one's fault.
    static func startClean() async throws {
        for (name, id) in [("Safari", "com.apple.Safari"), ("TextEdit", "com.apple.TextEdit"), ("Calculadora", "com.apple.calculator"), ("Banco", "com.aster.banco"), ("Ajustes del Sistema", "com.apple.systempreferences")]
        where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            print("FACT \(name) was still open")
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) { app.forceTerminate() }
            try await close(name, id)
        }
    }

    static func launchBanco(_ arguments: [String]) async throws {
        for old in NSRunningApplication.runningApplications(withBundleIdentifier: "com.aster.banco") { old.forceTerminate() }
        try await Task.sleep(for: .milliseconds(300))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments; configuration.activates = true; configuration.createsNewApplicationInstance = true
        let app = try await NSWorkspace.shared.openApplication(at: work.appendingPathComponent("Banco.app"), configuration: configuration)
        let pid = app.processIdentifier
        _ = try await until("Banco delante") { await desktop.frontmost()?.pid == pid ? true : nil }
    }

    static func dump(_ shot: UISnapshot) {
        print("SNAP \(shot.app.name) «\(shot.window)» \(shot.url ?? "") nodes \(shot.nodes.count) truncated \(shot.truncated)")
        for node in shot.nodes.prefix(45) { print("  ", node.id, node.role, "«\(node.label.prefix(40))»", node.value.isEmpty ? "" : "= \(node.value.prefix(30))", node.identifier.prefix(24), "\(Int(node.frame.x)),\(Int(node.frame.y)) \(Int(node.frame.width))x\(Int(node.frame.height))", node.state.rawValue) }
    }

    static func shoot(_ name: String) async throws {
        let folder = work.appendingPathComponent("shots")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await desktop.screenshot(maximumSide: 900).data.write(to: folder.appendingPathComponent(name + ".jpg"))
    }

    /// Cold: a driver that has never seen the app. Known: its cache checked again after a pause.
    /// Repeated: asked again at once, answered without messages.
    static func measureSnapshots(_ app: String) async throws {
        guard let ref = await desktop.frontmost() else { return }
        var cold: [Double] = [], known: [Double] = [], repeated: [Double] = [], whole: [Double] = [], nodes = 0, messages = 0, truncated = 0
        let clock = ContinuousClock()
        for _ in 0..<10 {
            let reader = AXReader(hub: EventHub())
            var shot: UISnapshot?
            cold.append(try await clock.measure { shot = try await reader.snapshot(of: ref, options: .init(budget: .seconds(2))) }.milliseconds)
            nodes = shot?.nodes.count ?? 0; messages = await reader.messages(pid: ref.pid); truncated += shot?.truncated == true ? 1 : 0
            await reader.releaseAll()
        }
        let reader = AXReader(hub: EventHub())
        for _ in 0..<3 { _ = try await reader.snapshot(of: ref, options: .init(budget: .seconds(2))) }
        var sent = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(330))
            let before = await reader.messages(pid: ref.pid)
            known.append(try await clock.measure { _ = try await reader.snapshot(of: ref, options: .init()) }.milliseconds)
            sent += await reader.messages(pid: ref.pid) - before
        }
        var silent = 0
        for _ in 0..<10 {
            whole.append(try await reader.fullPass(ref))
            let before = await reader.messages(pid: ref.pid)
            repeated.append(try await clock.measure { _ = try await reader.snapshot(of: ref, options: .init()) }.milliseconds)
            if await reader.messages(pid: ref.pid) == before { silent += 1 }
        }
        await reader.releaseAll()
        add(BenchmarkResult(name: "Ventana nueva (\(app))", milliseconds: cold, note: "\(nodes) nodos, \(messages) mensajes, \(truncated) cortadas"))
        add(BenchmarkResult(name: "Ventana conocida, releída entera (\(app))", milliseconds: whole))
        add(BenchmarkResult(name: "Ventana conocida, incremental (\(app))", milliseconds: known, budgetMS: 15, note: "tras 330 ms sin mirar; relee solo una parte: \(sent / 20) mensajes de media, tope de 6 ms"))
        add(BenchmarkResult(name: "Ventana recién leída, pedida otra vez (\(app))", milliseconds: repeated, note: "\(silent) de 10 sin ningún mensaje a la app"))
    }

    /// Says yes to what the policy asks: here the test is the person.
    private struct Yes: ApprovalCenter { func ask(_ request: ApprovalRequest) async -> ApprovalDecision { .allowOnce } }
    private static let engine = FlowEngine(driver: desktop, gate: PolicyEngine(), approvals: Yes())
    private static let commands = OSAllocatedUnfairLock<[(kind: String, whole: Double, passed: Bool)]>(initialState: [])

    /// Runs one command and checks the final state by itself, without trusting what the engine reports.
    static func command(_ text: String, kind: String, _ check: @escaping () async throws -> Bool) async {
        let start = ContinuousClock.now
        var first: Double?, outcome = "sin final", steps: [String] = []
        for await event in engine.run(text) {
            switch event {
            case .understood(let source, let ms): steps.append("\(source.rawValue) \(String(format: "%.2f", ms)) ms")
            case .stepStarted: if first == nil { first = (ContinuousClock.now - start).milliseconds }
            case .stepFinished(let report): steps.append("\(report.title): \(report.outcome) [mirar \(Int(report.timing.find)) actuar \(Int(report.timing.act)) comprobar \(Int(report.timing.verify))]")
            case .question(let question): steps.append("pregunta: \(question.text)"); engine.answer(.cancel)
            case .handOff(let reason): steps.append("cede: \(reason)"); engine.stop()
            case .paused: steps.append("en pausa"); engine.resume()
            case .finished(let result): outcome = "\(result.status.rawValue): \(result.message)"
            default: break
            }
        }
        let whole = (ContinuousClock.now - start).milliseconds
        // Both must hold: the engine says that it worked, and the screen agrees.
        let passed = ((try? await check()) ?? false) && outcome.hasPrefix("completed")
        print("COMMAND \(passed ? "OK" : "FALLO") «\(text)» \(String(format: "%.1f", whole)) ms, primer paso a \(String(format: "%.1f", first ?? -1)) ms | \(outcome) | \(steps.joined(separator: " · "))")
        if !passed { await showFailure("orden-\(commands.withLock { $0.count })") }
        commands.withLock { $0.append((kind, whole, passed)) }
        #expect(passed, "\(text): \(outcome)")
    }
    static func reportCommands() {
        let all = commands.withLock { $0 }
        var kinds: [String] = []
        for one in all where !kinds.contains(one.kind) { kinds.append(one.kind) }
        for kind in kinds {
            let runs = all.filter { $0.kind == kind }
            add(BenchmarkResult(name: "Orden entera: \(kind)", milliseconds: runs.map(\.whole), note: "\(runs.filter(\.passed).count) de \(runs.count) correctas; sin modelo, del texto al efecto comprobado"))
        }
    }

    /// `key` says from when each hit is counted.
    static func reportTarget(_ file: URL, name: String, key: String, note: String) throws {
        guard let data = try? Data(contentsOf: file), let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Late(description: "sin resultado de la diana") }
        let times = (result[key] as? [Double]) ?? [], misses = result["misses"] as? Int ?? -1, fps = result["fps"] as? Double ?? 0
        let mean = times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count)
        let shown = BenchmarkResult(name: "", milliseconds: (result["latencies"] as? [Double]) ?? []).medianMS
        add(BenchmarkResult(name: name, milliseconds: times, note: String(format: "%d aciertos, %d fallos en %d s, media %.1f ms, pantalla a %.0f Hz; desde el fotograma que la muestra, mediana %.1f ms; %@", times.count, misses, seconds, mean, fps, shown, note)))
    }

    /// The middle of the red square, in fractions of the picture. A plain colour detector.
    static func redCentre(_ pixels: CVPixelBuffer) -> (x: Double, y: Double)? {
        CVPixelBufferLockBaseAddress(pixels, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels), stride = CVPixelBufferGetBytesPerRow(pixels)
        var sumX = 0, sumY = 0, count = 0
        for y in Swift.stride(from: 0, to: height, by: 4) {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in Swift.stride(from: 0, to: width, by: 4) where row[x * 4 + 2] > 200 && row[x * 4 + 1] < 70 && row[x * 4] < 70 { sumX += x; sumY += y; count += 1 }
        }
        // The window's red button is much smaller than the target.
        guard count > 40 else { return nil }
        return ((Double(sumX) / Double(count) + 1) / Double(width), (Double(sumY) / Double(count) + 1) / Double(height))
    }

    final class Seen: Sendable {
        private let last = OSAllocatedUnfairLock<(x: Double, y: Double)>(initialState: (-1, -1))
        func isNew(_ spot: (x: Double, y: Double)) -> Bool {
            last.withLock { last in
                guard abs(last.x - spot.x) + abs(last.y - spot.y) > 0.01 else { return false }
                last = spot; return true
            }
        }
    }
    final class Notes: Sendable {
        private let stored = OSAllocatedUnfairLock<[String]>(initialState: [])
        func add(_ text: String) { stored.withLock { $0.append(text) } }
        func take() -> [String] { stored.withLock { lines in defer { lines = [] }; return lines } }
    }
    final class EventLog: Sendable {
        private let stored = OSAllocatedUnfairLock<[DesktopEvent]>(initialState: [])
        func add(_ event: DesktopEvent) { stored.withLock { $0.append(event) } }
        func clear() { stored.withLock { $0 = [] } }
        var events: [DesktopEvent] { stored.withLock { $0 } }
    }
}
