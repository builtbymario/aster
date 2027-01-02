import Foundation

// Text Aster itself adds to a conversation for the model: the date and memories that went with a
// message, the results a mission hands to its conclusion. It is stored with the message so the same
// request is rebuilt byte for byte later (prompt caches), and it is never shown as the person's words.
// Adapters skip it like any block of another provider; AsterAgent turns it into text.
extension ContentPart {
    public static let noteProvider = "aster"
    public static func note(_ text: String) -> ContentPart { .opaque(provider: noteProvider, ["text": .string(text)]) }
    /// The text of a note made by `note(_:)`.
    public var noteText: String? {
        if case .opaque(Self.noteProvider, let value) = self { return value["text"]?.string }
        return nil
    }
}
extension ChatMessage {
    /// Only for the model: the interface does not draw this message.
    public var isInternal: Bool { !parts.isEmpty && parts.allSatisfy { if case .opaque = $0 { return true }; return false } }
}
