import Foundation
import Testing
@testable import AsterApp

/// Reads the sources next to the tests: a text without translation is caught before a person sees it.
@Suite struct LocalizationTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Every `L("…")` and `LF("…")` of a folder, with the file where it is.
    private static func keys(in folder: String) throws -> [String: String] {
        let pattern = try NSRegularExpression(pattern: #"\bLF?\(\s*"((?:[^"\\]|\\.)*)""#)
        var keys: [String: String] = [:]
        let files = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift", !file.path.contains("/Preview/") else { continue }
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let range = Range(match.range(at: 1), in: source) else { continue }
                let literal = String(source[range])
                // The few escapes that Swift and JSON share.
                if let key = try? JSONDecoder().decode(String.self, from: Data("\"\(literal)\"".utf8)) { keys[key] = file.lastPathComponent } else { keys[literal] = file.lastPathComponent }
            }
        }
        return keys
    }
    private static func table() throws -> [String: String] {
        try Languages.files.reduce(into: [:]) { table, suffix in
            let file = root.appending(path: "Sources/AsterApp/Resources/en\(suffix).json")
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            table.merge(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) { first, _ in first }
        }
    }

    @Test func everyTextOfTheInterfaceIsTranslated() throws {
        let table = try Self.table(), keys = try Self.keys(in: "Sources/AsterApp")
        #expect(keys.count > 200)
        let missing = keys.filter { table[$0.key] == nil }.map { "\($0.value): \($0.key)" }.sorted()
        #expect(missing.isEmpty, "\(missing.joined(separator: "\n"))")
    }
    @Test func translationsKeepTheirPlaceholders() throws {
        func holes(_ text: String) -> Int { text.components(separatedBy: "%@").count }
        for (key, value) in try Self.table() { #expect(holes(key) == holes(value) && !value.isEmpty, "\(key)") }
    }
}
