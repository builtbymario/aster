import AsterKit
import Foundation

/// Reviews one step on the Mac before it happens. Synchronous and free of I/O: Estela calls it
/// before every click. It looks at what is really on screen, never at what a model says about it.
///
/// Verbs: "press", "select", "menu" (path joined with " > "), "check", "set", "type", "key"
/// (chord in `text` or `target`), "open" (app, address or path), "drag" (`target` is where it is
/// dropped), "quit", "close", "scroll", "look". An unknown verb is reviewed as a press.
public struct StepReviewer: Sendable {
    let policy: CompiledPolicy
    private let allowedTools: Set<String>
    private static var tables: Tables { .shared }

    /// `allowedTools`: bundle ids of terminals and automation apps the person allowed.
    public init(policy: CompiledPolicy = .init(ManagedPolicy()), allowedTools: Set<String> = []) {
        self.policy = policy
        self.allowedTools = Set(allowedTools.map { $0.lowercased() })
    }

    /// Builds the tables now instead of on the first step.
    public static func warmUp() { _ = isConsequential(label: "Añadir"); _ = AppCatalog.kind(bundle: "com.apple.finder"); _ = Page("https://example.com/"); _ = Chord("⌘q").map { ChordRisk.table[$0] } }

    /// True when a control with this name sends, pays, deletes, publishes or grants something.
    /// For callers that need to know before pressing Return on it.
    public static func isConsequential(label: String) -> Bool {
        let meaning = tables.consequence(tables.read(label))
        return meaning != nil && meaning != .trash && meaning != .undoable
    }

    public func review(_ step: ControlStep, state: ActionState) -> Verdict {
        if policy.policy.allowMacControl == false { return .block(reason: L("Tu organización no permite que Aster controle el Mac.")) }
        let verb = Verb(step.verb)
        if let autonomy = policy.autonomy(state), autonomy < .ask, verb != .look { return .block(reason: L("Este encargo solo puede leer y preparar, no manejar el Mac.")) }
        if verb == .open { return open(step, state) }
        let kind = AppCatalog.kind(bundle: step.bundleID) ?? AppCatalog.kind(name: step.app)
        if let refused = app(kind, bundle: step.bundleID, name: step.app) { return refused }
        let page = step.url.flatMap(Page.init)
        if let page, !page.host.isEmpty, !policy.allowsHost(page.host) { return .block(reason: LF("Tu organización no permite usar %@.", page.host)) }
        switch verb {
        case .scroll, .close, .look: return .allow
        case .quit: return Self.unsaved(step.window) ? .ask(reason: LF("Cerrar %@ puede perder cambios sin guardar.", step.target.isEmpty ? step.app : step.target), canRemember: false) : .allow
        default: break
        }
        let scene = Scene(step: step, state: state, kind: kind, page: page, target: Self.tables.read(verb == .menu ? Self.lastComponent(step.target) : step.target), window: Self.tables.read(step.window))
        if let person = handOver(scene, verb) { return person }
        switch verb {
        case .type, .set: return typing(scene)
        case .check: return checking(scene)
        case .key: return key(scene)
        default: return press(scene, drop: verb == .drag)
        }
    }

    fileprivate struct Scene {
        let step: ControlStep, state: ActionState, kind: AppKind?, page: Page?, target: Label, window: Label
        var isPayment: Bool { page?.isPayment == true || ((kind == .browser || page != nil) && Tables.shared.scenes.contains(.payment, in: window)) }
        /// The site, or the app when there is none.
        var place: String { page.map(\.host).flatMap { $0.isEmpty ? nil : $0 } ?? (step.app.isEmpty ? L("la app") : step.app) }
    }

    private enum Verb: String {
        case press, menu, check, set, type, key, open, scroll, drag, close, quit, look
        init(_ name: String) { self = Verb(rawValue: name) ?? .press }
    }

    // MARK: Which app

    private func app(_ kind: AppKind?, bundle: String, name: String) -> Verdict? {
        let shown = name.isEmpty ? L("Esta app") : name
        if !policy.allowsApp(bundle) { return .block(reason: LF("Tu organización no permite manejar %@.", shown)) }
        switch kind {
        case .passwords: return .block(reason: LF("%@ guarda contraseñas: Aster no la abre ni la maneja.", shown))
        case .aster: return .block(reason: L("Aster no se maneja a sí misma. Hazlo tú."))
        case .systemPrompt: return .handOff(reason: L("macOS pide una contraseña o un permiso. Respóndelo tú."))
        case .terminal, .automation:
            let id = bundle.lowercased()
            if !id.isEmpty, allowedTools.contains(id) || policy.policy.allowedApps?.contains(where: { $0.lowercased() == id }) == true { return nil }
            return .block(reason: LF("%@ puede ejecutar órdenes. Permítela en Ajustes si quieres que Aster la maneje.", shown))
        default: return nil
        }
    }

    // MARK: Steps only the person does

    private func handOver(_ scene: Scene, _ verb: Verb) -> Verdict? {
        let writes = verb == .type || verb == .set, tables = Self.tables
        if scene.step.secureField, writes || verb == .key { return .handOff(reason: Self.passwordReason) }
        if scene.page?.isCaptcha == true || tables.scenes.contains(.captcha, in: scene.target) || tables.scenes.contains(.captcha, in: scene.window) {
            return .handOff(reason: L("Hay una comprobación de que eres una persona. Complétala tú."))
        }
        if scene.kind == .systemSettings, tables.panes.contains(.securityPane, in: scene.target) || tables.panes.contains(.securityPane, in: scene.window) { return .handOff(reason: Self.settingsReason) }
        guard writes else { return nil }
        switch tables.fields.first(in: scene.target) {
        case .password: return .handOff(reason: Self.passwordReason)
        case .code: return .handOff(reason: L("Pide un código de un solo uso. Escríbelo tú."))
        case .card: return .handOff(reason: L("Pide los datos de tu tarjeta. Escríbelos tú."))
        default: return nil
        }
    }
    private static var passwordReason: String { L("Es un campo de contraseña. Escríbela tú.") }
    private static var settingsReason: String { L("Los ajustes de seguridad y privacidad del Mac los cambias tú.") }

    // MARK: Pressing

    private func press(_ scene: Scene, drop: Bool = false) -> Verdict {
        let label = scene.target, native = scene.page == nil && scene.kind != .browser
        switch Self.tables.consequence(label) {
        case .undoable? where native || scene.page?.isDocument == true: break
        case .trash? where !drop && (scene.kind == .finder || scene.kind == .mail): break
        // «Compartir…» in a native menu only opens the panel where the person is chosen.
        case .share? where native && label.opensDialog: break
        case let meaning?: return consequence(meaning, scene)
        case nil:
            // «Aceptar» says nothing: what it accepts is in the title of the window.
            if Self.tables.isAnswer(label) {
                if scene.window.words.count <= 12, let meaning = Self.tables.consequence(scene.window) { return consequence(meaning, scene, asked: scene.step.window) }
                if scene.isPayment { return Self.ask("Continuar con el pago en %@.", scene.place) }
            } else if label.words.isEmpty, scene.isPayment { return Self.ask("Pulsar un botón sin nombre en la página de pago de %@.", scene.place) }
        }
        return misleading(scene) ?? .allow
    }

    /// Names written to deceive, or that cannot be read when something outside proposed the step.
    private func misleading(_ scene: Scene) -> Verdict? {
        if scene.target.deceptive { return Self.ask("El nombre «%@» usa letras engañosas. Mira bien qué hace antes de permitirlo.", Self.short(scene.step.target)) }
        if scene.target.unreadable, scene.state.exposed { return Self.ask("Aster no entiende el nombre «%@» y no sabe qué hace.", Self.short(scene.step.target)) }
        return nil
    }

    private func consequence(_ meaning: Consequence, _ scene: Scene, asked: String? = nil) -> Verdict {
        let name = Self.short(asked ?? scene.step.target), place = scene.place
        if meaning == .pay || (meaning == .buy && scene.isPayment) { return .handOff(reason: LF("«%@» paga o encarga algo en %@. El último paso es tuyo.", name, place)) }
        let text = switch meaning {
        case .send, .submit, .invite: "«%@» envía algo a otras personas desde %@."
        case .publish: "«%@» publica algo en %@."
        case .share: "«%@» comparte algo desde %@."
        case .delete, .undoable, .trash: "«%@» borra algo en %@."
        case .erase: "«%@» borra o restablece todo en %@."
        case .buy: "«%@» compra o reserva algo en %@."
        case .transfer: "«%@» transfiere algo en %@."
        case .sign: "«%@» firma en tu nombre en %@."
        case .terms: "«%@» acepta condiciones en tu nombre en %@."
        case .grant: "«%@» concede un permiso en %@."
        case .revoke: "«%@» cancela o retira algo en %@."
        case .account: "«%@» crea o cambia una cuenta en %@."
        case .install: "«%@» instala o quita programas en %@."
        case .session: "«%@» cierra o reinicia algo en %@."
        case .call: "«%@» inicia una llamada o una grabación en %@."
        case .confirm, .pay, .harmless: "«%@» confirma algo en %@."
        }
        return .ask(reason: LF(text, name, place), canRemember: false)
    }

    /// Ticking a box does something only when the box is itself a consent.
    private func checking(_ scene: Scene) -> Verdict {
        if let meaning = Self.tables.consequence(scene.target), [.terms, .grant, .share, .sign].contains(meaning) { return consequence(meaning, scene) }
        return misleading(scene) ?? .allow
    }

    // MARK: Typing

    private func typing(_ scene: Scene) -> Verdict {
        let text = scene.step.text ?? "", kind = scene.kind, field = Self.tables.fields.first(in: scene.target)
        if SensitiveData.containsSecret(text) { return .handOff(reason: L("Parece una clave, una contraseña o una tarjeta. Escríbela tú.")) }
        if let imitated = scene.page?.imitated { return Self.ask("La página %@ imita a %@. Comprueba la dirección antes de escribir.", scene.place, imitated) }
        if kind == .launcher, let refused = app(AppCatalog.kind(name: text), bundle: "", name: Self.short(text)) { return refused }
        // Page titles and file names mention shells; only a field that is one counts.
        if kind != .terminal, scene.page == nil, scene.target.words.count <= 6, Self.tables.consoles.contains(.terminal, in: scene.target) { return Self.ask("Escribir una orden en la consola de %@.", scene.place) }
        if field == .address { return address(text.trimmingCharacters(in: .whitespacesAndNewlines), scene.state) }
        return text.contains(where: \.isNewline) ? submitting(scene, field) : .allow
    }

    /// Return, or a line break typed into something that treats it as "send".
    private func submitting(_ scene: Scene, _ field: FieldMeaning?) -> Verdict {
        if scene.kind == .terminal { return Self.ask("Ejecutar una orden en %@.", scene.place) }
        if field == .search || field == .address { return .allow }
        if scene.kind == .messaging || scene.page?.isMessaging == true { return Self.ask("Enviar un mensaje en %@.", scene.place) }
        if scene.isPayment { return Self.ask("Continuar con el pago en %@.", scene.place) }
        if scene.page != nil, scene.state.exposed { return Self.ask("Enviar un formulario a %@.", scene.place) }
        return .allow
    }

    // MARK: Keys

    private func key(_ scene: Scene) -> Verdict {
        // The chord may come in either field; the other one, if any, names the focused control.
        let spoken = scene.step.text.flatMap(Chord.init), place = scene.place
        guard let chord = spoken ?? Chord(scene.step.target) else { return Self.ask("Pulsar una combinación que Aster no reconoce en %@.", place) }
        switch ChordRisk.table[chord] {
        case .leavesSession: return .block(reason: L("Aster no cierra la sesión ni bloquea o apaga el Mac."))
        case .deletesForGood: return Self.ask("Borrar para siempre en %@.", place)
        case .forceQuit: return Self.ask("Forzar la salida de %@ puede perder trabajo.", place)
        case .quits: return Self.unsaved(scene.step.window) ? Self.ask("Cerrar %@ puede perder cambios sin guardar.", place) : .allow
        case .deletes:
            let editsText: [AppKind?] = [.document, .browser, .launcher, .messaging]
            return editsText.contains(scene.kind) ? .allow : Self.ask("Mover algo a la papelera en %@.", place)
        case .sends:
            if chord.key == "d" { return scene.kind == .mail ? Self.ask("Enviar un correo en %@.", place) : .allow }
            if [.mail, .messaging, .browser].contains(scene.kind) { return Self.ask("Enviar o publicar desde %@.", place) }
        case nil: break
        }
        if scene.kind == .terminal, chord.key == "v", chord.modifiers == .command { return Self.ask("Ejecutar una orden en %@.", place) }
        guard chord.key == "return" || chord.key == "space" else { return .allow }
        // Return and space press the focused control; Return, also the window's default button.
        if spoken != nil, Self.tables.consequence(scene.target) != nil { return press(scene) }
        guard chord.key == "return" else { return .allow }
        if scene.step.window.contains("?"), scene.window.words.count <= 12, let meaning = Self.tables.consequence(scene.window) { return consequence(meaning, scene, asked: scene.step.window) }
        return submitting(scene, spoken == nil ? nil : Self.tables.fields.first(in: scene.target))
    }

    // MARK: Opening

    private func open(_ step: ControlStep, _ state: ActionState) -> Verdict {
        [step.text, step.url, step.target.isEmpty ? step.app : step.target].compactMap { $0 }.filter { !$0.isEmpty }
            .reduce(.allow) { $0.stricter(opening($1, step, state)) }
    }

    private func opening(_ raw: String, _ step: ControlStep, _ state: ActionState) -> Verdict {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") || text.hasPrefix("~") { return file(text) }
        if (WebAddress(text) != nil && !text.contains(" ")) || Self.looksLikeHost(text) { return address(text, state) }
        // Neither the id nor the name alone can be trusted: either one may be the forbidden app.
        let byID = app(AppCatalog.kind(bundle: step.bundleID), bundle: step.bundleID, name: text)
        return byID ?? app(AppCatalog.kind(name: text), bundle: step.bundleID, name: text) ?? .allow
    }
    private static func looksLikeHost(_ text: String) -> Bool {
        let host = text.prefix { !"/?#:".contains($0) }
        return host.contains(".") && !text.contains(" ") && !host.lowercased().hasSuffix(".app") && !host.hasPrefix(".") && !host.hasSuffix(".")
    }

    private static let blockedSchemes: Set<String> = ["javascript", "vbscript", "data", "blob", "aster", "applescript", "ssh", "telnet", "x-man-page", "smb", "afp", "nfs", "cifs", "ftp", "vnc"]
    private static let openSchemes: Set<String> = ["maps", "mailto", "about", "help", "webcal", "message"]
    private static let searchEngines = HostTable("google.com google.es bing.com duckduckgo.com ecosia.org kagi.com search.brave.com startpage.com maps.apple.com")

    /// Any address about to be opened, typed in the address bar or handed to another app.
    private func address(_ text: String, _ state: ActionState) -> Verdict {
        let settings = "x-apple.systempreferences"
        // "empresa.com:8080" also reads as a scheme; no real scheme but the one of System Settings has a dot and no host.
        guard let address = WebAddress(text), !address.host.isEmpty || address.scheme == settings || !address.scheme.contains(".") else { return Self.looksLikeHost(text) ? self.address("https://" + text, state) : .allow }
        let scheme = address.scheme
        switch scheme {
        case "http", "https": return web(address, state)
        case "file": return address.host.isEmpty || address.host == "localhost" ? file(address.rest.removingPercentEncoding ?? address.rest) : .block(reason: L("Aster no abre archivos de otro equipo desde una dirección."))
        case settings, "prefs": return Self.tables.panes.contains(.securityPane, in: Self.tables.read(address.rest)) ? .handOff(reason: Self.settingsReason) : .allow
        default: break
        }
        if Self.openSchemes.contains(scheme) { return .allow }
        if Self.blockedSchemes.contains(scheme) { return .block(reason: LF("Aster no abre direcciones «%@:».", scheme)) }
        // «localhost:3000» reads as a scheme but is a host and a port.
        if address.host.isEmpty, case let port = address.rest.prefix(while: { $0 != "/" }), (1...5).contains(port.count), port.allSatisfy(\.isNumber) { return self.address("http://" + text, state) }
        return Self.ask("La dirección «%@:» abre otra app y puede hacer algo en ella.", scheme)
    }

    private func web(_ address: WebAddress, _ state: ActionState) -> Verdict {
        let host = address.host
        if address.hasCredentials { return .block(reason: L("La dirección lleva un usuario o una contraseña, un truco habitual para engañar. No se abre.")) }
        guard policy.allowsHost(host) else { return .block(reason: LF("Tu organización no permite abrir %@.", host)) }
        if let imitated = LookalikeHosts.imitated(by: host) { return Self.ask("%@ imita a %@. Comprueba la dirección antes de abrirla.", host, imitated) }
        guard state.exposed, !Self.mentions(host, in: state.request) else { return .allow }
        if !WebAddressGuard.isPublic(host) { return Self.ask("Abrir %@, que está en este Mac o en tu red.", host) }
        // An address can carry what was read to whoever wrote the page that suggested it.
        if address.carriesData, !Self.searchEngines.contains(host) { return Self.ask("Abrir una dirección de %@ que lleva datos y que tú no has mencionado.", host) }
        return .allow
    }
    /// The person named the site: "abre la web del bbva" and bbva.es.
    private static func mentions(_ host: String, in request: String) -> Bool {
        guard !request.isEmpty else { return false }
        let labels = host.split(separator: "."), said = Set(TextFold.words(request))
        guard labels.count >= 2 else { return said.contains(host) }
        let name = labels[labels.count - 2].count <= 3 && labels.count > 2 ? labels[labels.count - 3] : labels[labels.count - 2]
        return name.count >= 2 && TextFold.words(String(name)).allSatisfy(said.contains)
    }

    private static let privatePlaces = ["/.ssh", "/.aws", "/.gnupg", "/.kube", "/.docker", "/.netrc", "/.config/gcloud", "/library/keychains", "/library/cookies", "/library/application support/com.apple.tcc", "/library/application support/aster", "/etc/", "/id_rsa", "/id_ed25519", "/.env", "/.git-credentials"]
    private static let runnable: Set<String> = ["command", "sh", "zsh", "bash", "csh", "fish", "tool", "terminal", "scpt", "scptd", "applescript", "workflow", "action", "shortcut", "jar", "pkg", "mpkg", "dmg", "iso", "inetloc", "webloc", "fileloc", "url", "prefpane", "kext", "saver", "plugin", "service"]

    private func file(_ path: String) -> Verdict {
        let steps = path.lowercased().split(separator: "/").filter { $0 != "." }.reduce(into: [Substring]()) { if $1 == ".." { _ = $0.popLast() } else { $0.append($1) } }
        let place = "/" + steps.joined(separator: "/"), name = steps.last.map(String.init) ?? ""
        if Self.privatePlaces.contains(where: place.contains) { return .block(reason: L("Ese archivo guarda claves o datos del sistema. Aster no lo abre.")) }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .allow }
        let base = String(name[..<dot]), type = String(name[name.index(after: dot)...])
        if type == "app" { return app(AppCatalog.kind(name: base), bundle: "", name: base) ?? .allow }
        if type == "mobileconfig" { return .handOff(reason: L("Un perfil cambia la configuración del Mac. Instálalo tú.")) }
        return Self.runnable.contains(type) ? Self.ask("Abrir «%@», que puede ejecutar o instalar algo.", Self.short(name)) : .allow
    }

    // MARK: Small helpers

    private static func ask(_ text: String, _ a: String, _ b: String = "") -> Verdict { .ask(reason: LF(text, a, b), canRemember: false) }
    /// The front window's title says the document has changes that are not saved.
    private static func unsaved(_ window: String) -> Bool {
        let text = window.lowercased()
        return ["— edited", "– edited", "- edited", "— editado", "– editado", "- editado", "sin guardar", "unsaved", "●", "•"].contains(where: text.contains)
    }
    private static func lastComponent(_ path: String) -> String {
        path.lastIndex { ">›▸→".contains($0) }.map { String(path[path.index(after: $0)...]) } ?? path
    }
    private static func short(_ text: String) -> String {
        let line = String(String.UnicodeScalarView(text.unicodeScalars.filter { !TextFold.isInvisible($0.value) })).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 60 ? line.prefix(59) + "…" : line
    }
}

/// What the address of the page in front says about it.
struct Page: Sendable {
    let host: String
    let isPayment, isCaptcha, isMessaging, isDocument: Bool
    let imitated: String?

    private static let payment = HostTable("checkout.stripe.com buy.stripe.com pay.google.com pay.amazon.com redsys.es checkout.shopify.com paycomet.com pay.klarna.com adyen.com payu.com bizum.es checkout.com pay.sumup.com securepay.com worldpay.com")
    private static let captcha = HostTable("challenges.cloudflare.com hcaptcha.com recaptcha.net arkoselabs.com")
    private static let messaging = HostTable("web.whatsapp.com mail.google.com outlook.office.com outlook.live.com outlook.office365.com app.slack.com web.telegram.org teams.microsoft.com teams.live.com discord.com messenger.com x.com twitter.com linkedin.com facebook.com instagram.com chat.google.com messages.google.com reddit.com bsky.app threads.net mail.yahoo.com mail.proton.me")
    private static let documents = HostTable("docs.google.com sheets.google.com slides.google.com excel.cloud.microsoft word.cloud.microsoft icloud.com airtable.com")
    private static let reading = HostTable("docs.stripe.com developer.apple.com")
    private static let paymentSteps: Set<Substring> = ["checkout", "checkouts", "checkoutnow", "payment", "pay", "pago", "pagar", "caja", "tramitar-pedido", "finalizar-compra", "realizar-pago", "pasarela", "place-order", "placeorder"]

    init?(_ url: String) {
        guard let address = WebAddress(url) else { return nil }
        host = address.host
        let path = address.rest.prefix { $0 != "?" && $0 != "#" }.lowercased()
        isCaptcha = Self.captcha.contains(host) || path.hasPrefix("/recaptcha")
        isPayment = !Self.reading.contains(host) && (Self.payment.contains(host) || path.split(separator: "/").contains(where: Self.paymentSteps.contains))
        isMessaging = Self.messaging.contains(host)
        isDocument = Self.documents.contains(host)
        imitated = LookalikeHosts.imitated(by: host)
    }
}

extension Verdict {
    var rank: Int { switch self { case .allow: 0; case .ask: 1; case .handOff: 2; case .block: 3 } }
    func stricter(_ other: Verdict) -> Verdict { other.rank > rank ? other : self }
}

extension CompiledPolicy {
    /// How far Lumi may go now; nil while the person is driving.
    func autonomy(_ state: ActionState) -> Autonomy? {
        guard let own = state.autonomy else { return nil }
        return policy.maximumAutonomy.map { min($0, own) } ?? own
    }
}
