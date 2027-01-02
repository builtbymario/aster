import AppKit
import AsterFlow
import AsterKit
import Foundation
import Testing
@testable import AsterMac

/// Drives real apps on a real desktop. Only runs with ASTER_LIVE=1 (scripts/ci/mac-layer.sh), because
/// it takes over the screen. Prints what it measured; a figure is never rounded in our favour.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ASTER_LIVE"] == "1"))
struct EstelaLive {
    let desktop = Live.desktop

    // MARK: Banco, with known behaviour

    @Test func controlsOfAKnownApp() async throws {
        try await Live.startClean()
        try await Live.launchBanco(["form"])
        let first = try await Live.until("ventana de Banco") { let s = try await desktop.snapshot(of: nil, options: .init(budget: .seconds(1))); return s.app.bundleID == "com.aster.banco" && s.nodes.count > 12 ? s : nil }
        Live.dump(first)
        #expect(first.window == "Banco"); #expect(!first.truncated)
        let rows = first.nodes.filter { $0.role == .row }.count
        #expect((8...30).contains(rows), "only visible rows of 5000, got \(rows)")
        #expect(!first.nodes.contains { $0.value.contains("no-me-leas") || $0.label.contains("no-me-leas") })
        let secret = try #require(first.nodes.first { $0.role == .secureField })
        #expect(secret.value.isEmpty)
        await #expect(throws: AsterError.self) { try await desktop.perform(.setValue(secret.id, "x")) }

        // An unchanged window keeps its revision and its numbers.
        let again = try await desktop.snapshot(of: nil, options: .init())
        #expect(again.revision == first.revision); #expect(again.nodes.map(\.id) == first.nodes.map(\.id))

        func node(_ label: String, _ role: UIRole? = nil) async throws -> UINode {
            try await Live.until(label) { try await desktop.snapshot(of: nil, options: .init()).nodes.first { ($0.label == label || $0.identifier == label) && (role == nil || $0.role == role) } }
        }
        try await desktop.perform(.press(node("Saludar").id))
        _ = try await node("Hola") // Never announced by the app.
        try await desktop.perform(.setValue(node("nombre").id, "Ana Ñúñez 👋"))
        #expect(try await node("nombre").value == "Ana Ñúñez 👋")
        let edits = try await desktop.snapshot(of: nil, options: .init()).nodes.first { $0.label.hasPrefix("Cambios") }
        print("FACT delegate notified of AXSelectedText:", edits?.label ?? "-")
        try await desktop.perform(.setValue(node("Avisarme").id, "1")); _ = try await node("Aviso sí")
        #expect(try await node("Avisarme").state.contains(.checked))
        let popStart = ContinuousClock.now
        try await desktop.perform(.setValue(node("Color", .popUp).id, "azul")); _ = try await node("Color Azul")
        print("FACT pop-up choice ms", (ContinuousClock.now - popStart).milliseconds)
        try await desktop.perform(.setValue(node("Volumen", .slider).id, "70")); _ = try await node("Volumen 70")
        await #expect(throws: AsterError.self) { try await desktop.perform(.press(node("Apagado").id)) }

        // A modal dialog does not hold us.
        let modal = ContinuousClock.now
        try await desktop.perform(.press(node("Aviso modal").id)); print("FACT press opening a modal ms", (ContinuousClock.now - modal).milliseconds)
        try await desktop.perform(.press(node("Vale").id)); _ = try await node("Aviso cerrado")

        // Menus without opening them.
        try await desktop.perform(.menu(["Herramientas", "contar"])); _ = try await node("Menú Contar…")
        try await desktop.perform(.menu(["Herramientas", "Exportar", "Como PDF…"])); _ = try await node("Menú Como PDF…")
        await #expect(throws: AsterError.self) { try await desktop.perform(.menu(["Herramientas", "Prohibido"])) }
        await #expect(throws: AsterError.self) { try await desktop.perform(.menu(["Herramientas", "Conta"])) }
        let menus = try await desktop.snapshot(of: nil, options: .init(budget: .milliseconds(500), includeMenus: true))
        #expect(menus.nodes.first { $0.label == "Contar…" }?.shortcut == "⌘K"); #expect(menus.nodes.first { $0.label == "Como PDF…" }?.shortcut == "⇧⌘P")
        #expect(menus.nodes.first { $0.label == "Prohibido" }?.state.contains(.disabled) == true)

        // Keys, rows and scrolling.
        try await desktop.perform(.focus(node("nombre").id)); try await desktop.perform(.key(KeyChord("a", .command))); try await desktop.perform(.type("uno dos"))
        _ = try await Live.until("texto escrito") { try await node("nombre").value == "uno dos" ? true : nil }
        try await desktop.perform(.press(node("Fila 3", .row).id)); #expect(try await node("Fila 3", .row).state.contains(.selected))
        try await desktop.perform(.scroll(node("Fila 3", .row).id, .down, amount: 100)); _ = try await node("Fila 5000", .row)
        try await desktop.perform(.scroll(node("Fila 5000", .row).id, .up, amount: 100)); _ = try await node("Fila 1", .row)

        // What only pixels show: found by recognition and clicked with the mouse.
        try await Live.shoot("banco")
        let words = try await desktop.recognizeText()
        print("FACT recognised", words.map(\.label))
        let canvas = try #require(words.first { $0.label.contains("Lienzo") })
        try await desktop.perform(.press(canvas.id))
        _ = try await Live.until("clic en el lienzo") { try await desktop.recognizeText().contains { $0.label.contains("pulsado 1") } ? true : nil }

        // Measures with a press that the app announces and one it does not.
        let check = try await node("Avisarme"), hello = try await node("Saludar")
        var announced: [Double] = [], silent: [Double] = []
        for index in 0..<20 {
            let before = try await desktop.snapshot(of: nil, options: .init()).revision, start = ContinuousClock.now
            try await desktop.perform(.press(check.id))
            _ = try await Live.until("cambio") { let s = try await desktop.snapshot(of: nil, options: .init()); return s.revision != before && s.nodes.contains { $0.label.hasPrefix("Aviso ") && $0.role == .text } ? true : nil }
            announced.append((ContinuousClock.now - start).milliseconds)
            let second = ContinuousClock.now
            try await desktop.perform(.press(hello.id)); _ = try await node("Hola")
            silent.append((ContinuousClock.now - second).milliseconds)
            if index % 5 == 4 { try await Task.sleep(for: .milliseconds(350)) }
        }
        Live.add(BenchmarkResult(name: "Pulsar y ver el cambio (Banco, avisa)", milliseconds: announced, note: "de la llamada a la instantánea con el cambio"))
        Live.add(BenchmarkResult(name: "Pulsar y ver el cambio (Banco, no avisa)", milliseconds: silent, note: "la app no emite notificación"))

        // A hung app costs a moment, not the task.
        try await desktop.perform(.press(node("Colgar").id)); try await Task.sleep(for: .milliseconds(900))
        let hung = ContinuousClock.now
        await #expect(throws: AsterError.self) { try await desktop.perform(.press(check.id)) }
        let waited = (ContinuousClock.now - hung).milliseconds
        print("FACT hung app ms", waited); #expect(waited < 1700)
        try await Task.sleep(for: .seconds(3))
        try await desktop.perform(.quitApp("Banco"))
    }

    @Test func eventsArriveAndIgnoreOurOwn() async throws {
        try await Live.startClean()
        try await Live.launchBanco(["form"])
        print("FACT may listen \(CGPreflightListenEventAccess()), may post \(CGPreflightPostEventAccess()), screen \(CGPreflightScreenCaptureAccess())")
        let heard = Live.Notes(), tapStart = ContinuousClock.now, tap = InputTap([.keyDown, .keyUp, .flagsChanged, .leftMouseDown]) { type, event in
            heard.add("type \(type.rawValue) key \(event.getIntegerValueField(.keyboardEventKeycode)) flags \(String(event.flags.rawValue, radix: 16)) ours \(EventPoster.isOurs(event)) from \(event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) ? "us" : "another")")
        }
        let person = Live.Notes(), watcher = PersonWatch { person.add("act") }
        print("FACT own person watch \(watcher == nil ? "refused" : "ready")")
        print("FACT own tap \(tap == nil ? "refused" : "ready") in ms", (ContinuousClock.now - tapStart).milliseconds)
        let log = Live.EventLog(), streamStart = ContinuousClock.now, events = desktop.events()
        print("FACT events() returned in ms", (ContinuousClock.now - streamStart).milliseconds)
        let task = Task { for await event in events { log.add(event) } }
        let button = try await Live.until("Avisarme") { try await desktop.snapshot(of: nil, options: .init()).nodes.first { $0.label == "Avisarme" } }
        try await Task.sleep(for: .milliseconds(200)); log.clear()
        try await desktop.perform(.press(button.id)); try await desktop.perform(.click(button.frame.center, count: 1, secondary: false)); try await desktop.perform(.key(KeyChord("tab")))
        try await Task.sleep(for: .milliseconds(500))
        print("FACT events after press, click and Tab:", log.events)
        #expect(log.events.contains { if case .contentsChanged = $0 { true } else { false } })
        #expect(!log.events.contains(.personActed), "our own events must not count")
        print("FACT heard of ours:", heard.take())
        // The person: keys without our tag, from this process and from another one.
        for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 48, keyDown: down)?.post(tap: .cghidEventTap) }
        try await Task.sleep(for: .milliseconds(400))
        print("FACT heard without tag:", heard.take(), "own watch", person.take(), "events", log.events.contains(.personActed))
        let keys = Process(); keys.executableURL = Live.work.appendingPathComponent("Banco.app/Contents/MacOS/Banco"); keys.arguments = ["keys", "48"]
        try keys.run(); keys.waitUntilExit()
        try await Task.sleep(for: .milliseconds(400))
        print("FACT heard from another process:", heard.take(), "own watch", person.take(), "events", log.events.contains(.personActed))
        #expect(log.events.contains(.personActed))
        let stops = Live.EventLog(), watch = EscapeWatch { stops.add(.personActed) }
        #expect(watch != nil)
        for _ in 0..<2 { for down in [true, false] { CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap) }; try await Task.sleep(for: .milliseconds(120)) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(stops.events.count == 1)
        print("FACT heard of Esc Esc:", heard.take())
        withExtendedLifetime((tap, watcher)) {}; task.cancel()
        try await desktop.perform(.quitApp("Banco"))
    }

    // MARK: Real apps

    @Test func calculator() async throws {
        try await Live.startClean()
        let open = ContinuousClock.now
        try await desktop.perform(.openApp("Calculadora"))
        let shot = try await Live.until("Calculadora") { let s = try await desktop.snapshot(of: nil, options: .init()); return s.app.bundleID == "com.apple.calculator" && s.nodes.count > 15 && !s.truncated ? s : nil }
        print("FACT open Calculator, first time on this machine, ms", (ContinuousClock.now - open).milliseconds); Live.dump(shot)
        try await Live.measureSnapshots("Calculadora")
        func key(_ names: String...) throws -> NodeID { try #require(shot.nodes.first { node in node.role == .button && names.contains { $0 == node.label || $0 == node.identifier } }, "\(names)").id }
        let seven = try key("7", "Seven"), eight = try key("8", "Eight")
        var times: [Double] = []
        for _ in 0..<20 {
            let before = try await desktop.snapshot(of: nil, options: .init()).revision, start = ContinuousClock.now
            try await desktop.perform(.press(seven))
            _ = try await Live.until("dígito") { try await desktop.snapshot(of: nil, options: .init()).revision != before ? true : nil }
            times.append((ContinuousClock.now - start).milliseconds)
            if times.count % 8 == 0 { try await desktop.perform(.key(KeyChord("escape"))); try await Task.sleep(for: .milliseconds(150)) }
        }
        Live.add(BenchmarkResult(name: "Pulsar 7 y verlo en pantalla (Calculadora)", milliseconds: times, note: "de la llamada a la instantánea que lo contiene"))
        for _ in 0..<2 { try await desktop.perform(.key(KeyChord("escape"))) }
        try await Task.sleep(for: .milliseconds(200))
        for id in [seven, try key("×", "Multiply", "multiply"), eight, try key("=", "Equals", "equals")] { try await desktop.perform(.press(id)) }
        _ = try await Live.until("56") { try await desktop.snapshot(of: nil, options: .init()).nodes.contains { $0.label.contains("56") || $0.value.contains("56") } ? true : nil }
        try await Live.shoot("calculadora")
        // What the system alone needs to open it, next to what the driver needs.
        var system: [Double] = [], ours: [Double] = []
        for _ in 0..<4 {
            try await Live.close("Calculadora", "com.apple.calculator")
            let raw = ContinuousClock.now
            _ = try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Calculator.app"), configuration: .init())
            _ = try await Live.until("Calculadora delante") { await desktop.frontmost()?.bundleID == "com.apple.calculator" ? true : nil }
            system.append((ContinuousClock.now - raw).milliseconds); await Live.showFront()
            try await Live.close("Calculadora", "com.apple.calculator")
            let start = ContinuousClock.now
            try await desktop.perform(.openApp("Calculadora")); ours.append((ContinuousClock.now - start).milliseconds); await Live.showFront()
        }
        var asking: [Double] = []
        for _ in 0..<20 { let from = ContinuousClock.now; _ = await desktop.frontmost(); asking.append((ContinuousClock.now - from).milliseconds) }
        Live.add(BenchmarkResult(name: "Saber qué app está delante", milliseconds: asking))
        Live.add(BenchmarkResult(name: "Abrir la Calculadora cerrada: solo macOS", milliseconds: system, note: "hasta que está delante"))
        Live.add(BenchmarkResult(name: "Abrir la Calculadora cerrada: con el controlador", milliseconds: ours, note: "hasta que está delante"))
        try await Live.close("Calculadora", "com.apple.calculator")
    }

    @Test func textEdit() async throws {
        try await Live.startClean()
        let file = Live.work.appendingPathComponent("nota.txt"); try Data("primera\n".utf8).write(to: file)
        try await desktop.perform(.openFile(file.path))
        let area = try await Live.until("TextEdit") { try await desktop.snapshot(of: nil, options: .init()).nodes.first { $0.role == .textArea } }
        try await Live.measureSnapshots("TextEdit")
        var times: [Double] = []
        for index in 0..<20 {
            let start = ContinuousClock.now
            try await desktop.perform(.setValue(area.id, "Línea \(index): ¡qué rápido! ñ 👋"))
            times.append((ContinuousClock.now - start).milliseconds)
        }
        Live.add(BenchmarkResult(name: "Escribir en un campo, comprobado (TextEdit)", milliseconds: times, note: "incluye leer el campo después"))
        try await desktop.perform(.key(KeyChord("z", .command)))
        let undone = try await Live.until("deshacer") { let v = try await desktop.snapshot(of: nil, options: .init()).nodes.first { $0.role == .textArea }?.value; return v?.contains("Línea 19") == false ? v : nil }
        print("FACT undo after setValue:", undone.prefix(40))
        try await desktop.perform(.setValue(area.id, "")); try await desktop.perform(.type("uno\ndos\ttres"))
        _ = try await Live.until("texto") { try await desktop.snapshot(of: nil, options: .init()).nodes.first { $0.role == .textArea }?.value == "uno\ndos\ttres" ? true : nil }
        // Menus of a real app, and what reading them costs.
        if let front = await desktop.frontmost(), let bar = AXElement.application(front.pid).read("AXMenuBar").element("AXMenuBar") {
            for title in bar.read("AXChildren").elements("AXChildren") ?? [] where title.read("AXTitle").string("AXTitle") == "Format" {
                let opening = ContinuousClock.now, items = title.read("AXChildren").elements("AXChildren")?.first?.read("AXChildren").elements("AXChildren") ?? []
                var costs = ["list \(items.count) items \((ContinuousClock.now - opening).milliseconds)"]
                for names in [["AXTitle"], ["AXTitle"], ["AXEnabled"], ["AXMenuItemCmdChar"], ["AXIdentifier"], ["AXMenuItemMarkChar"], ["AXChildren"]] {
                    let from = ContinuousClock.now
                    for item in items { _ = item.read(AXAttributes(names)) }
                    costs.append("\(names[0]) \((ContinuousClock.now - from).milliseconds)")
                }
                let from = ContinuousClock.now
                for item in items { _ = item.read(AXRoles.menu) }
                print("FACT Format menu, ms:", costs, "all at once", (ContinuousClock.now - from).milliseconds)
            }
        }
        let cold = ContinuousClock.now, menus = try await desktop.snapshot(of: nil, options: .init(budget: .seconds(2), includeMenus: true))
        print("FACT TextEdit menus: \(menus.nodes.filter { $0.role == .menuItem }.count) items in ms", (ContinuousClock.now - cold).milliseconds)
        var menu: [Double] = []
        let edit = try #require(menus.nodes.first { $0.role == .menuBarItem && ["Edit", "Edición"].contains($0.label) }).label
        let all = try #require(menus.nodes.first { $0.shortcut == "⌘A" }).label
        for _ in 0..<20 { let start = ContinuousClock.now; try await desktop.perform(.menu([edit, all])); menu.append((ContinuousClock.now - start).milliseconds) }
        Live.add(BenchmarkResult(name: "Orden de menú sin abrirlo (TextEdit)", milliseconds: menu, note: "hasta que la app acepta la acción"))
        try await Live.shoot("textedit")
        try await desktop.perform(.key(KeyChord("s", .command)))
        _ = try await Live.until("guardado") { (try? String(contentsOf: file, encoding: .utf8)) == "uno\ndos\ttres" ? true : nil }
        try await desktop.perform(.closeWindow); try await desktop.perform(.quitApp("TextEdit"))
    }

    @Test func safariForm() async throws {
        try await Live.startClean()
        let page = Live.work.appendingPathComponent("pagina.html")
        _ = try await NSWorkspace.shared.open([page], withApplicationAt: URL(fileURLWithPath: "/Applications/Safari.app"), configuration: .init())
        let shot = try await Live.until("Safari", limit: .seconds(30)) { let s = try await desktop.snapshot(of: nil, options: .init(budget: .milliseconds(400))); return s.app.bundleID == "com.apple.Safari" && s.nodes.contains { $0.label == "Atrápame" } ? s : nil }
        Live.dump(shot)
        #expect(shot.url?.hasSuffix("pagina.html") == true)
        let items = shot.nodes.filter { $0.label.hasPrefix("Elemento ") }.count
        #expect(items < 200, "only the visible part of 2000, got \(items)")
        try await Live.measureSnapshots("Safari")
        func node(_ test: @escaping @Sendable (UINode) -> Bool, _ name: String) async throws -> UINode { try await Live.until(name) { try await desktop.snapshot(of: nil, options: .init()).nodes.first(where: test) } }
        let name = try await node({ $0.role.isInteractive && $0.label.contains("Nombre") }, "Nombre")
        let start = ContinuousClock.now
        try await desktop.perform(.setValue(name.id, "Ana Ruiz")); print("FACT Safari field, first time, ms", (ContinuousClock.now - start).milliseconds)
        var fields: [Double] = [], focuses: [Double] = [], picks: [Double] = []
        let talla = try await node({ $0.role == .popUp }, "Talla"), correo = try await node({ $0.role.isInteractive && $0.label.contains("Correo") }, "Correo")
        if let front = await desktop.frontmost(), let select = AXElement.application(front.pid).element(at: talla.frame.center) {
            let children = select.read("AXChildren").elements("AXChildren") ?? [], options = children.first?.read("AXChildren").elements("AXChildren") ?? []
            print("FACT closed pop-up of a page:", select.read("AXRole").string("AXRole"), "children", children.map { $0.read("AXRole").string("AXRole") },
                  "options", options.map { "title «\($0.read("AXTitle").string("AXTitle"))» value «\($0.read("AXValue").string("AXValue"))» \($0.actions)" })
        }
        for index in 0..<10 {
            var from = ContinuousClock.now
            try await desktop.perform(.focus(index % 2 == 0 ? correo.id : name.id)); focuses.append((ContinuousClock.now - from).milliseconds)
            from = .now
            try await desktop.perform(.setValue(index % 2 == 0 ? correo.id : name.id, index % 2 == 0 ? "x\(index)@ejemplo.es" : "Ana Ruiz\(index == 9 ? "" : " \(index)")")); fields.append((ContinuousClock.now - from).milliseconds)
            from = .now
            let size = index % 2 == 0 ? "Grande" : "Pequeña"
            try await desktop.perform(.setValue(talla.id, size)); _ = try await node({ $0.role == .popUp && $0.value == size }, size); picks.append((ContinuousClock.now - from).milliseconds)
            _ = try await node({ $0.label == "Ha elegido \(size)" }, "la página se entera de \(size)")
        }
        Live.add(BenchmarkResult(name: "Poner el cursor en un campo de una página (Safari)", milliseconds: focuses))
        Live.add(BenchmarkResult(name: "Escribir en un campo de una página, comprobado (Safari)", milliseconds: fields, note: "con el teclado, unas 12 letras"))
        Live.add(BenchmarkResult(name: "Elegir en un desplegable de una página y verlo (Safari)", milliseconds: picks, note: "abre el menú, pulsa la opción y espera a que la página la tenga"))
        try await desktop.perform(.setValue(node({ $0.role.isInteractive && $0.label.contains("Correo") }, "Correo").id, "ana@ejemplo.es"))
        print("FACT page heard:", try await node({ $0.label.hasPrefix("Eventos") }, "eventos").label)
        try await desktop.perform(.setValue(node({ $0.role == .popUp }, "Talla").id, "Mediana"))
        try await desktop.perform(.setValue(node({ $0.role == .checkbox }, "Regalo").id, "1"))
        try await desktop.perform(.press(node({ $0.role == .button && $0.label == "Enviar pedido" }, "Enviar").id))
        let sent = try await node({ $0.label.hasPrefix("Enviado") }, "Enviado").label
        #expect(sent == "Enviado: Ana Ruiz, ana@ejemplo.es, Mediana, regalo")
        Live.showWindows()
        try await Live.shoot("safari")
        var times: [Double] = []
        let button = try await node({ $0.label.hasPrefix("Atrápame") }, "Atrápame")
        for hit in 1...20 {
            let start = ContinuousClock.now
            try await desktop.perform(.press(button.id)); _ = try await node({ $0.label == "Atrápame \(hit)" }, "golpe \(hit)")
            times.append((ContinuousClock.now - start).milliseconds)
        }
        Live.add(BenchmarkResult(name: "Pulsar un botón de una página y ver el efecto (Safari)", milliseconds: times, note: "página local"))
        // A password of a page is neither read nor written.
        _ = try await NSWorkspace.shared.open([Live.work.appendingPathComponent("clave.html")], withApplicationAt: URL(fileURLWithPath: "/Applications/Safari.app"), configuration: .init())
        let secret = try await node({ $0.role == .secureField }, "Clave")
        #expect(secret.value.isEmpty)
        #expect(try await !desktop.snapshot(of: nil, options: .init()).nodes.contains { $0.value.contains("no-me-leas") || $0.label.contains("no-me-leas") })
        await #expect(throws: AsterError.self) { try await desktop.perform(.setValue(secret.id, "x")) }
        try await desktop.perform(.quitApp("Safari"))
    }

    /// The list is chosen right after writing an email address, when Safari may be offering one of its own.
    @Test func aListOfAPageRightAfterTyping() async throws {
        try await Live.startClean()
        let page = Live.work.appendingPathComponent("pagina.html")
        var times: [Double] = [], failures = 0
        for round in 0..<8 {
            _ = try await NSWorkspace.shared.open([page], withApplicationAt: URL(fileURLWithPath: "/Applications/Safari.app"), configuration: .init())
            func node(_ name: String, _ test: @escaping @Sendable (UINode) -> Bool) async throws -> UINode { try await Live.until(name, limit: .seconds(30)) { try await desktop.snapshot(of: nil, options: .init()).nodes.first(where: test) } }
            // What Safari leaves unconfirmed while it opens, when the driver looks at it for the first time.
            let opening = ContinuousClock.now, silence = Live.Notes()
            let listening = Task.detached {
                var last = 0
                while !Task.isCancelled {
                    if let app = await Live.desktop.frontmost(), app.bundleID == "com.apple.Safari" {
                        let names = await Live.desktop.reader.unheard(pid: app.pid)
                        if names.count != last { silence.add("+\(Int((ContinuousClock.now - opening).milliseconds)) ms: \(names.count) unconfirmed\(names.contains("AXMenuOpened") ? ", AXMenuOpened too" : "")"); last = names.count }
                    }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            defer { listening.cancel() }
            let email = try await node("Correo") { $0.role.isInteractive && $0.label.contains("Correo") }, list = try await node("Talla") { $0.role == .popUp }
            try await desktop.perform(.focus(email.id)); try await desktop.perform(.setValue(email.id, "x\(round)@ejemplo.es"))
            let start = ContinuousClock.now
            let (error, story) = await Live.watchingWindows { try await desktop.perform(.setValue(list.id, "Grande")); times.append((ContinuousClock.now - start).milliseconds) }
            let value = try await desktop.snapshot(of: nil, options: .init()).nodes.first { $0.role == .popUp }?.value ?? "-"
            print("FACT list after email, round \(round): \(error.map { "FAILED \($0)" } ?? "chosen") value «\(value)»", story, "notifications:", silence.take())
            if error != nil || value != "Grande" { failures += 1; await Live.showFailure("lista-\(round)") }
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari") { app.forceTerminate() }
            try await Live.close("Safari", "com.apple.Safari")
        }
        Live.add(BenchmarkResult(name: "Elegir en un desplegable justo tras escribir un correo (Safari)", milliseconds: times, note: "Safari recién abierto cada vez; \(times.count) de 8 correctas"))
        #expect(failures == 0)
    }

    @Test func finderAndSettings() async throws {
        try await Live.startClean()
        _ = try await NSWorkspace.shared.open([URL(fileURLWithPath: "/System/Applications")], withApplicationAt: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), configuration: .init())
        let finder = try await Live.until("Finder") { let s = try await desktop.snapshot(of: nil, options: .init(budget: .milliseconds(400))); return s.app.bundleID == "com.apple.finder" && s.nodes.count > 15 ? s : nil }
        Live.dump(finder); try await Live.measureSnapshots("Finder"); try await Live.shoot("finder")
        try await desktop.perform(.closeWindow)
        try await desktop.perform(.openApp("Ajustes del Sistema"))
        let settings = try await Live.until("Ajustes") { let s = try await desktop.snapshot(of: nil, options: .init(budget: .milliseconds(400))); return s.app.bundleID == "com.apple.systempreferences" && s.nodes.count > 15 ? s : nil }
        Live.dump(settings); try await Live.measureSnapshots("Ajustes"); try await Live.shoot("ajustes")
        var pictures: [Double] = [], texts: [Double] = []
        for _ in 0..<15 { let start = ContinuousClock.now; _ = try await desktop.screenshot(maximumSide: 1280); pictures.append((ContinuousClock.now - start).milliseconds) }
        for _ in 0..<8 { let start = ContinuousClock.now; _ = try await desktop.recognizeText(); texts.append((ContinuousClock.now - start).milliseconds) }
        Live.add(BenchmarkResult(name: "Captura de la ventana en JPEG", milliseconds: pictures, note: "Ajustes, 1x"))
        Live.add(BenchmarkResult(name: "Captura y reconocimiento de texto", milliseconds: texts, note: "Ajustes, en este Mac"))
        try await desktop.perform(.quitApp("Ajustes del Sistema"))
        let index = AppIndex(), start = ContinuousClock.now, count = await index.all().count
        print("FACT app index: \(count) apps in ms", (ContinuousClock.now - start).milliseconds)
    }

    // MARK: Whole commands, from the text to the final state, without a model

    @Test func commandsWithoutAModel() async throws {
        try await Live.startClean()
        let page = Live.work.appendingPathComponent("pagina.html"), note = Live.work.appendingPathComponent("orden.txt")
        try Data().write(to: note)
        try await Live.close("Calculadora", "com.apple.calculator")
        func shot() async throws -> UISnapshot { try await desktop.snapshot(of: nil, options: .init()) }
        await Live.command("abre la calculadora", kind: "abrir una app cerrada (Calculadora)") { try await shot().app.bundleID == "com.apple.calculator" }
        for (a, b) in [(7, 8), (6, 9), (3, 5), (9, 4), (8, 2)] {
            await Live.command("pulsa \(a) por \(b) igual", kind: "cuatro teclas de la Calculadora") { try await shot().nodes.contains { $0.role == .text && $0.label.filter(\.isNumber) == String(a * b) } }
        }
        try await desktop.perform(.openFile(note.path))
        let area = try await Live.until("TextEdit") { try await shot().nodes.first { $0.role == .textArea } }
        for _ in 0..<5 {
            try await desktop.perform(.setValue(area.id, "")); _ = try await Live.until("nota vacía") { try await shot().nodes.first { $0.role == .textArea }?.value == "" ? true : nil }
            await Live.command("escribe hola mundo", kind: "escribir donde está el cursor (TextEdit)") { try await shot().nodes.contains { $0.role == .textArea && $0.value == "hola mundo" } }
            await Live.command("abre el menú Edit y elige Select All", kind: "elegir en un menú, sin señal en pantalla (TextEdit)") {
                // Read from the app itself: a selection does not show in a snapshot.
                guard let front = await desktop.frontmost() else { return false }
                return AXElement.application(front.pid).read("AXFocusedUIElement").element("AXFocusedUIElement")?.read("AXSelectedText").string("AXSelectedText") == "hola mundo"
            }
        }
        _ = try await NSWorkspace.shared.open([page], withApplicationAt: URL(fileURLWithPath: "/Applications/Safari.app"), configuration: .init())
        _ = try await Live.until("Safari", limit: .seconds(30)) { try await shot().nodes.contains { $0.label == "Atrápame" } ? true : nil }
        for (index, (name, size)) in [("Ana Ruiz", "Grande"), ("Luis Gil", "Mediana"), ("Eva Sanz", "Pequeña"), ("Juan Mora", "Grande"), ("Sara Vega", "Mediana")].enumerated() {
            let gift = index % 2 == 0
            await Live.command("escribe \(name) en nombre", kind: "rellenar un campo de una página (Safari)") { try await shot().nodes.contains { $0.role.isInteractive && $0.value == name } }
            await Live.command("elige \(size) en talla", kind: "elegir en un desplegable de una página (Safari)") { try await shot().nodes.contains { $0.role == .popUp && $0.value == size } }
            await Live.command("\(gift ? "marca" : "desmarca") regalo", kind: "marcar una casilla de una página (Safari)") { try await shot().nodes.contains { $0.role == .checkbox && $0.state.contains(.checked) == gift } }
            await Live.command("pulsa Enviar pedido", kind: "pulsar un botón de una página (Safari)") { try await shot().nodes.contains { $0.label == "Enviado: \(name), , \(size), \(gift ? "regalo" : "normal")" } }
        }
        try await Live.shoot("orden-formulario")
        for _ in 0..<5 {
            await Live.command("abre TextEdit", kind: "pasar a otra app abierta") { try await shot().app.bundleID == "com.apple.TextEdit" }
            await Live.command("abre Safari", kind: "pasar a otra app abierta") { try await shot().app.bundleID == "com.apple.Safari" }
        }
        for app in ["Safari", "TextEdit", "Calculadora"] { try? await desktop.perform(.quitApp(app)) }
        Live.reportCommands()
    }

    // MARK: Moving target. Two separate measures: never mix them.

    @Test func movingTargetByAccessibility() async throws {
        try await Live.startClean()
        let output = Live.work.appendingPathComponent("diana-ax.json")
        try await Live.launchBanco(["target", String(Live.seconds), output.path])
        var last: UIRect?
        let end = ContinuousClock.now + .seconds(Live.seconds + 15)
        while !FileManager.default.fileExists(atPath: output.path), ContinuousClock.now < end {
            guard let shot = try? await desktop.snapshot(of: nil, options: .init()), let target = shot.nodes.first(where: { $0.label == "Objetivo" }), target.frame != last else { try await Task.sleep(for: .milliseconds(1)); continue }
            last = target.frame
            try? await desktop.perform(.press(target.id))
        }
        try Live.reportTarget(output, name: "Diana móvil, por Accesibilidad", key: "sinceMoved", note: "contado desde que la app mueve la diana; lee su posición, no la ve: NO comparable con Skydive")
    }

    @Test func movingTargetByPixels() async throws {
        try await Live.startClean()
        let output = Live.work.appendingPathComponent("diana-visual.json")
        try await Live.launchBanco(["target", String(Live.seconds), output.path])
        let app = try await Live.until("Diana") { await desktop.frontmost().flatMap { $0.bundleID == "com.aster.banco" ? $0 : nil } }
        // An app can be in front before it has drawn its window.
        let window = try await Live.until("ventana de la diana") { ScreenCapture.windowFrame(of: app.pid) }, seen = Live.Seen()
        let stop = try await PixelStream.start(pid: app.pid, area: window, framesPerSecond: 60) { pixels in
            guard let spot = Live.redCentre(pixels), seen.isNew(spot) else { return }
            let point = UIPoint(x: window.x + spot.x * window.width, y: window.y + spot.y * window.height)
            try? EventPoster().click(point, count: 1, secondary: false)
        }
        let end = ContinuousClock.now + .seconds(Live.seconds + 15)
        while !FileManager.default.fileExists(atPath: output.path), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(200)) }
        await stop()
        try Live.reportTarget(output, name: "Diana móvil, solo píxeles", key: "latencies", note: "contado desde el fotograma que la muestra; detector de color local, sin modelo: mide la tubería, no la inteligencia")
    }

    @Test func zReport() throws { try Live.writeReport() }
}
