import AsterKit
import Foundation

/// Measures the store on a real file with the sizes of `docs/architecture.md`.
public enum StoreBenchmark {
    /// `messages` is the size of the whole workspace; one conversation has 5,000 of them (fewer if the
    /// workspace is smaller). `folder` holds a temporary file that is always deleted.
    public static func run(messages: Int = 100_000, samples: Int = 200, in folder: URL = FileManager.default.temporaryDirectory) async throws -> [BenchmarkResult] {
        let home = folder.appendingPathComponent("aster-bench-" + UUID().uuidString), file = home.appendingPathComponent("aster.sqlite")
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try await WorkspaceDatabase.open(at: file), long = Conversation(title: "Conversación larga"), size = "\(messages) mensajes"
        try await fill(store, messages: messages, long: long)
        var results: [BenchmarkResult] = []

        var random = Generator(seed: 7)
        let texts = (0..<samples + 5).map { _ in random.text(words: 60) }
        var next = 0
        results.append(try await Benchmark.measure("Guardar un mensaje", count: samples, budgetMS: 5, note: "60 palabras, con índice de búsqueda y confirmado en disco. \(size).") {
            try await store.save(ChatMessage(role: .user, text: texts[next]), in: long.id)
            next += 1
        })
        results.append(try await Benchmark.measure("Abrir una conversación de \(min(5000, messages)) mensajes", count: samples, budgetMS: 100, note: "Los 60 últimos, uno de cada cinco con llamadas a herramientas. No incluye pintarlos.") {
            guard try await store.messages(in: long.id, limit: 60, before: nil).count == min(60, messages) else { throw AsterError(.internalError, L("La medida no ha encontrado sus datos.")) }
        })
        let word = Generator.word
        for (name, query) in [("palabra rara", word(4990)), ("dos palabras", word(12) + " " + word(40)), ("dos letras", String(word(3).prefix(2))), ("cuatro letras", String(word(3).prefix(4))), ("palabra muy común", "de")] {
            results.append(try await Benchmark.measure("Buscar: \(name)", count: max(20, samples / 4), budgetMS: 50, note: "Los 30 mejores con extracto. \(size).") { _ = try await store.search(query, limit: 30) })
        }
        results.append(try await Benchmark.measure("Listar 200 conversaciones", count: samples, note: size + ".") { _ = try await store.conversations(kind: nil, project: nil, archived: false, limit: 200, before: nil) })
        await store.close()
        results.append(try await Benchmark.measure("Abrir el archivo en frío", count: max(10, samples / 10), warmup: 1, budgetMS: 50, note: "Abrir, comprobar la versión y listar 50 conversaciones; el sistema puede tener el archivo en memoria.") {
            let opened = try await WorkspaceDatabase.open(at: file)
            _ = try await opened.conversations(kind: nil, project: nil, archived: false, limit: 50, before: nil)
            await opened.close()
        })
        return results
    }

    private static func fill(_ store: WorkspaceDatabase, messages: Int, long: Conversation) async throws {
        let first = min(5000, messages), start = Date(timeIntervalSinceNow: -Double(messages) * 60)
        try await store.transaction { t in
            var random = Generator(seed: 42)
            var conversation = long, left = 0
            for index in 0..<messages {
                if index == 0 { left = first } else if left == 0 {
                    conversation = Conversation(title: random.text(words: 5), created: start, updated: start + Double(index) * 60)
                    left = 95
                }
                if index == 0 || left == 95 { try t.save(conversation) }
                left -= 1
                guard let owner = try t.db.first("SELECT n FROM conversations WHERE id = ?", conversation.id, read: { $0.int(0) }) else { continue }
                try t.insert(message(index, date: start + Double(index) * 60, &random), owner: owner)
            }
        }
        try await store.checkpoint()
    }
    private static func message(_ index: Int, date: Date, _ random: inout Generator) -> ChatMessage {
        guard index % 2 == 1 else { return ChatMessage(role: .user, text: random.text(words: 12), date: date) }
        var parts: [ContentPart] = [.text(random.text(words: 70))]
        if index % 5 == 1 { parts.append(.toolCall(ToolCall(id: "call_\(index)", name: "web_search", arguments: ["query": .string(random.text(words: 6)), "limit": 5]))) }
        return ChatMessage(role: .assistant, parts: parts, date: date, model: ModelRef(provider: "bench", model: "model"))
    }

    /// Repeatable text whose words follow the usual distribution: a few everywhere, most of them rare.
    private struct Generator {
        private var state: UInt64
        private static let common = ["de", "la", "que", "el", "en", "y", "a", "los", "se", "del", "las", "un", "por", "con", "no", "una", "su", "para", "es", "al"]
        private static let syllables = ["ca", "me", "to", "ri", "pre", "su", "lo", "na", "ción", "vi", "des", "par", "te", "ga", "fo", "mun", "der", "li", "sa", "bro", "que", "ñe", "ma", "ti", "ro", "con", "pu", "ja", "cen", "do"]
        /// The n-th most used word of an invented vocabulary of 5,000.
        static func word(_ rank: Int) -> String {
            var word = ""
            for (position, step) in [7, 11, 17, 23].prefix(2 + rank % 3).enumerated() {
                let index: Int = rank * step + rank / 30 + position
                word += syllables[index % syllables.count]
            }
            return word
        }
        init(seed: UInt64) { state = seed }
        private mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        mutating func text(words: Int) -> String {
            var text = ""
            for _ in 0..<words {
                if !text.isEmpty { text += " " }
                let value = next()
                if value < 0.45 { text += Self.common[Int(value / 0.45 * 20)] } else {
                    let rank = next()
                    text += Self.word(Int(rank * rank * rank * 5000))
                }
            }
            return text
        }
    }
}
