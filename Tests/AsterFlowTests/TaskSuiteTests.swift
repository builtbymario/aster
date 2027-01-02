import AsterKit
import Foundation
import Testing
@testable import AsterFlow

/// Commands as people say them, against the pretend Mac, with no model connected.
struct FlowTask: Sendable, CustomTestStringConvertible {
    var command: String, front = "Notas", visit: String?, approve = ApprovalDecision.deny, answer: FlowAnswer?, status = RunStatus.completed
    var expect: @Sendable (SimulatedDesktop.State) -> Bool
    var testDescription: String { command }
    init(_ command: String, on front: String = "Notas", at visit: String? = nil, approve: ApprovalDecision = .deny, answer: FlowAnswer? = nil, _ status: RunStatus = .completed, expect: @escaping @Sendable (SimulatedDesktop.State) -> Bool) {
        self.command = command; self.front = front; self.visit = visit.map { "https://" + $0 }; self.approve = approve; self.answer = answer; self.status = status; self.expect = expect
    }

    static let all: [FlowTask] = [
        // Apps, sites and folders.
        .init("abre Safari") { $0.front == "Safari" },
        .init("Oye Estela, abre la calculadora, por favor") { $0.front == "Calculadora" },
        .init("open mail") { $0.front == "Mail" },
        .init("could you open the calculator?") { $0.front == "Calculadora" },
        .init("abre Mail, no, Safari") { $0.front == "Safari" },
        .init("abre sáfari y ve a wikipedia") { $0.url?.contains("wikipedia.org") == true },
        .init("busca gatos graciosos en youtube") { $0.url?.contains("search_query=gatos") == true },
        .init("search for cheap flights on google") { $0.url?.contains("google") == true && $0.url?.contains("flights") == true },
        .init("abre tienda.example") { $0.url == "https://tienda.example" },
        .init("go to tienda punto example") { $0.url == "https://tienda.example" },
        .init("abre la carpeta de descargas") { $0.folder == "Descargas" },
        .init("cierra Safari", on: "Safari") { $0.front != "Safari" },
        .init("quit safari", on: "Safari") { $0.front != "Safari" },
        .init("abre Safari, abre Mail y abre la calculadora") { $0.front == "Calculadora" },
        // Browser.
        .init("abre una pestaña nueva", on: "Safari") { $0.tabs == 2 },
        .init("open a new tab and go to tienda.example", on: "Safari") { $0.tabs == 2 && $0.url == "https://tienda.example" },
        .init("abre una pestaña nueva y cierra la pestaña", on: "Safari") { $0.tabs == 1 },
        .init("vuelve atrás", at: "tienda.example") { $0.url == "https://inicio.example" },
        .init("go back", at: "tienda.example") { $0.url == "https://inicio.example" },
        .init("baja", at: "noticias.example") { $0.scrolled == 1 },
        .init("scroll down twice", at: "noticias.example") { $0.scrolled == 2 },
        .init("baja y luego sube", at: "noticias.example") { $0.scrolled == 0 },
        // Equal buttons: places, order and questions.
        .init("pulsa el segundo añadir al carrito", at: "tienda.example") { $0.cart == ["Teclado"] },
        .init("pulsa añadir al carrito del ratón", at: "tienda.example") { $0.cart == ["Ratón"] },
        .init("pulsa añadir al carrito", at: "tienda.example", answer: .option(3)) { $0.cart == ["Monitor"] },
        .init("press add to cart", at: "tienda.example", answer: .text("el del teclado")) { $0.cart == ["Teclado"] },
        .init("pulsa añadir al carrito", at: "tienda.example", answer: .cancel, .stopped) { $0.cart.isEmpty },
        // Forms, with fields that have no name of their own.
        .init("escribe Ana en nombre, elige Francia en país, marca acepto la política de privacidad y pulsa enviar", at: "formulario.example", approve: .allowOnce) { $0.contact == ["name": "Ana", "email": "", "country": "Francia"] },
        .init("escribe ana@ejemplo.es en correo electrónico, activa acepto la política de privacidad y pulsa enviar", at: "formulario.example", approve: .allowOnce) { $0.contact?["email"] == "ana@ejemplo.es" },
        .init("marca acepto la política de privacidad y pulsa enviar", at: "formulario.example", .stopped) { $0.contact == nil },
        .init("pulsa enviar", at: "formulario.example", approve: .allowOnce, .failed) { $0.contact == nil },
        .init("type Acme in workspace name and press save", at: "app.example") { $0.workspace == "Acme" },
        .init("escribe Acme en el nombre del espacio de trabajo y pulsa guardar", at: "app.example", .failed) { $0.workspace == nil },
        .init("turn on dark mode", at: "app.example") { $0.darkMode },
        .init("activa el modo oscuro", at: "app.example") { $0.darkMode },
        // Mail.
        .init("abre Mail y pulsa nuevo mensaje") { $0.composing },
        .init("pulsa nuevo mensaje, escribe luis@empresa.com en para, escribe Reunión en asunto y pulsa enviar", on: "Mail", approve: .allowOnce) { $0.sent == [["to": "luis@empresa.com", "subject": "Reunión", "body": ""]] },
        .init("press new message, type luis@empresa.com in to and press send", on: "Mail", approve: .allowOnce) { $0.sent.first?["to"] == "luis@empresa.com" },
        .init("pulsa nuevo mensaje, escribe luis@empresa.com en para y pulsa enviar", on: "Mail", .stopped) { $0.sent.isEmpty && $0.composing },
        .init("pulsa nuevo mensaje y pulsa cancelar", on: "Mail") { !$0.composing },
        .init("abre el mensaje de Ana López", on: "Mail") { $0.openMessage == 0 },
        .init("abre el segundo mensaje", on: "Mail") { $0.openMessage == 1 },
        .init("pulsa reunión del lunes y pulsa eliminar", on: "Mail", approve: .allowOnce) { $0.inbox == 2 },
        // Notes, menus and dialogs.
        .init("escribe hola mundo") { $0.notes[0].contains("hola mundo") },
        .init("pulsa nueva nota y escribe comprar pan y leche") { $0.notes.contains("comprar pan y leche") },
        .init("create a new note and type buy milk") { $0.notes.contains("buy milk") },
        .init("abre el menú archivo y elige exportar como pdf") { $0.exports.isEmpty },
        .init("abre el menú archivo, elige exportar como pdf y pulsa guardar") { $0.exports == ["Nota"] },
        .init("guarda") { $0.saves == 1 },
        .init("press command s") { $0.saves == 1 },
        .init("pulsa eliminar nota y pulsa cancelar", approve: .allowOnce) { $0.notes.count == 2 },
        .init("busca compra") { $0.front == "Notas" },
        // Calculator.
        .init("pulsa 7, pulsa más, pulsa 8 y pulsa igual", on: "Calculadora") { $0.display == "15" },
        .init("press 9, press times, press 6 and press equals", on: "Calculadora") { $0.display == "54" },
        // Settings: state, not blind presses.
        .init("activa el bluetooth", on: "Ajustes del Sistema") { $0.settings == ["Wi-Fi", "Bluetooth"] },
        .init("turn off wifi", on: "Ajustes del Sistema") { $0.settings.isEmpty },
        .init("activa el wifi", on: "Ajustes del Sistema") { $0.settings == ["Wi-Fi"] },
        .init("enciende el modo no molestar", on: "Ajustes del Sistema") { $0.settings.contains("No molestar") },
        .init("activa la VPN", on: "Ajustes del Sistema", .failed) { !$0.settings.contains("VPN") },
        .init("elige oscuro en apariencia", on: "Ajustes del Sistema") { $0.appearance == "Oscuro" },
        .init("select automático in apariencia", on: "Ajustes del Sistema") { $0.appearance == "Automático" },
        // Files, and an app that accessibility cannot read.
        .init("abre informe.pdf", on: "Finder") { $0.openedFiles == ["informe.pdf"] },
        .init("doble clic en foto.png", on: "Finder") { $0.openedFiles == ["foto.png"] },
        .init("pulsa goma", on: "Lienzo") { $0.tool == "Goma" },
        .init("click relleno", on: "Lienzo") { $0.tool == "Relleno" },
        // What has consequences needs a yes, and what is not there is said.
        .init("pulsa borrar cuenta", at: "noticias.example", .stopped) { !$0.accountDeleted },
        .init("pulsa borrar cuenta", at: "noticias.example", approve: .allowOnce) { $0.accountDeleted },
        .init("pulsa el botón de imprimir", .failed) { $0.notes == ["Ideas", "Compra"] },
        .init("consigue que todo vaya mejor", .failed) { $0.notes == ["Ideas", "Compra"] },
        .init("para") { $0.front == "Notas" },
    ]
}

@Suite struct TaskSuiteTests {
    @Test(arguments: FlowTask.all) func command(_ task: FlowTask) async {
        let stage = await Stage(front: task.front, visit: task.visit, approver: Approver(task.approve))
        let run = await stage.run(task.command) { event, engine in if case .question = event { engine.answer(task.answer ?? .cancel) } }
        #expect(run.status == task.status, "\(run.result?.message ?? "") — \(run.reports.map { "\($0.title): \($0.outcome)" })")
        #expect(task.expect(run.state), "\(run.state)")
    }
}
