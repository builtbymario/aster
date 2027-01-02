import AsterKit
import Foundation

/// Turns what a person typed into an FTS5 expression. Every word goes inside quotes, so operators,
/// parentheses, column names and stray quotes are only text.
enum SearchQuery {
    private static let maximumWords = 12
    private static let maximumLength = 64

    /// Every word must appear. The last one, and any of four letters or more, also matches as a beginning;
    /// a single letter does not, because it would match nearly everything.
    static func allOf(_ text: String) -> String? {
        let words = words(in: text)
        guard !words.isEmpty else { return nil }
        return words.enumerated().map { quoted($1, prefix: $1.count >= ($0 == words.count - 1 ? 2 : 4)) }.joined(separator: " AND ")
    }
    /// Any of the words that carry meaning, longest first; nil when there are none.
    static func anyOf(_ text: String) -> String? {
        var seen: Set<String> = []
        let folded = text.prefix(8000).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count > 2 && $0.count <= maximumLength && !StopWords.all.contains(String($0)) }.map(singular).filter { seen.insert($0).inserted }
        guard !words.isEmpty else { return nil }
        return words.sorted { $0.count > $1.count }.prefix(24).map { quoted($0, prefix: $0.count >= 4) }.joined(separator: " OR ")
    }
    /// True for text the index cannot find by words: symbols, emoji, and scripts written without spaces.
    static func needsLiteral(_ text: String) -> Bool {
        words(in: text).isEmpty || text.unicodeScalars.contains { (0x0E00...0x0EFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
    }

    private static func words(in text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        return text.prefix(1000).components(separatedBy: separators).lazy.map { String($0.prefix(maximumLength)) }
            .filter { $0.contains { $0.isLetter || $0.isNumber } }.prefix(maximumWords).map { $0 }
    }
    private static func quoted(_ word: String, prefix: Bool) -> String { "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"" + (prefix ? " *" : "") }
    /// Enough for Spanish and English plurals: "reuniones" finds "reunión".
    private static func singular(_ word: Substring) -> String {
        guard word.count >= 5 else { return String(word) }
        return String(word.hasSuffix("es") ? word.dropLast(2) : word.hasSuffix("s") ? word.dropLast() : word)
    }
}

/// Words that say nothing about the subject, without accents.
enum StopWords {
    static let all: Set<String> = Set("""
        a al algo alguna alguno algunas algunos ante antes aqui asi aun aunque cada como con contra cual cuales cuando cuanto de del desde donde dos el ella ellas ello ellos en entre era eran eres es esa esas ese eso esos esta \
        estaba estan estar estas este esto estos estoy fue fueron ha habia hace hacer hacia han has hasta hay he la las le les lo los mas me mi mis mucho muchos muy nada ni no nos nosotros nuestra nuestro o os otra otras \
        otro otros para pero poco por porque puede puedes puedo pues que quien quienes quiero se sea ser si sido sin sobre solo son soy su sus tal tambien tan tanto te tengo tiene tienen tienes toda todas todo todos tu tus \
        un una unas uno unos usted ustedes va vamos vas voy y ya yo favor gracias hola quieres necesito dame dime haz \
        about after again all also am an and any are as at be because been before being but by can could did do does doing down each few for from had has have having her here him his how i if in into is it its just let me more \
        most my need no nor not now of off on once only or other our out over own please same she should so some such than that the their them then there these they this those through to too under until up us very want was we \
        were what when where which while who why will with would you your thanks hello
        """.split(separator: " ").map(String.init))
}

extension WorkspaceQueries {
    /// Only the newest matches compete, so a word found everywhere costs the same as a rare one.
    private static let candidates = 1500
    private static let month = 30.0 * 86400

    private struct Scored { var hit: SearchHit; var score: Double }

    func search(_ text: String, limit: Int, now: Date) throws -> [SearchHit] {
        let limit = min(max(0, limit), 200)
        guard limit > 0 else { return [] }
        var found: [SearchHit] = []
        if let query = SearchQuery.allOf(text) { found = try indexed(query, limit: limit, now: now) }
        if found.isEmpty, SearchQuery.needsLiteral(text) { found = try literal(text.trimmingCharacters(in: .whitespacesAndNewlines), limit: limit) }
        return found
    }

    private func indexed(_ query: String, limit: Int, now: Date) throws -> [SearchHit] {
        var all = try messageHits(query, limit: limit, now: now)
        all += try hits(query, .conversation, table: "conversations", select: "x.title, x.updated, x.id", weights: "1.0", boost: 1.3, limit: limit, now: now)
        all += try hits(query, .project, table: "projects", select: "x.name, x.created, NULL", weights: "4.0, 1.0, 0.5", boost: 1.4, limit: limit, now: now)
        all += try hits(query, .task, table: "tasks", select: "x.title, x.created, x.conversation", weights: "2.0, 1.0", boost: 1.1, limit: limit, now: now)
        all += try hits(query, .memory, table: "memories", select: "substr(x.text, 1, 80), x.updated, NULL", weights: "1.0", boost: 1.0, limit: limit, now: now)
        return all.sorted { $0.score > $1.score }.prefix(limit).map(\.hit)
    }
    private func messageHits(_ query: String, limit: Int, now: Date) throws -> [Scored] {
        let best = try db.all("""
            SELECT m.text, m.id, c.id, c.title, m.date, f.score * (1.0 + 1.0 / (1.0 + max(0.0, ? - m.date) / \(Self.month))) AS score
            FROM (SELECT rowid AS row, bm25(messages_fts) AS score FROM messages_fts WHERE messages_fts MATCH ? ORDER BY rowid DESC LIMIT \(Self.candidates)) f
            JOIN messages m ON m.n = f.row JOIN conversations c ON c.n = m.conversation ORDER BY score LIMIT ?
            """, now, query, limit) { r in (r.text(0), r.uuid(1), r.uuid(2), r.text(3), r.date(4), r.double(5)) }
        let top = best.first?.5 ?? 0, extracts = try Self.extracts(best.map(\.0), query)
        return best.enumerated().compactMap { index, found in
            found.1.map { Scored(hit: SearchHit(kind: .message, id: $0, conversation: found.2, title: found.3, snippet: extracts[index], date: found.4), score: Self.relative(found.5, top)) }
        }
    }
    /// The extract of each text. Asking the big index would repeat the whole query for every result, so
    /// the winners go through a tiny index of their own, with the same rules for words.
    private static func extracts(_ texts: [String], _ query: String) throws -> [String] {
        var result = texts.map { String($0.prefix(80)) }
        guard !texts.isEmpty else { return result }
        let small = try Connection(path: ":memory:")
        try small.execute("CREATE VIRTUAL TABLE t USING fts5(text, tokenize='\(WorkspaceSchema.tokenizer)'); BEGIN")
        for (index, text) in texts.enumerated() { try small.run("INSERT INTO t(rowid, text) VALUES (?, ?)", index, text.utf8.count > 100_000 ? String(text.prefix(100_000)) : text) }
        try small.each("SELECT rowid, snippet(t, 0, '«', '»', '…', 14) FROM t WHERE t MATCH ?", [query]) { result[$0.int(0)] = $0.text(1) }
        return result
    }
    /// `select` gives the title, the date and the conversation to open.
    private func hits(_ query: String, _ kind: SearchHit.Kind, table: String, select: String, weights: String, boost: Double, limit: Int, now: Date) throws -> [Scored] {
        let best = try db.all("""
            SELECT x.n, x.id, \(select), bm25(\(table)_fts, \(weights)) AS score FROM \(table)_fts JOIN \(table) x ON x.n = \(table)_fts.rowid
            WHERE \(table)_fts MATCH ? ORDER BY score LIMIT ?
            """, query, limit) { r in (r.int(0), r.uuid(1), r.text(2), r.date(3), r.uuid(4), r.double(5)) }
        let top = best.first?.5 ?? 0
        return try best.compactMap { row, id, title, date, conversation, score in
            guard let id else { return nil }
            let recency = 0.75 + 0.25 / (1 + max(0, now.timeIntervalSince(date)) / Self.month)
            let extract = try snippet(table, query, row)
            return Scored(hit: SearchHit(kind: kind, id: id, conversation: conversation, title: title, snippet: extract, date: date), score: Self.relative(score, top) * recency * boost)
        }
    }
    /// bm25 is lower for better matches and its scale depends on each table; this one goes from 0 to 1.
    private static func relative(_ score: Double, _ best: Double) -> Double { best < 0 ? score / best : 1 }

    private func snippet(_ table: String, _ query: String, _ row: Int) throws -> String {
        try db.first("SELECT snippet(\(table)_fts, -1, '«', '»', '…', 14) FROM \(table)_fts WHERE \(table)_fts MATCH ? AND rowid = ?", query, row) { $0.text(0) } ?? ""
    }

    /// Plain text search over titles and recent messages, for what the word index does not cover.
    private func literal(_ text: String, limit: Int) throws -> [SearchHit] {
        let needle = String(text.prefix(100))
        guard !needle.isEmpty else { return [] }
        let titles = try db.all("SELECT id, title, updated FROM conversations WHERE instr(title, ?) ORDER BY updated DESC LIMIT ?", needle, limit) { r in
            r.uuid(0).map { SearchHit(kind: .conversation, id: $0, conversation: $0, title: r.text(1), snippet: Self.extract(r.text(1), needle), date: r.date(2)) }
        }
        let messages = try db.all("""
            SELECT m.id, c.id, c.title, m.text, m.date FROM messages m JOIN conversations c ON c.n = m.conversation
            WHERE m.n > (SELECT max(n) FROM messages) - 20000 AND instr(m.text, ?) ORDER BY m.n DESC LIMIT ?
            """, needle, limit) { r in
            r.uuid(0).map { SearchHit(kind: .message, id: $0, conversation: r.uuid(1), title: r.text(2), snippet: Self.extract(r.text(3), needle), date: r.date(4)) }
        }
        return Array((titles + messages).compactMap { $0 }.prefix(limit))
    }
    private static func extract(_ text: String, _ needle: String) -> String {
        guard let match = text.range(of: needle) else { return String(text.prefix(80)) }
        let start = text.index(match.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 40, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + text[start..<match.lowerBound] + "«" + text[match] + "»" + text[match.upperBound..<end] + (end < text.endIndex ? "…" : "")
    }

    /// Relevance first, helped by how recent the memory is and by belonging to the project.
    func memories(matching query: String, project: UUID?, limit: Int, now: Date) throws -> [Memory] {
        try db.all(Self.memory + """
             JOIN memories_fts ON m.n = memories_fts.rowid WHERE memories_fts MATCH ? AND (m.project IS NULL OR m.project = ?)
            ORDER BY bm25(memories_fts) * (1.0 + 0.5 / (1.0 + max(0.0, ? - m.updated) / \(Self.month))) * (CASE WHEN m.project IS NULL THEN 1.0 ELSE 1.2 END), m.updated DESC LIMIT ?
            """, query, project, now, max(0, limit), read: Self.readMemory).compactMap { $0 }
    }
}
