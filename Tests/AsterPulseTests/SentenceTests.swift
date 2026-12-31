import AsterKit
import Foundation
import Testing
@testable import AsterPulse

let madrid = TimeZone(identifier: "Europe/Madrid")!, boise = TimeZone(identifier: "America/Boise")!
func at(_ text: String, _ zone: TimeZone = madrid) -> Date { LocalDate.parse(text, now: Date(timeIntervalSince1970: 1_800_000_000), zone: zone)! }
func local(_ date: Date?, _ zone: TimeZone = madrid) -> String {
    guard let date else { return "nil" }
    let civil = CivilTime(zone); return civil.key(date) + "T" + CivilTime.clock(civil.moment(date).minute)
}

/// Wednesday.
private let now = at("2027-02-10T10:20")

@Suite struct SentenceTests {
    /// Sentence, what wakes it, first wake-up, last moment.
    @Test(arguments: [
        ("cada lunes a las 9 prepárame un resumen de ventas", "9:00 [2]", "2027-02-15T09:00", nil),
        ("todas las mañanas dime qué tiempo hace", "8:00 []", "2027-02-11T08:00", nil),
        ("todas las mañanas a las 7 y media hazme un plan", "7:30 []", "2027-02-11T07:30", nil),
        ("cada noche a las 10 repasa mis gastos", "22:00 []", "2027-02-10T22:00", nil),
        ("todos los días a las 18:45 busca noticias de energía", "18:45 []", "2027-02-10T18:45", nil),
        ("a diario a las 6 de la tarde revisa las métricas", "18:00 []", "2027-02-10T18:00", nil),
        ("los martes y jueves a las 11 prepara el acta", "11:00 [3, 5]", "2027-02-11T11:00", nil),
        ("de lunes a viernes a las 8:15 resume la prensa", "8:15 [2, 3, 4, 5, 6]", "2027-02-11T08:15", nil),
        ("entre semana a las 9 y cuarto revisa la web", "9:15 [2, 3, 4, 5, 6]", "2027-02-11T09:15", nil),
        ("los fines de semana al mediodía propón un plan", "12:00 [1, 7]", "2027-02-13T12:00", nil),
        ("cada lunes, miércoles y viernes a las 10 entrena mi inglés", "10:00 [2, 4, 6]", "2027-02-12T10:00", nil),
        ("todos los viernes a las 5 cierra la semana hasta el 30 de abril", "17:00 [6]", "2027-02-12T17:00", "2027-04-30T23:59"),
        ("cada semana revisa los precios de la competencia", "9:00 [2]", "2027-02-15T09:00", nil),
        ("dos veces al día comprueba el servidor", "9:00 [] +18:00", "2027-02-10T18:00", nil),
        ("todos los días a las 9 y a las 18 mira el saldo", "9:00 [] +18:00", "2027-02-10T18:00", nil),
        ("el día 1 de cada mes prepara la factura", "9:00 [] m[1]", "2027-03-01T09:00", nil),
        ("cada mes el día 15 a las 12 revisa el presupuesto", "12:00 [] m[15]", "2027-02-15T12:00", nil),
        ("el último día de cada mes cierra las cuentas", "9:00 [] m[-1]", "2027-02-28T09:00", nil),
        ("a final de mes haz el balance", "9:00 [] m[-1]", "2027-02-28T09:00", nil),
        ("el primer lunes de cada mes a las 10 prepara el comité", "10:00 [2] m[1, 2, 3, 4, 5, 6, 7]", "2027-03-01T10:00", nil),
        ("el último viernes de cada mes envía el informe", "9:00 [6] m[-7, -6, -5, -4, -3, -2, -1]", "2027-02-26T09:00", nil),
        ("cada 2 horas en horario laboral hasta el 15 de marzo mira si hay plazas", "every 120 9:00-18:00 [2, 3, 4, 5, 6]", "2027-02-10T11:00", "2027-03-15T23:59"),
        ("cada media hora entre las 9 y las 14 comprueba la cola", "every 30 9:00-14:00 []", "2027-02-10T10:30", nil),
        ("cada 45 minutos mira el estado del pedido", "every 45", "2027-02-10T11:05", nil),
        ("cada dos semanas a las 9 revisa los contratos", "every 20160", "2027-02-11T09:00", nil),
        ("cada tres días a las 20:00 riega recordatorios de estudio", "every 4320", "2027-02-10T20:00", nil),
        ("mañana a las 10 llama al banco", "10:00 []", "2027-02-11T10:00", "2027-02-11T10:00"),
        ("recuérdame el viernes a las 9 pagar el alquiler", "9:00 []", "2027-02-12T09:00", "2027-02-12T09:00"),
        ("recuérdame en 20 minutos sacar la pizza", "10:40 []", "2027-02-10T10:40", "2027-02-10T10:40"),
        ("el 3 de marzo a las 12 prepara la visita", "12:00 []", "2027-03-03T12:00", "2027-03-03T12:00"),
        ("pasado mañana por la tarde revisa el informe", "16:00 []", "2027-02-12T16:00", "2027-02-12T16:00"),
        ("a partir del 1 de marzo, todos los días a las 9 mide el tráfico", "9:00 []", "2027-03-01T09:00", nil),
        ("cada día a las 9 durante 2 semanas dame un ejercicio", "9:00 []", "2027-02-11T09:00", "2027-02-24T23:59"),
        ("every monday at 9 prepare a sales summary", "9:00 [2]", "2027-02-15T09:00", nil),
        ("every morning tell me the weather", "8:00 []", "2027-02-11T08:00", nil),
        ("every weekday at 5pm close my day", "17:00 [2, 3, 4, 5, 6]", "2027-02-10T17:00", nil),
        ("every evening at 7:30 plan tomorrow's meals", "19:30 []", "2027-02-10T19:30", nil),
        ("on mondays and thursdays at half past ten review the board", "10:30 [2, 5]", "2027-02-11T10:30", nil),
        ("every 3 hours check the status page until march 15", "every 180", "2027-02-10T13:20", "2027-03-15T23:59"),
        ("every hour during working hours check the queue", "every 60 9:00-18:00 [2, 3, 4, 5, 6]", "2027-02-10T11:00", nil),
        ("every other week on friday at 4pm write the report", "every 20160", "2027-02-12T16:00", nil),
        ("on the 1st of every month draft the invoice", "9:00 [] m[1]", "2027-03-01T09:00", nil),
        ("the last friday of every month at 3pm send the report", "15:00 [6] m[-7, -6, -5, -4, -3, -2, -1]", "2027-02-26T15:00", nil),
        ("remind me tomorrow at noon to call Ana", "12:00 []", "2027-02-11T12:00", "2027-02-11T12:00"),
        ("in 2 hours check the oven", "12:20 []", "2027-02-10T12:20", "2027-02-10T12:20"),
        ("daily at 21:00 for the next 10 days quiz me", "21:00 []", "2027-02-10T21:00", "2027-02-20T23:59"),
        ("monday to friday at 8am read me the headlines", "8:00 [2, 3, 4, 5, 6]", "2027-02-11T08:00", nil),
        ("twice a day check the server", "9:00 [] +18:00", "2027-02-10T18:00", nil),
    ] as [(String, String, String, String?)])
    func schedules(_ sentence: String, _ wakes: String, _ first: String, _ last: String?) throws {
        let r = try #require(SentenceParser.parse(sentence, now: now, zone: madrid), "not understood: \(sentence)")
        #expect(Self.describe(r) == wakes, "\(sentence)")
        #expect(local(r.nextRun) == first, "\(sentence)")
        #expect(r.ends.map { local($0) } == last, "\(sentence)")
        #expect(!r.title.isEmpty && !r.brief.isEmpty)
    }

    @Test(arguments: [
        ("cuando llegue un correo de Ana, avísame", [SignalKind.mail], ["Ana"], [], "Correo de Ana"),
        ("cuando llegue un correo de Ana García o de Luis avísame", [.mail], ["Ana García", "Luis"], [], "Correo de Ana García, Luis"),
        ("cada vez que me escriba Marta prepara una respuesta", [.mail], ["Marta"], [], "Prepara una respuesta"),
        ("si recibo un email de pagos@acme.com, crea una tarea", [.mail], ["pagos@acme.com"], [], "Crea una tarea"),
        ("cuando llegue un correo sobre la factura avísame", [.mail], [], ["factura"], "Correo sobre factura"),
        ("cuando cambie mi agenda avísame", [.calendar], [], [], "Cambios en la agenda"),
        ("cuando termine una misión, resúmela", [.missionFinished], [], [], "Resúmela"),
        ("cuando haya un archivo nuevo en la carpeta, clasifícalo", [.files], [], [], "Clasifícalo"),
        ("when an email from Ana arrives, tell me", [.mail], ["Ana"], [], "Correo de Ana"),
        ("whenever Ana Smith writes to me, draft a reply", [.mail], ["Ana Smith"], [], "Draft a reply"),
        ("if my calendar changes, let me know", [.calendar], [], [], "Cambios en la agenda"),
        ("whenever a mission finishes, tell me", [.missionFinished], [], [], "Misiones terminadas"),
        ("cuando llegue un correo de mi jefe avísame", [.mail], [], [], "Correo nuevo"),
    ] as [(String, [SignalKind], [String], [String], String)])
    func events(_ sentence: String, _ kinds: [SignalKind], _ people: [String], _ words: [String], _ title: String) throws {
        let r = try #require(SentenceParser.parse(sentence, now: now, zone: madrid))
        #expect(r.trigger == .signal(kinds)); #expect(r.scope?.people ?? [] == people); #expect(r.scope?.words ?? [] == words)
        #expect(r.title == title); #expect(r.brief == sentence); #expect(r.nextRun == nil)
    }

    @Test func watchingIsAdaptive() throws {
        let flight = try #require(SentenceParser.parse("vigila el precio del vuelo a Boise", now: now, zone: madrid))
        #expect(flight.trigger == .adaptive(minimum: 7200, maximum: 86_400)); #expect(flight.scope?.signals == [])
        let inbox = try #require(SentenceParser.parse("keep an eye on my inbox and my calendar", now: now, zone: madrid))
        #expect(inbox.trigger == .adaptive(minimum: 900, maximum: 43_200)); #expect(inbox.scope?.signals == [.mail, .calendar])
    }

    @Test func readingMailOnScheduleLooksAtMailAndWritingOneDoesNot() throws {
        #expect(SentenceParser.parse("todas las mañanas resúmeme el correo", now: now, zone: madrid)?.scope?.signals == [.mail])
        #expect(SentenceParser.parse("cada lunes a las 9 escribe un correo al equipo", now: now, zone: madrid)?.scope?.signals == nil)
    }

    @Test func autonomyComesFromTheVerbAndNeverPassesTheMaximum() {
        func level(_ s: String, _ m: Autonomy = .act) -> Autonomy? { SentenceParser.parse(s, now: now, zone: madrid, maximum: m)?.autonomy }
        #expect(level("cuando llegue un correo de Ana, avísame") == .observe)
        #expect(level("cada lunes a las 9 prepara el informe") == .prepare)
        #expect(level("cada lunes a las 9 envía el informe") == .ask)
        #expect(level("cada lunes a las 9 envía el informe sin preguntar") == .act)
        #expect(level("cada lunes a las 9 envía el informe sin preguntar", .prepare) == .prepare)
    }

    @Test(arguments: ["", "hola", "ayúdame con los contratos", "organiza mi vida", "¿qué tiempo hace?", "hoy a las 9 llama"])
    func theRestNeedsAModel(_ sentence: String) { #expect(SentenceParser.parse(sentence, now: now, zone: madrid) == nil) }

    @Test func strangeInputNeverCrashes() {
        for s in ["cada 0 horas", "cada 999999999999 días", "el 31 de febrero a las 99", "a las", "every", "hasta", "cuando", "cada cada cada", "25:99", "15/99", String(repeating: "cada ", count: 3000), "de a de a las y", "🙂 cada lunes 🙂"] { _ = SentenceParser.parse(s, now: now, zone: boise) }
    }

    @Test func remindersKeepOnlyWhatToRemember() {
        #expect(Reminder("Recuérdame llamar a Ana")?.text == "Llamar a Ana"); #expect(Reminder("remind me to pay rent")?.text == "Pay rent"); #expect(Reminder("llama a Ana") == nil)
    }

    private static func describe(_ r: Responsibility) -> String {
        func clock(_ m: Int) -> String { String(m / 60) + ":" + (m % 60 < 10 ? "0" : "") + String(m % 60) }
        var text: String
        switch r.trigger {
        case .schedule(let h, let m, let days, _): text = clock(h * 60 + m) + " " + String(describing: days.sorted())
        case .interval(let s):
            text = "every " + String(Int(s / 60))
            if let from = r.scope?.from, let to = r.scope?.to { text += " " + clock(from) + "-" + clock(to) + " " + String(describing: (r.scope?.weekdays ?? []).sorted()) }
        default: text = String(describing: r.trigger)
        }
        if let month = r.scope?.monthDays, !month.isEmpty { text += " m" + String(describing: month.sorted()) }
        for more in (r.scope?.moreTimes ?? []).sorted() { text += " +" + clock(more) }
        return text
    }
}
