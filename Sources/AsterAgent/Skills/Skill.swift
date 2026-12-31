import AsterKit
import Foundation

/// Instructions for one kind of work, in the common SKILL.md format: a header with a name and when to use it, then the text.
public struct Skill: Sendable, Hashable, Identifiable {
    /// What is typed after "/": small letters without accents, digits and hyphens.
    public let name: String
    public let title: String
    /// What it is for and when to use it. The model chooses a skill by this sentence.
    public let summary: String
    public let instructions: String
    /// Paths of its other files with their SHA-256. Empty in the built-in ones.
    public let files: [String: String]
    public let isBuiltIn: Bool
    /// Changes when any of its files does.
    public let fingerprint: String
    public var id: String { name }

    /// Reads a SKILL.md. Keys Aster does not know are ignored: `allowed-tools`, for one, never grants anything here.
    public init(parsing text: String, files: [String: String] = [:], isBuiltIn: Bool = false) throws {
        guard text.utf8.count <= Self.textLimit else { throw AsterError(.invalidInput, L("Las instrucciones de la habilidad son demasiado largas. Pasa los detalles a otros archivos de su carpeta.")) }
        let (header, body) = try FrontMatter.split(text)
        let name = header["name"] ?? "", summary = (header["description"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValid(name) else { throw AsterError(.invalidInput, L("El nombre de la habilidad («name») debe tener solo minúsculas sin acentos, números y guiones, con 64 caracteres como máximo.")) }
        guard (1...1_024).contains(summary.count) else { throw AsterError(.invalidInput, L("Falta la descripción de la habilidad («description»), o pasa de 1024 caracteres. Explica para qué sirve y cuándo usarla.")) }
        guard !body.isEmpty else { throw AsterError(.invalidInput, L("La habilidad no tiene instrucciones debajo de la cabecera.")) }
        self.name = name; self.summary = summary.oneLine; instructions = body; self.files = files; self.isBuiltIn = isBuiltIn
        title = header["title"].map { $0.oneLine.clipped(80) } ?? name.replacingOccurrences(of: "-", with: " ").capitalized
        let parts = [SHA256.hex(text.utf8)] + files.sorted { $0.key < $1.key }.flatMap { [SHA256.hex($0.key.utf8), $0.value] }
        fingerprint = SHA256.hex(parts.joined(separator: "\n").utf8)
    }
    static let textLimit = 100_000

    static func isValid(_ name: String) -> Bool {
        (1...64).contains(name.utf8.count) && !name.hasPrefix("-") && !name.hasSuffix("-") && name.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
}

/// The part of YAML that skill headers use: one key per line, quotes, and texts of several lines.
enum FrontMatter {
    static func split(_ text: String) throws -> (header: [String: String], body: String) {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0] = lines[0].dropFirst() }
        guard isFence(lines.first), let end = lines.dropFirst().firstIndex(where: { isFence($0) }) else {
            throw AsterError(.invalidInput, L("SKILL.md debe empezar con una cabecera entre dos líneas «---» que tenga «name» y «description»."))
        }
        return (header(lines[1..<end]), lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
    private static func isFence(_ line: Substring?) -> Bool { line.map { $0.hasPrefix("---") && $0.dropFirst(3).allSatisfy(\.isWhitespace) } ?? false }

    private static func header(_ lines: ArraySlice<Substring>) -> [String: String] {
        var result: [String: String] = [:], index = lines.startIndex
        while index < lines.endIndex {
            let line = lines[index]; index += 1
            guard let first = line.first, !first.isWhitespace, first != "#", let colon = line.firstIndex(of: ":") else { continue }
            var more: [String] = []
            while index < lines.endIndex, lines[index].first?.isWhitespace ?? true { more.append(lines[index].trimmingCharacters(in: .whitespaces)); index += 1 }
            let start = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            result[line[..<colon].trimmingCharacters(in: .whitespaces)] = value(start, more)
        }
        return result
    }
    private static func value(_ start: String, _ more: [String]) -> String {
        if start.hasPrefix("|") { return more.joined(separator: "\n") }
        if start.hasPrefix(">") { return more.map { $0.isEmpty ? "\n" : $0 }.joined(separator: " ") }
        let text = ([start] + more).filter { !$0.isEmpty }.joined(separator: " ")
        if text.count > 1, text.hasPrefix("'"), text.hasSuffix("'") { return text.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") }
        // A quoted text of YAML and of JSON are the same thing for every escape people write here.
        if text.hasPrefix("\""), let quoted = try? JSONValue(parsing: text).string { return quoted }
        return text.range(of: " #").map { String(text[..<$0.lowerBound]).trimmingCharacters(in: .whitespaces) } ?? text
    }
}
