import AppKit
import AsterFlow
import AsterKit
import Testing
@testable import AsterMac

@Suite struct ControlTextTests {
    @Test func namesMatchTheWayPeopleSayThem() {
        #expect(AXText.key("Guardar como…") == AXText.key("guardar como..."))
        #expect(AXText.key("  Edición ") == "edicion")
        #expect(AXText.key("\u{200E}56") == "56")
        #expect(AXText.key("Copiar") != AXText.key("Copiar estilo"))
    }
    @Test func removesOnlyDirectionMarks() {
        #expect(AXText.clean("\u{200E}56\u{202C}") == "56")
        #expect(AXText.clean("a…b “c” 👩‍👩‍👧") == "a…b “c” 👩‍👩‍👧")
    }
    @Test func comparesEditorsLineEnds() {
        #expect(AXText.same("a\r\nb", "a\nb")); #expect(!AXText.same("a", "a "))
    }
    @Test func readsSwitchWords() {
        #expect(AXReader.isOn("Sí") == true); #expect(AXReader.isOn("0") == false); #expect(AXReader.isOn("quizá") == nil)
    }
}

/// An app made of plain values, which can fail to answer.
private final class PretendApp {
    private var controls: [AXElement: [String: AnyObject]] = [:]
    /// The errors that a control gives back before it answers.
    var faults: [AXElement: [AXError]] = [:]
    private var registry = NodeRegistry()

    /// The element only serves as a name: nothing is ever sent to it.
    func add(_ role: String, _ title: String = "", _ children: [AXElement] = []) -> AXElement {
        let element = AXElement.application(pid_t(900_000 + controls.count))
        controls[element] = ["AXRole": role as NSString, "AXTitle": title as NSString, "AXIdentifier": "id" as NSString, "AXChildren": children.map(\.raw) as NSArray]
        return element
    }
    func tree(_ window: AXElement) -> WindowTree {
        WindowTree(window: window, visibleOnly: true, registry: &registry) { [self] element, list in
            if let error = faults[element]?.first { faults[element]?.removeFirst(); return AXReply(error: error, names: list.names, values: []) }
            return AXReply(error: .success, names: list.names, values: list.names.map { controls[element]?[$0] ?? NSNull() })
        }
    }
    func labels(_ tree: WindowTree) throws(AXFault) -> [String] {
        _ = try tree.refresh(until: .now + .seconds(5), slice: .seconds(5), limit: 1000, focused: nil, registry: &registry)
        return tree.nodes.map(\.label)
    }
}

@Suite struct PendingNotificationsTests {
    @Test func aBusyAppIsAskedAgainUntilItConfirmsThemAll() {
        var pending = PendingNotifications(names: ["AXCreated", "AXMenuOpened", "AXMenuClosed"]), asked: [String] = []
        pending.ask { asked.append($0); return .cannotComplete }
        // One silence is enough to know that it is busy.
        #expect(asked == ["AXCreated"]); #expect(Set(pending.names) == ["AXCreated", "AXMenuOpened", "AXMenuClosed"])
        pending.ask { asked.append($0); return .success }
        #expect(pending.names.isEmpty); #expect(asked.count == 4)
    }
    @Test func aNotificationThatTheAppDoesNotHaveDoesNotHoldTheOthers() {
        var pending = PendingNotifications(names: ["AXSheetCreated", "AXMenuOpened"])
        pending.ask { $0 == "AXSheetCreated" ? .notificationUnsupported : .success }
        #expect(pending.names.isEmpty)
    }
}

@Suite struct WindowTreeTests {
    private let app = PretendApp()

    @Test func aPageThatWasTooBusyToAnswerIsReadLater() throws {
        let button = app.add("AXButton", "Enviar"), page = app.add("AXWebArea", "Pedido", [button]), window = app.add("AXWindow", "Banco", [app.add("AXGroup", "", [page])])
        app.faults = [page: [.cannotComplete, .cannotComplete]]
        let tree = app.tree(window)
        for _ in 0..<2 { #expect(throws: AXFault.unresponsive) { try app.labels(tree) } }
        #expect(try app.labels(tree).contains("Enviar"))
    }
    @Test func aPageThatFailedWhileLoadingIsAskedAgain() throws {
        let button = app.add("AXButton", "Enviar"), page = app.add("AXWebArea", "Pedido", [button]), window = app.add("AXWindow", "Banco", [app.add("AXGroup", "", [page])])
        app.faults = [page: [.failure]]
        let tree = app.tree(window)
        #expect(try !app.labels(tree).contains("Enviar"))
        #expect(try app.labels(tree).contains("Enviar"))
    }
    @Test func aControlThatFailsOnceDoesNotDisappear() throws {
        let button = app.add("AXButton", "Enviar"), page = app.add("AXWebArea", "Pedido", [button]), window = app.add("AXWindow", "Banco", [page])
        let tree = app.tree(window)
        #expect(try app.labels(tree).contains("Enviar"))
        app.faults = [page: [.failure]]
        for _ in 0..<2 { #expect(try app.labels(tree).contains("Enviar")) }
    }
}

@Suite struct ControlEventTests {
    @Test func typingNeverCutsACharacter() {
        let text = String(repeating: "a", count: 19) + "👩‍👩‍👧‍👦" + "ñ\nfin\t."
        let pieces = EventPoster.pieces(text)
        var joined = ""
        for piece in pieces {
            switch piece {
            case .text(let units):
                #expect(units.count <= EventPoster.chunk)
                #expect(!UTF16.isTrailSurrogate(units[0])); #expect(!UTF16.isLeadSurrogate(units[units.count - 1]))
                joined += String(decoding: units, as: UTF16.self)
            case .key(let code): joined += code == 36 ? "\n" : "\t"
            }
        }
        #expect(joined == text)
    }
    @Test func aClusterLongerThanAnEventStillArrivesWhole() {
        let zalgo = "e" + String(repeating: "\u{0301}", count: 60)
        let units = EventPoster.pieces(zalgo).flatMap { piece -> [UniChar] in if case .text(let units) = piece { units } else { [] } }
        #expect(String(decoding: units, as: UTF16.self) == zalgo)
    }
    @Test func windowsLineEndIsOneReturn() { #expect(EventPoster.pieces("a\r\nb").filter { $0 == .key(36) }.count == 1) }

    @Test func escapeTwiceWithinASecondStops() {
        var press = DoublePress()
        #expect([1, 1.9, 2, 3.1].map { press.press(at: $0) } == [false, true, false, false])
        press.reset()
        let afterAnotherKey = press.press(at: 3.2)
        #expect(!afterAnotherKey)
    }
    @Test func onlyThePersonTakesOver() {
        var filter = PersonFilter()
        func acts(_ kind: PersonFilter.Kind, _ time: Double, x: Double = 100, ours: Bool = false, lastPost: Double = 1) -> Bool {
            filter.personActed(kind, at: time, point: UIPoint(x: x, y: 100), isOurs: ours, lastPost: lastPost)
        }
        let ours = acts(.button, 1, ours: true), key = acts(.key, 1.01), sameGesture = acts(.key, 1.02)
        #expect(!ours); #expect(key); #expect(!sameGesture)
        let rest = acts(.move, 2), tremor = acts(.move, 2.01, x: 103), hand = acts(.move, 2.05, x: 140)
        #expect(!rest); #expect(!tremor); #expect(hand)
        // The mouse reports once more after we move the pointer ourselves.
        let echo = acts(.move, 3, lastPost: 2.95)
        #expect(!echo)
    }
    @Test func shortcutsAreWrittenLikeTheMenus() {
        #expect(MenuReader.shortcut(character: "s", key: nil, modifiers: 0) == "⌘S")
        #expect(MenuReader.shortcut(character: "S", key: nil, modifiers: 1 | 2) == "⌥⇧⌘S")
        #expect(MenuReader.shortcut(character: "", key: 124, modifiers: 4 | 8) == "⌃→")
        #expect(MenuReader.shortcut(character: "", key: nil, modifiers: 0) == nil)
    }
    @Test func keysFollowTheKeyboard() async {
        let map = await KeyMap.current()
        #expect(map.stroke(for: KeyChord("return"))?.code == 36)
        let undo = map.stroke(for: KeyChord("z", .command))
        #expect(undo != nil); #expect(undo.map { CGEventFlags(rawValue: $0.flags).contains(.maskCommand) } == true)
        #expect(map.stroke(for: KeyChord("Z", [.command, .shift]))?.code == undo?.code)
        #expect(map.stroke(for: KeyChord("☃")) == nil)
        let azerty = KeyMap(plain: ["a": .init(code: 12)], command: ["a": .init(code: 12)])
        #expect(azerty.stroke(for: KeyChord("a", .command))?.code == 12)
    }
}

@Suite struct ControlGeometryTests {
    let screens = ScreenGeometry(displays: [
        .init(id: 1, frame: UIRect(x: 0, y: 0, width: 1440, height: 900), scale: 2), .init(id: 2, frame: UIRect(x: 1440, y: -200, width: 1920, height: 1080), scale: 1),
    ])
    @Test func convertsBothWaysOnEveryScreen() {
        let above = UIRect(x: 1500, y: -150, width: 200, height: 100)
        #expect(screens.cocoa(above) == CGRect(x: 1500, y: 950, width: 200, height: 100))
        #expect(screens.screen(screens.cocoa(above)) == above)
        #expect(screens.cocoa(UIRect(x: 0, y: 0, width: 10, height: 10)).maxY == 900)
    }
    @Test func picksTheScreenWithMostOfTheWindow() {
        #expect(screens.display(for: UIRect(x: 1300, y: 10, width: 400, height: 100))?.id == 2)
        #expect(screens.display(for: UIRect(x: 9000, y: 9000, width: 4, height: 4))?.id == 1)
        #expect(ScreenGeometry(displays: []).display(for: UIRect(x: 0, y: 0, width: 1, height: 1)) == nil)
    }
    @Test func readsRowsFromLeftToRight() {
        let frames = [UIRect(x: 300, y: 12, width: 50, height: 20), UIRect(x: 10, y: 60, width: 50, height: 20), UIRect(x: 10, y: 10, width: 50, height: 24), UIRect(x: 120, y: 8, width: 50, height: 28)]
        #expect(ReadingOrder.sorted(frames) == [2, 3, 0, 1])
        #expect(ReadingOrder.sorted([]) == [])
    }
}

@Suite struct ControlSafetyTests {
    @Test func opensOnlyAddresses() {
        #expect(MacDesktop.webAddress("apple.com/es")?.absoluteString == "https://apple.com/es")
        #expect(MacDesktop.webAddress("localhost:8080/a")?.absoluteString == "https://localhost:8080/a")
        #expect(MacDesktop.webAddress("mailto:ana@ejemplo.es")?.scheme == "mailto")
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,x", "hola mundo", "hola", "", "https://"] { #expect(MacDesktop.webAddress(bad) == nil, "\(bad)") }
    }
    @Test func doesNotOpenPrograms() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aster-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, mode, runs) in [("nota.txt", 0o644, false), ("hazlo.command", 0o755, true), ("programa", 0o755, true), ("LEEME", 0o644, false)] {
            let url = folder.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            #expect(MacDesktop.runsCode(url) == runs, "\(name)")
        }
        let link = folder.appendingPathComponent("foto.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appendingPathComponent("hazlo.command"))
        #expect(MacDesktop.runsCode(link))
        #expect(!MacDesktop.runsCode(folder))
    }
    @Test func neverAsksForThePasswordItself() {
        #expect(!AXRoles.core.names.contains("AXValue")); #expect(!AXRoles.scrolled.names.contains("AXValue"))
        #expect(AXRoles.detail(.secureField, subrole: "AXSecureTextField", labelled: false)?.names.contains("AXValue") == false)
        #expect(AXRoles.role("AXTextField", "AXSecureTextField") == .secureField)
        #expect(!AXRoles.abilities(.secureField).contains(.setValue))
    }
    @Test func neverReadsItsOwnInterface() async {
        let reader = AXReader(hub: EventHub())
        await #expect(throws: AsterError.self) { try await reader.snapshot(of: AppRef(bundleID: "x", name: "x", pid: getpid()), options: .init()) }
    }
}

@Suite struct AppIndexTests {
    @Test func findsAppsByAnyName() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aster-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        func app(_ name: String, _ id: String, spanish: String? = nil, extra: [String: Any] = [:]) throws {
            let contents = folder.appendingPathComponent("\(name).app/Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name]; info.merge(extra) { $1 }
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            if let spanish { try PropertyListSerialization.data(fromPropertyList: ["es": ["CFBundleName": spanish]], format: .binary, options: 0).write(to: contents.appendingPathComponent("Resources/InfoPlist.loctable")) }
        }
        try app("Calc", "test.calc", spanish: "Cálculos"); try app("Studio Code", "test.studio"); try app("Ayudante", "test.helper", extra: ["LSBackgroundOnly": true])
        let index = AppIndex(folders: [folder.path])
        #expect(await index.find("calculos")?.bundleID == "test.calc"); #expect(await index.find("CALC.app")?.bundleID == "test.calc")
        #expect(await index.find("test.calc")?.name == "Calc"); #expect(await index.find("studio")?.bundleID == "test.studio")
        #expect(await index.find("Ayudante") == nil); #expect(await index.find("") == nil); #expect(await index.find("calcul") == nil)
        try app("Nueva", "test.new")
        // Some disks keep dates by the second.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: folder.path)
        #expect(await index.find("nueva")?.bundleID == "test.new")
    }
}

@Suite struct ControlPlumbingTests {
    @Test func oneShotKeepsTheFirstValue() async {
        let shot = OneShot<Int>(); shot.resolve(1); shot.resolve(2)
        #expect(await shot.wait(.seconds(5), else: 0) == 1)
        #expect(await OneShot<Int>().wait(.milliseconds(1), else: 7) == 7)
    }
    @Test func listeningStartsWithTheFirstAndEndsWithTheLast() async {
        let hub = EventHub(), changes = Recorder()
        hub.onChange { changes.append(hub.isActive) }
        #expect(!hub.isActive)
        var first: AsyncStream<DesktopEvent>? = hub.stream(), second: AsyncStream<DesktopEvent>? = hub.stream()
        hub.send(.personActed)
        if let first { for await event in first { #expect(event == .personActed); break } }
        first = nil
        if let second { for await _ in second { break } }
        second = nil
        #expect(!hub.isActive); #expect(changes.values == [true, false])
        _ = (first, second)
    }
    @Test func numbersSurviveAndOldOnesAreForgotten() {
        var registry = NodeRegistry(capacity: 10)
        let app = AXElement.application(1), id = registry.id(for: app)
        let again = (2..<40).map { pid in _ = registry.id(for: .application(pid_t(pid))); return registry.id(for: app) }
        #expect(again.allSatisfy { $0 == id })
        #expect(registry.count <= 11); #expect(registry.element(id) == app)
        registry.forget(app)
        #expect(registry.element(id) == nil)
        let fresh = registry.id(for: app)
        #expect(fresh != id)
    }
    @Test func mailIsKeptOnceAndWakesOnce() {
        let box = AXMailbox(), wakes = Recorder()
        box.onMail { wakes.append(true) }
        let letter = AXMailbox.Letter(pid: 1, element: .application(1), name: "AXValueChanged")
        for _ in 0..<5 { box.post(letter) }
        #expect(box.take().letters == [letter]); #expect(wakes.values.count == 1)
        for pid in 0..<400 { box.post(.init(pid: 1, element: .application(pid_t(pid)), name: "AXValueChanged")) }
        let mail = box.take(); #expect(mail.overflowed); #expect(mail.letters.count == 256)
        box.post(.init(pid: 1, element: .application(3), name: "AXMenuOpened")); #expect(box.openMenus(pid: 1) == [.application(3)])
        box.post(.init(pid: 1, element: .application(3), name: "AXMenuClosed")); #expect(box.openMenus(pid: 1).isEmpty)
    }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock(); private var stored: [Bool] = []
    func append(_ value: Bool) { lock.withLock { stored.append(value) } }
    var values: [Bool] { lock.withLock { stored } }
}
