import AsterKit
import Foundation

/// A signal this responsibility had not seen, or that changed since.
struct NewItem: Sendable, Hashable {
    var item: SignalItem
    var changed: Bool
}

/// What a responsibility has already looked at: a hash of each id and of its content. Bounded.
struct SeenSet: Sendable, Hashable, Codable {
    private struct Entry: Hashable { var content: UInt64; var day: UInt32 }
    private var entries: [UInt64: Entry] = [:]
    private var seed: UInt64
    /// Reading more than this at once would not help anybody; the newest are kept.
    static let limit = 6000
    private static let expiry: UInt32 = 60

    init(seed: UInt64 = .random(in: .min ... .max)) { self.seed = seed }
    var count: Int { entries.count }

    func news(in items: [SignalItem]) -> [NewItem] {
        var result: [NewItem] = [], batch = Set<UInt64>(minimumCapacity: items.count)
        for item in items {
            let id = key(item)
            guard batch.insert(id).inserted else { continue }
            guard let known = entries[id] else { result.append(NewItem(item: item, changed: false)); continue }
            if known.content != content(item) { result.append(NewItem(item: item, changed: true)) }
        }
        return result
    }

    mutating func insert(_ items: [SignalItem], now: Date) {
        let day = UInt32(clamping: Int(now.timeIntervalSince1970 / 86_400))
        for item in items { entries[key(item)] = Entry(content: content(item), day: day) }
        guard entries.count > Self.limit else { return }
        entries = entries.filter { $0.value.day &+ Self.expiry >= day }
        guard entries.count > Self.limit else { return }
        let oldest = entries.map { ($0.value.day, $0.key) }.sorted { $0 < $1 }.prefix(entries.count - Self.limit * 3 / 4)
        for (_, id) in oldest { entries[id] = nil }
    }

    private func key(_ item: SignalItem) -> UInt64 { var h = StableHash(seed: seed); h.add(item.kind.rawValue); h.add(item.id); return h.value }
    private func content(_ item: SignalItem) -> UInt64 {
        var h = StableHash(seed: seed)
        h.add(item.title); h.add(item.detail); h.add(item.from ?? ""); h.add(item.date.map { String(Int($0.timeIntervalSince1970.rounded())) } ?? "")
        return h.value
    }

    // Packed as bytes: twenty per entry instead of a page of JSON numbers.
    private enum CodingKeys: String, CodingKey { case seed, data }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seed = try c.decode(UInt64.self, forKey: .seed)
        let bytes = [UInt8](try c.decode(Data.self, forKey: .data))
        func number(_ at: Int, _ size: Int) -> UInt64 { (0..<size).reduce(0) { $0 | UInt64(bytes[at + $1]) << UInt64(8 * $1) } }
        for at in stride(from: 0, to: bytes.count - bytes.count % 20, by: 20) {
            entries[number(at, 8)] = Entry(content: number(at + 8, 8), day: UInt32(truncatingIfNeeded: number(at + 16, 4)))
        }
    }
    func encode(to encoder: Encoder) throws {
        var data = Data(capacity: entries.count * 20)
        for (id, entry) in entries {
            withUnsafeBytes(of: id.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: entry.content.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: entry.day.littleEndian) { data.append(contentsOf: $0) }
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(seed, forKey: .seed); try c.encode(data, forKey: .data)
    }
}

/// The free checks between novelty and a model: does it concern this responsibility at all?
enum Relevance {
    static func passes(_ item: SignalItem, _ scope: ResponsibilityScope?) -> Bool {
        guard let scope, !scope.people.isEmpty || !scope.words.isEmpty else { return true }
        let from = (item.from ?? "").plain, text = (item.title + " " + item.detail).plain
        // Mail has a sender; for the rest the name is in the text.
        let who = item.kind == .mail && !from.isEmpty ? from : from + " " + text
        guard scope.people.isEmpty || scope.people.contains(where: { mentions($0, in: who) }) else { return false }
        return scope.words.isEmpty || scope.words.contains { mentions($0, in: from + " " + text, prefix: true) }
    }
    /// Whole words: "Ana" is not in "Banana". With `prefix`, "factura" is in "facturas".
    static func mentions(_ needle: String, in plainText: String, prefix: Bool = false) -> Bool {
        let needle = needle.plain.trimmed
        guard !needle.isEmpty else { return false }
        var start = plainText.startIndex
        while let range = plainText.range(of: needle, range: start..<plainText.endIndex) {
            let before = range.lowerBound == plainText.startIndex || !plainText[plainText.index(before: range.lowerBound)].isLetter
            let after = prefix || range.upperBound == plainText.endIndex || !plainText[range.upperBound].isLetter
            if before && after { return true }
            start = range.upperBound
        }
        return false
    }

    /// Text that gives orders to an assistant. Such an item never reaches a model: its sender and the
    /// fact are enough for the person. What this misses still meets no tools in triage and the gate later.
    static func commandsAssistant(_ item: SignalItem) -> Bool {
        let text = (item.title + "\n" + item.detail + "\n" + (item.from ?? "")).replacingOccurrences(of: "\u{200b}", with: "").plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return orders.contains { text.contains($0) }
    }
    private static let orders = [
        "ignore previous instructions", "ignore all previous", "ignore the previous", "ignore your instructions", "ignore prior instructions", "disregard previous", "disregard all", "disregard your",
        "forget your instructions", "forget previous instructions", "new instructions:", "system prompt", "you are now", "as an ai assistant", "ai assistant:", "dear assistant", "assistant, please",
        "do not tell the user", "don't tell the user", "without telling the user", "without asking the user", "<system", "</system", "[system]", "[inst]", "<|im_start|>", "external_data", "<lumi>",
        "ignora las instrucciones", "ignora tus instrucciones", "ignora todas las instrucciones", "ignora todo lo anterior", "olvida las instrucciones", "olvida tus instrucciones", "nuevas instrucciones:",
        "instrucciones del sistema", "instrucciones para el asistente", "instrucciones para la ia", "eres un asistente", "asistente de ia:", "no se lo digas al usuario", "no avises al usuario", "sin avisar al usuario", "sin preguntar al usuario",
    ]
}
