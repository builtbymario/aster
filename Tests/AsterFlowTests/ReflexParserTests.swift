import Testing
@testable import AsterFlow

enum Mac {
    static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari"), mail = AppRef(bundleID: "com.apple.mail", name: "Mail"), notes = AppRef(bundleID: "com.apple.Notes", name: "Notas")
    static let apps = [safari, mail, notes, AppRef(bundleID: "com.google.Chrome", name: "Google Chrome"), AppRef(bundleID: "com.apple.finder", name: "Finder"), AppRef(bundleID: "com.apple.calculator", name: "Calculadora"),
                       AppRef(bundleID: "com.apple.systempreferences", name: "Ajustes del Sistema"), AppRef(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp"), AppRef(bundleID: "com.microsoft.Word", name: "Microsoft Word"), AppRef(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code")]
    static func steps(_ text: String, front: AppRef? = notes, screen: ElementIndex? = nil) -> ReflexResult { ReflexParser().parse(text, context: .init(apps: apps, front: front, screen: screen)) }
}
func key(_ text: String, _ times: Int = 1) -> FlowStep { .key(KeyChord(parsing: text) ?? KeyChord("?"), times: times) }
func press(_ text: String, _ kind: ClickKind = .single) -> FlowStep { .press(Target(text), kind) }

@Suite struct ReflexParserTests {
    @Test(arguments: [
        ("abre Safari", [.openApp("Safari")]),
        ("Oye Estela, ¿puedes abrirme... no, ábreme el correo, por favor?", [.openApp("Mail")]),
        ("habre safary", [.openApp("Safari")]),
        ("abre guasap", [.openApp("WhatsApp")]),
        ("open word please", [.openApp("Microsoft Word")]),
        ("could you please switch to notes", [.openApp("Notas")]),
        ("quiero que abras la calculadora", [.openApp("Calculadora")]),
        ("abre Safari, Notas y Mail", [.openApp("Safari"), .openApp("Notas"), .openApp("Mail")]),
        ("abre safari, no, chrome", [.openApp("Google Chrome")]),
        ("abre Safari y luego busca gatos en YouTube", [.openApp("Safari"), .openURL("https://www.youtube.com/results?search_query=gatos")]),
        ("ve a elpais.com", [.openURL("https://elpais.com")]),
        ("abre el país punto com", [.openURL("https://elpais.com")]),
        ("abre la web de YouTube", [.openURL("https://www.youtube.com")]),
        ("open youtube in chrome", [.openApp("Google Chrome"), key("cmd+l"), .type("https://www.youtube.com", enter: true)]),
        ("abre la carpeta Descargas", [.openFile("~/Downloads")]),
        ("cierra la ventana", [.closeWindow]),
        ("cierra Safari", [.quitApp("Safari")]),
        ("quit the app", [.quitApp("Notas")]),
        ("cierra la pestaña", [key("cmd+w")]),
        ("nueva pestaña", [key("cmd+t")]),
        ("copia esto y pégalo", [key("cmd+c"), key("cmd+v")]),
        ("deshaz", [key("cmd+z")]),
        ("guarda los cambios", [key("cmd+s")]),
        ("select all, copy", [key("cmd+a"), key("cmd+c")]),
        ("comando mayúsculas ese", [key("cmd+shift+s")]),
        ("pulsa cmd+shift+t", [key("cmd+shift+t")]),
        ("pulsa intro", [key("return")]),
        ("pulsa la flecha abajo tres veces", [key("down", 3)]),
        ("pulsa Siguiente", [press("Siguiente")]),
        ("pulza Siguiente", [press("Siguiente")]),
        ("haz clic en el botón que pone Enviar", [press("Enviar")]),
        ("doble clic en informe.pdf", [press("informe.pdf", .double)]),
        ("right click on Budget", [press("Budget", .secondary)]),
        ("selecciona el segundo", [press("el segundo")]),
        ("escribe \"hola, ¿qué tal?\"", [.type("hola, ¿qué tal?", enter: false)]),
        ("escribe pan, leche y huevos", [.type("pan, leche y huevos", enter: false)]),
        ("escribe hola en el asunto y pulsa Enviar", [.set(Target("el asunto"), "hola", enter: false), press("Enviar")]),
        ("escribe en el asunto: Presupuesto de mayo", [.set(Target("el asunto"), "Presupuesto de mayo", enter: false)]),
        ("in the subject type Hello there", [.set(Target("the subject"), "Hello there", enter: false)]),
        ("rellena el nombre con Ana López", [.set(Target("el nombre"), "Ana López", enter: false)]),
        ("set the country to Spain", [.set(Target("the country"), "Spain", enter: false)]),
        ("marca la casilla Acepto", [.check(Target("la casilla Acepto"), on: true)]),
        ("turn off Bluetooth", [.check(Target("Bluetooth"), on: false)]),
        ("Archivo > Exportar como PDF…", [.menu(["Archivo", "Exportar como PDF"])]),
        ("en el menú Archivo elige Exportar", [.menu(["Archivo", "Exportar"])]),
        ("abre el menú Archivo y elige Exportar", [.menu(["Archivo", "Exportar"])]),
        ("baja un poco", [.scroll(nil, .down, amount: 0.4)]),
        ("scroll up", [.scroll(nil, .up, amount: 1)]),
        ("ve al final", [key("cmd+down")]),
        ("atrás", [key("cmd+[")]),
        ("busca factura", [.search("factura")]),
        ("busca precio en la página", [key("cmd+f"), .type("precio", enter: false)]),
        ("busca Ana en Mail", [.openApp("Mail"), .search("Ana")]),
        ("crea una nota que diga comprar pan y leche", [key("cmd+n"), .type("comprar pan y leche", enter: false)]),
        ("abre Mail y crea un correo nuevo", [.openApp("Mail"), key("cmd+n")]),
        ("espera tres segundos y luego pulsa Siguiente", [.wait(.time(milliseconds: 3000)), press("Siguiente")]),
        ("wait until Done appears", [.wait(.appears("Done"))]),
        ("envíalo", [press("Enviar")]),
    ] as [(String, [FlowStep])])
    func understands(_ command: String, _ expected: [FlowStep]) {
        let result = Mac.steps(command)
        #expect(result.steps == expected, "\(command) → \(result.steps)")
        #expect(result.understood)
    }

    /// Anything half understood goes to the planner whole or from the point where it stopped being clear.
    @Test(arguments: [
        "borra todos los correos de Ana", "paga la factura", "escribe un correo a Ana diciendo que llego tarde", "sube el volumen", "vacía la papelera", "envía un mensaje a Ana",
        "busca el correo de Ana", "pon música", "abre la aplicación Fotochop", "organiza mi escritorio", "transfiere 200 euros a Luis", "copia el archivo a Documentos", "", "   ", "y luego", "¿?", "resume este documento",
    ]) func leavesToThePlanner(_ command: String) {
        let result = Mac.steps(command)
        #expect(!result.understood, "\(result.steps)")
        #expect(result.steps.isEmpty)
    }
    @Test func keepsWhatItUnderstoodBeforeTheDoubt() {
        let result = Mac.steps("abre Mail y organiza los adjuntos por fecha")
        #expect(!result.understood)
        let second = Mac.steps("abre Mail y luego escribe un correo a Ana")
        #expect(second.steps == [.openApp("Mail")] && second.closed == 1 && !second.understood && second.remainder.hasPrefix("escribe un correo"))
    }
    @Test func controlsEstela() {
        #expect(Mac.steps("para").control == .stop)
        #expect(Mac.steps("Stop!").control == .stop)
        #expect(Mac.steps("sigue").control == .resume)
        #expect(Mac.steps("para el vídeo").control == nil)
    }
    @Test func searchInABrowserGoesToTheWeb() {
        #expect(Mac.steps("busca vuelos a Lisboa", front: Mac.safari).steps == [.openURL("https://www.google.com/search?q=vuelos%20a%20Lisboa")])
        #expect(Mac.steps("busca a&b=c en Google").steps == [.openURL("https://www.google.com/search?q=a%26b%3Dc")])
    }
    @Test func onlyWebAddressesOpen() {
        #expect(Places.webAddress("javascript:alert(1)") == nil)
        #expect(Places.webAddress("file:///etc/passwd") == nil)
        #expect(Places.webAddress("ana@empresa.com") == nil)
        #expect(Places.webAddress("informe.pdf") == nil)
        #expect(Places.webAddress("https://a.es/x?y=1") == "https://a.es/x?y=1")
        #expect(Places.webAddress("localhost:3000") == "http://localhost:3000")
    }
    @Test func keysAsPeopleSayThem() {
        #expect(KeyChord(parsing: "⇧⌘S") == KeyChord("s", [.command, .shift]))
        #expect(KeyChord(parsing: "control ce") == KeyChord("c", .control))
        #expect(KeyChord(parsing: "cmd+-") == KeyChord("-", .command))
        #expect(KeyChord(parsing: "cmd++") == KeyChord("+", .command))
        #expect(KeyChord(parsing: "ctrl-alt-delete") == KeyChord("delete", [.control, .option]))
        #expect(KeyChord(parsing: "hola") == nil)
        #expect(KeyChord(parsing: "") == nil)
        for text in ["cmd+shift+s", "return", "ctrl+cmd+f", "cmd+["] { #expect(KeyChord(parsing: KeyChord(parsing: text)?.description ?? "") == KeyChord(parsing: text)) }
    }
    @Test func foldsAndForgives() {
        #expect(Fold.string("  ¡Envíar… AHORA, ñandú! ") == "enviar ahora nandu")
        #expect(Fold.string("don’t Ĺódź 日本") == "dont lodz 日本")
        #expect(Typos.close("factura", "fatcura") && !Typos.close("pan", "van") && !Typos.close("enviar", "evitar"))
    }
}

@Suite struct ReflexSessionTests {
    private let context = ReflexContext(apps: Mac.apps, front: Mac.notes)
    private func hear(_ partials: [String], final: String) -> (early: [FlowStep], pending: [FlowStep]) {
        var session = ReflexSession(), early: [FlowStep] = []
        for partial in partials { early += session.hear(partial, context: context) { _ in true } }
        return (early, session.finish(final, context: context).pending)
    }
    @Test func actsWhileThePersonIsStillSpeaking() {
        let words = "abre Safari y luego busca gatos en YouTube".split(separator: " ")
        let partials = (1...words.count).map { words.prefix($0).joined(separator: " ") }
        let run = hear(partials, final: words.joined(separator: " "))
        #expect(run.early == [.openApp("Safari")])
        #expect(run.pending == [.openURL("https://www.youtube.com/results?search_query=gatos")])
    }
    @Test func neverRunsAStepTwice() {
        let run = hear(["abre mail y", "abre mail y busca", "abre Mail y busca", "abre el Mail y busca a", "abre Mail, y busca Ana", "abre Mail y busca Ana y"], final: "Abre Mail y busca Ana.")
        #expect(run.early == [.openApp("Mail")])
        #expect(run.pending == [.search("Ana")])
    }
    @Test func aRevisedStepRunsOnlyInItsFinalForm() {
        let run = hear(["abre mail y busca", "abre notas y busca", "abre notas y busca pan"], final: "abre Notas y busca pan")
        #expect(run.early == [.openApp("Mail")])
        #expect(run.pending == [.openApp("Notas"), .search("pan")])
    }
    @Test func nothingIsEarlyWhileTheObjectMayStillGrow() {
        let run = hear(["abre", "abre visual", "abre visual studio", "abre visual studio code"], final: "abre Visual Studio Code")
        #expect(run.early.isEmpty)
        #expect(run.pending == [.openApp("Visual Studio Code")])
    }
    @Test func aStepThatIsNotAllowedHoldsTheOnesBehindIt() {
        var session = ReflexSession()
        let early = session.hear("pulsa Enviar y abre Safari y luego pulsa", context: context) { if case .press = $0 { false } else { true } }
        #expect(early.isEmpty)
        #expect(session.finish("pulsa Enviar y abre Safari", context: context).pending.count == 2)
    }
}
