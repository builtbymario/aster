import Foundation

/// Something another app hands to Aster: selected text, or files.
public struct TextIntake: Sendable, Hashable {
    public var text: String
    public var files: [URL]
    public static let longest = 200_000
    public static let mostFiles = 20

    /// nil when there is nothing to use.
    public init?(text: String?, files: [URL] = []) {
        self.text = Self.clean(text ?? "", limit: Self.longest)
        self.files = Array(files.filter(\.isFileURL).prefix(Self.mostFiles))
        // A copied file also offers its name as text.
        if !self.files.isEmpty, self.files.map(\.lastPathComponent).joined(separator: "\n") == self.text { self.text = "" }
        guard !self.text.isEmpty || !self.files.isEmpty else { return nil }
    }

    /// Without characters that are invisible or change the direction of the text: they can hide
    /// instructions from the person who reads it before sending.
    static func clean(_ text: String, limit: Int) -> String {
        let kept = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x09, 0x0A: true
            case 0..<0x20, 0x7F..<0xA0: false
            case 0x200B, 0x2060...0x2064, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF, 0xE0000...0xE007F: false
            default: true
            }
        }
        return String(String(String.UnicodeScalarView(kept)).prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
