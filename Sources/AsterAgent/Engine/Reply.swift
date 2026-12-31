import AsterKit
import Foundation

/// The assistant message being written. Text grows in one buffer, so ten thousand deltas cost ten thousand appends.
struct Reply {
    let id: UUID
    let model: ModelRef
    private(set) var parts: [ContentPart] = []
    private var buffer = ""
    private var isReasoning = false
    private(set) var hasText = false
    /// Bytes written since the last time it was saved.
    private(set) var unsaved = 0

    init(id: UUID = UUID(), model: ModelRef) { self.id = id; self.model = model }

    mutating func append(text: String) { write(text, reasoning: false); hasText = hasText || !text.isEmpty }
    mutating func append(reasoning: String) { write(reasoning, reasoning: true) }
    mutating func append(_ part: ContentPart) { closeBuffer(); parts.append(part) }
    private mutating func write(_ text: String, reasoning: Bool) {
        if reasoning != isReasoning { closeBuffer(); isReasoning = reasoning }
        buffer += text
        unsaved += text.utf8.count
    }
    private mutating func closeBuffer() {
        if !buffer.isEmpty { parts.append(isReasoning ? .reasoning(buffer) : .text(buffer)) }
        buffer = ""
    }
    var calls: [ToolCall] { parts.compactMap { if case .toolCall(let call) = $0 { return call }; return nil } }
    /// Ends a stretch of writing: the parts written so far are final.
    mutating func close() { closeBuffer() }
    mutating func markSaved() { unsaved = 0 }

    /// Only what can be replayed after a cut: half a signed block or a call that never ran cannot.
    var readable: [ContentPart] {
        var copy = self
        copy.closeBuffer()
        return copy.parts.filter { part in
            switch part {
            case .text, .reasoning, .citation: true
            default: false
            }
        }
    }
    mutating func keepReadable() { parts = readable; buffer = "" }
}
