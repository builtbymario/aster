import AsterKit
import Testing
@testable import AsterFlow

@Suite struct StepLanguageTests {
    private let plan = """
    Claro, voy a ello:
    ```json
    {"do":"open","app":"Notas"}
    {"do":"press","target":12}
    {"do":"set","target":"Asunto","text":"Llaves { y } y \\"comillas\\" \\u00f1 \\ud83d\\ude00\\nfin","enter":true}
    ```
    [{"do":"key","keys":"cmd+s"},{"do":"menu","path":["Archivo","Exportar…"]}]
    {"do":"done","text":"Listo"}
    """
    private let expected: [StepStreamParser.Item] = [.step(.openApp("Notas")), .step(.press(Target(ref: 12), .single)), .step(.set(Target("Asunto"), "Llaves { y } y \"comillas\" ñ 😀\nfin", enter: true)),
                                                      .step(key("cmd+s")), .step(.menu(["Archivo", "Exportar…"])), .step(.done("Listo"))]

    @Test(arguments: [1, 2, 3, 7, 50, 10_000]) func readsStepsInAnyChunks(_ size: Int) {
        var parser = StepStreamParser(), items: [StepStreamParser.Item] = [], rest = plan[...]
        while !rest.isEmpty { items += parser.feed(String(rest.prefix(size))); rest = rest.dropFirst(size) }
        #expect(items + parser.finish() == expected)
    }
    @Test func givesAStepTheInstantItCloses() {
        var parser = StepStreamParser()
        #expect(parser.feed(#"{"do":"open","app":"Mail""#).isEmpty)
        #expect(parser.feed("}") == [.step(.openApp("Mail"))])
    }
    @Test func anUnfinishedStepIsNeverRun() {
        var parser = StepStreamParser()
        #expect(parser.feed(#"{"do":"press","target":"Borrar"#).isEmpty)
        #expect(parser.finish() == [.invalid("the last step was cut before its end")])
        #expect(parser.feed("{\"do\":\"type\",\"text\":\"a\n{\"do\":\"close\"}") == [.invalid("a step was cut before its end"), .step(.closeWindow)])
    }
    @Test(arguments: [
        #"{"do":"explode"}"#, #"{"app":"Mail"}"#, #"{"do":"press"}"#, #"{"do":"press","target":""}"#, #"{"do":"press","target":3,"force":true}"#, #"{"do":"url","url":"javascript:alert(1)"}"#, #"{"do":"url","url":"file:///etc/passwd"}"#,
        #"{"do":"key","keys":"boom"}"#, #"{"do":"key","keys":"a","times":5000}"#, #"{"do":"scroll","dir":"sideways"}"#, #"{"do":"menu","path":[]}"#, #"{"do":"menu","path":["A",3]}"#, #"{"do":"point","x":5000,"y":1,"what":"x"}"#,
        #"{"do":"check","target":1,"on":"yes"}"#, #"{"do":"wait","ms":99999999}"#, #"{"do":"open","app":"A",}"#, #"{"do":"type","text":null}"#,
    ]) func refusesAnythingElse(_ line: String) {
        var parser = StepStreamParser()
        guard case .invalid? = parser.feed(line).first else { Issue.record("accepted \(line)"); return }
    }
    @Test func writesWhatItReads() throws {
        let steps: [FlowStep] = [.openURL("https://a.es"), .openFile("~/x"), press("Uno", .open), .point(x: 1, y: 1000, what: "logo"), .check(Target("Wifi"), on: false), .type("a\tb", enter: false), key("down", 3), .scroll(Target(ref: 4), .down, amount: 2.5),
                                 .select(option: "Oscuro", from: Target("Apariencia")), .search("x"), .wait(.settled), .wait(.time(milliseconds: 5)), .wait(.appears("A")), .wait(.disappears("B")), .closeWindow, .quitApp("Mail"), .ask("¿Cuál?", options: ["A", "B"]), .look(image: true), .say("Hola"), .done("")]
        for step in steps { #expect(try FlowStep(json: step.json) == step) }
    }
    @Test func survivesHostileInput() {
        var parser = StepStreamParser()
        #expect(parser.feed(String(repeating: "{", count: 100_000)).contains(.invalid("a step was too long")))
        #expect(JSONReader.parse(Array((String(repeating: "[", count: 5000)).utf8)) == nil)
        #expect(JSONReader.parse([0x22, 0xFF, 0x22]) == nil)
        #expect(JSONReader.parse(Array(#""\ud800""#.utf8)) == nil)
    }
}
