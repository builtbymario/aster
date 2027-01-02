import AsterKit

/// What comes after the command: options are taken out by name and the rest stays in order.
struct Arguments {
    private var rest: [String]
    init(_ words: [String]) { rest = words }

    mutating func next() -> String? { rest.isEmpty ? nil : rest.removeFirst() }

    mutating func flag(_ name: String) -> Bool {
        guard let index = rest.firstIndex(of: name) else { return false }
        rest.remove(at: index)
        return true
    }
    /// The word after `name`, or what follows `name=`.
    mutating func option(_ name: String) throws -> String? {
        if let index = rest.firstIndex(where: { $0.hasPrefix(name + "=") }) { return String(rest.remove(at: index).dropFirst(name.count + 1)) }
        guard let index = rest.firstIndex(of: name) else { return nil }
        guard index + 1 < rest.count else { throw AsterError(.invalidInput, LF("Falta el valor de %@.", name)) }
        defer { rest.removeSubrange(index...(index + 1)) }
        return rest[index + 1]
    }
    /// Everything left, as one text. An option nobody took is a mistake worth saying.
    mutating func text() throws -> String {
        if let unknown = rest.first(where: { $0.hasPrefix("--") }) { throw AsterError(.invalidInput, LF("No existe la opción %@.", unknown)) }
        defer { rest = [] }
        return rest.joined(separator: " ")
    }
}
