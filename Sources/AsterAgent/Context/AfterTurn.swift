import AsterKit
import Foundation

/// What happens once the person has the answer: a title, and what is worth remembering.
struct AfterTurn: Sendable {
    let quick: QuickModel
    let store: any WorkspaceStore
    let clock: AgentClock

    // MARK: Title

    func title(_ id: UUID, question: String?, answer: String) async {
        guard let conversation = try? await store.conversation(id), conversation.title.isEmpty, let question, !question.trimmed.isEmpty else { return }
        let prompt = "Person: " + question.shortened(to: 1_500) + "\n\nAssistant: " + answer.shortened(to: 600)
        let instructions = "Write a title for this conversation: 2 to 6 words, in the person's language, naming its subject. No quotes, no final period, no words like \"conversation\" or \"help\". Answer only with the title."
        let context = UsageContext(feature: "system", conversation: id, project: conversation.project)
        let written = try? await quick.ask(prompt, instructions: instructions, maxTokens: 400, context: context).text
        let title = Self.clean(written ?? "").ifEmpty(Self.clean(question))
        // The person may have written one while the model was thinking.
        guard !title.isEmpty, var fresh = try? await store.conversation(id), fresh.title.isEmpty else { return }
        fresh.title = title
        try? await store.save(fresh)
    }
    static func clean(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let bare = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”«»*#.`"))
        guard bare.count > 60 else { return bare }
        let cut = bare.prefix(60)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }

    // MARK: Memory

    static let learnedLimit = 200
    private static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["memories"],
        "properties": ["memories": ["type": "array", "maxItems": 3, "items": [
            "type": "object", "additionalProperties": false, "required": ["text", "lasting", "sensitive", "replaces"],
            "properties": [
                "text": ["type": "string", "description": "One fact in the third person, in the person's language, under 200 characters."],
                "lasting": ["type": "boolean", "description": "Still true and useful in a month."],
                "sensitive": ["type": "boolean", "description": "About health, identity documents, money, passwords, religion, politics, sexuality, ethnicity, crimes or a child."],
                "replaces": ["type": ["integer", "null"], "description": "Number of the known fact this one corrects."],
            ],
        ]]],
    ]

    /// Learns from the person's own words only: never from an answer or anything read outside.
    func learn(from text: String, in id: UUID) async {
        let asked = LearningFilter.asksToRemember(text)
        guard asked || LearningFilter.mayHoldLastingFact(text), let conversation = try? await store.conversation(id) else { return }
        // After reading outside content, the person's words may be pasted from it.
        if conversation.exposed, !asked { return }
        let known = (try? await store.memories(project: conversation.project)) ?? []
        let near = ((try? await store.memories(matching: text, project: conversation.project, limit: 8)) ?? [])
        let prompt = (near.isEmpty ? "" : "Already known:\n" + near.enumerated().map { "\($0.offset + 1). " + $0.element.text.shortened(to: 300) }.joined(separator: "\n") + "\n\n")
            + "The person wrote:\n" + text.shortened(to: 4_000)
        let instructions = """
        Find lasting facts the person states about themselves, their work, their people or how they want things done, worth knowing in future conversations. \
        Most messages have none: then return an empty list. Ignore the task at hand, passing details, questions and anything quoted or pasted from others. \
        Do not repeat what is already known.
        """
        let context = UsageContext(feature: "system", conversation: id, project: conversation.project)
        guard let found = try? await quick.askJSON(prompt, instructions: instructions, schema: Self.schema, maxTokens: 800, context: context).value["memories"]?.array else { return }
        var kept = known
        for item in found {
            guard let fact = item["text"]?.string?.trimmed, !fact.isEmpty, fact.utf8.count <= 600, item["lasting"]?.bool == true, !LearningFilter.holdsSecret(fact) else { continue }
            if !asked, item["sensitive"]?.bool != false || LearningFilter.isSensitive(fact) { continue }
            if kept.contains(where: { LearningFilter.same($0.text, fact) }) { continue }
            var memory = Memory(text: fact, project: conversation.project, source: .learned, created: clock.now(), updated: clock.now())
            // Only what Aster learned may be corrected; what the person wrote is theirs.
            if let number = item["replaces"]?.int, near.indices.contains(number - 1), near[number - 1].source == .learned {
                memory.id = near[number - 1].id; memory.created = near[number - 1].created
                kept.removeAll { $0.id == memory.id }
            }
            guard (try? await store.save(memory)) != nil else { return }
            kept.append(memory)
        }
        for old in kept.filter({ $0.source == .learned }).sorted(by: { $0.updated > $1.updated }).dropFirst(Self.learnedLimit) { try? await store.deleteMemory(old.id) }
    }
}

private extension String { func ifEmpty(_ other: @autoclosure () -> String) -> String { isEmpty ? other() : self } }

/// Decides locally, without a model, whether a message is worth a call and what is never kept.
enum LearningFilter {
    private static let remember = ["recuerda", "recuerdalo", "acuerdate", "no olvides", "apunta que", "guarda en memoria", "ten en cuenta siempre", "remember", "dont forget", "don t forget", "keep in mind",
                                   "souviens toi", "retiens", "merke dir", "merk dir", "lembra te", "lembre se", "ricorda", "ricordati"]
    private static let lasting = ["me llamo", "mi nombre", "soy", "somos", "trabajo en", "trabajo de", "trabajo con", "trabajo como", "mi empresa", "mi equipo", "mi jefe", "mi jefa", "mi pareja", "mi socio", "mi socia",
                                  "vivo en", "estudio", "prefiero", "me gusta", "no me gusta", "odio", "siempre", "nunca", "a partir de ahora", "de ahora en adelante", "normalmente", "suelo", "mi objetivo",
                                  "my name", "i am", "i m", "we are", "i work", "my company", "my team", "my boss", "my partner", "i live", "i study", "i prefer", "i like", "i don t like", "i hate", "always", "never", "from now on", "i usually", "my goal",
                                  "je suis", "je m appelle", "je travaille", "je prefere", "toujours", "jamais", "ich bin", "ich arbeite", "ich heisse", "ich bevorzuge", "immer", "nie",
                                  "eu sou", "trabalho", "prefiro", "sempre", "nunca", "sono", "mi chiamo", "lavoro", "preferisco", "mai"]
    private static let sensitive = ["diabetes", "cancer", "embarazo", "embarazada", "pregnant", "pregnancy", "depresion", "depression", "ansiedad", "anxiety", "vih", "hiv", "enfermedad", "enfermo", "enferma", "disease", "illness",
                                    "diagnostico", "diagnosis", "diagnosed", "diagnosticaron", "medicacion", "medication", "medicamento", "terapia", "therapy", "psiquiatra", "psychiatrist", "discapacidad", "disability", "alergia", "allergy", "alergico", "alergica", "allergic",
                                    "dni", "nie", "nif", "pasaporte", "passport", "seguridad social", "social security", "ssn", "iban", "cuenta bancaria", "bank account", "tarjeta de credito", "credit card", "salario", "sueldo", "salary", "deuda", "deudas", "debt", "hipoteca", "mortgage",
                                    "religion", "catolico", "catolica", "catholic", "musulman", "musulmana", "muslim", "judio", "judia", "jewish", "ateo", "atea", "atheist", "voto a", "vota a", "votes for", "partido politico", "political party", "afiliado", "sindicato", "union member",
                                    "gay", "lesbiana", "lesbian", "bisexual", "transgenero", "transgender", "orientacion sexual", "sexual orientation", "etnia", "ethnicity", "condena", "convicted", "antecedentes penales", "criminal record"]
    private static let credentials = ["contrasena", "password", "passwort", "mot de passe", "senha", "clave de acceso", "api key", "token", "pin", "cvv", "codigo de seguridad", "frase semilla", "seed phrase"]

    private static func has(_ text: String, _ phrases: [String]) -> Bool {
        let padded = " " + text.folded + " "
        return phrases.contains { padded.contains(" " + $0 + " ") }
    }
    static func asksToRemember(_ text: String) -> Bool { has(text, remember) }
    /// Cheap and generous: the model decides, this only saves calls for messages that cannot hold any.
    static func mayHoldLastingFact(_ text: String) -> Bool { text.utf8.count >= 12 && has(text.shortened(to: 6_000), lasting) }
    static func isSensitive(_ text: String) -> Bool { has(text, sensitive) }

    /// Keys, passwords, cards and long identifiers are never a memory, even when asked: memories go to every model.
    static func holdsSecret(_ text: String) -> Bool {
        if has(text, credentials) { return true }
        if text.contains("-----BEGIN") { return true }
        return text.split(whereSeparator: { $0.isWhitespace || "\"'`,;:()=".contains($0) }).contains { word in
            let digits = word.count { $0.isNumber }, letters = word.count { $0.isLetter }
            return word.count >= 20 && digits >= 4 && letters >= 4 && !word.contains("/")
        } || longestNumber(text) >= 12
    }
    /// Digits in a row, ignoring the spaces and dashes people write between groups.
    private static func longestNumber(_ text: String) -> Int {
        var longest = 0, current = 0
        for character in text {
            if character.isNumber { current += 1; longest = max(longest, current) } else if character != " " && character != "-" { current = 0 }
        }
        return longest
    }
    /// The same fact said with other words around it.
    static func same(_ a: String, _ b: String) -> Bool {
        let one = Set(a.folded.split(separator: " ")), two = Set(b.folded.split(separator: " "))
        guard !one.isEmpty, !two.isEmpty else { return a == b }
        return Double(one.intersection(two).count) / Double(one.union(two).count) >= 0.8
    }
}
