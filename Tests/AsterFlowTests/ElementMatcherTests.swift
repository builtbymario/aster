import Testing
@testable import AsterFlow

/// Builds small windows by hand: one line per control, indentation is the parent.
struct Window {
    private(set) var nodes: [UINode] = []
    var focused: NodeID?
    @discardableResult mutating func add(_ role: UIRole, _ label: String = "", value: String = "", in parent: NodeID? = nil, id: String = "", state: UINode.State = [], x: Double = 0, y: Double? = nil) -> NodeID {
        let node = NodeID(UInt32(nodes.count + 1))
        nodes.append(UINode(id: node, parent: parent, role: role, label: label, value: value, identifier: id, frame: .init(x: x, y: y ?? Double(nodes.count) * 30, width: 100, height: 24), state: state, abilities: role.isInteractive ? .press : []))
        return node
    }
    var index: ElementIndex { ElementIndex(UISnapshot(app: Mac.safari, window: "Prueba", nodes: nodes, focused: focused, revision: 1)) }
    func find(_ text: String, _ purpose: ElementQuery.Purpose = .press) -> String {
        switch ElementMatcher.find(text, purpose: purpose, in: index) {
        case .found(let match): "\(match.node.id)"
        case .ambiguous(let matches): "?" + matches.map { "\($0.node.id)" }.joined(separator: ",")
        case .missing: "-"
        }
    }
}

@Suite struct ElementMatcherTests {
    private static let form: Window = {
        var w = Window()
        w.add(.heading, "Contacto")                                   // 1
        w.add(.text, "Nombre:", y: 30)                                // 2
        w.add(.textField, x: 120, y: 30)                              // 3
        w.add(.text, "Correo electrónico", y: 60)                     // 4
        w.add(.textField, x: 120, y: 60)                              // 5
        w.add(.popUp, "País", value: "España")                        // 6
        w.add(.checkbox, "Acepto la política de privacidad")          // 7
        w.add(.button, "Guardar como…")                               // 8
        w.add(.button, "Guardar")                                     // 9
        w.add(.button, "Enviar", state: .disabled)                    // 10
        w.add(.searchField, "Buscar")                                 // 11
        w.add(.button, "Buscar")                                      // 12
        w.add(.link, "Guardar en la nube")                            // 13
        w.add(.button, "×")                                           // 14
        w.add(.button, "", id: "refreshButton")                       // 15
        return w
    }()
    @Test(arguments: [
        ("Guardar", "9"), ("el botón de guardar", "9"), ("save", "9"), ("guardar como", "8"), ("save as", "8"), ("guardar en la nube", "13"), ("guradar", "9"), ("Buscar", "12"), ("País", "6"), ("country", "6"), ("cerrar", "14"), ("refresh button", "15"),
        ("la política de privacidad", "7"), ("eliminar cuenta", "-"), ("xyz", "-"),
    ]) func pressesTheRightControl(_ said: String, _ expected: String) { #expect(Self.form.find(said) == expected) }
    @Test(arguments: [("el nombre", "3"), ("name", "3"), ("correo", "5"), ("email", "5"), ("el campo de búsqueda", "11"), ("buscar", "11"), ("Guardar", "-")])
    func findsFieldsByTheTextBesideThem(_ said: String, _ expected: String) { #expect(Self.form.find(said, .edit) == expected) }
    @Test func aDisabledControlIsWorseButStillNamed() { #expect(Self.form.find("Enviar") == "10") }

    private static let shop: Window = {
        var w = Window()
        let list = w.add(.group, "Productos")                         // 1
        for (i, name) in ["Auriculares", "Teclado", "Ratón"].enumerated() {
            let card = w.add(.group, in: list)                        // 2, 5, 8
            w.add(.text, name, in: card, y: Double(i) * 100)
            w.add(.button, "Añadir al carrito", in: card, x: 200, y: Double(i) * 100)
        }
        return w
    }()
    @Test func equalsAreReportedNotGuessed() {
        #expect(Self.shop.find("añadir al carrito") == "?4,7,10")
        guard case .ambiguous(let matches) = ElementMatcher.find("add to cart", purpose: .press, in: Self.shop.index) else { Issue.record("expected doubt"); return }
        #expect(matches.map(\.section) == ["Auriculares", "Teclado", "Ratón"])
    }
    @Test(arguments: [("el segundo añadir al carrito", "7"), ("el último botón", "10"), ("añadir al carrito al lado de Ratón", "10"), ("el botón debajo de Auriculares", "7"), ("añadir de Teclado", "7"), ("el quinto botón", "-")])
    func placeSettlesTheDoubt(_ said: String, _ expected: String) { #expect(Self.shop.find(said) == expected) }

    @Test func theDialogInFrontWins() {
        var w = Window()
        w.add(.button, "Eliminar")
        let dialog = w.add(.dialog, "¿Eliminar la nota?")
        w.add(.button, "Cancelar", in: dialog); w.add(.button, "Eliminar", in: dialog)
        #expect(w.find("Eliminar") == "4")
        #expect(w.find("el eliminar del diálogo") == "4")
    }
    @Test func rowsAreFoundByTheirContents() {
        var w = Window()
        let table = w.add(.table, "Mensajes")
        for name in ["Ana López", "Luis Gil", "Ana Ruiz"] { let row = w.add(.row, in: table); w.add(.text, value: name, in: row); w.add(.text, value: "Presupuesto", in: row) }
        #expect(w.find("Luis") == "5")
        #expect(w.find("el segundo") == "5")
        #expect(w.find("el último mensaje") == "8")
        #expect(w.find("Ana") == "?2,8")
        #expect(w.find("Ana López") == "2")
    }
    @Test func secureValuesAreNeverIndexed() {
        var w = Window()
        w.add(.secureField, "Contraseña", value: "hunter2")
        #expect(w.find("hunter2", .any) == "-")
        #expect(w.find("password", .edit) == "1")
    }
}
