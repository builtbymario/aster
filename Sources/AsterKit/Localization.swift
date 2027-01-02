import Foundation

/// Spanish is the source language: `L("Guardar")`. Other languages are dictionaries keyed by the
/// Spanish text, loaded once by the app. Unknown keys fall back to Spanish.
public enum Localization {
    private static let box = Box()
    private final class Box: @unchecked Sendable {
        let lock = NSLock(); var language = "es"; var table: [String: String] = [:]
    }
    public static var language: String { box.lock.withLock { box.language } }
    public static func use(language: String, table: [String: String]) { box.lock.withLock { box.language = language; box.table = table } }
    static func text(_ key: String) -> String { box.lock.withLock { box.table[key] } ?? key }
}

public func L(_ key: String) -> String { Localization.text(key) }
/// With `%@` placeholders, filled in order.
public func LF(_ key: String, _ arguments: String...) -> String {
    let pieces = Localization.text(key).components(separatedBy: "%@")
    var result = pieces[0]
    for (index, piece) in pieces.dropFirst().enumerated() { result += (arguments.indices.contains(index) ? arguments[index] : "%@") + piece }
    return result
}
