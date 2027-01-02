import AsterKit

/// A rough count without a tokenizer: about 3.6 UTF-8 bytes per token in prose and code. The run
/// corrects it with the real count each provider reports.
enum Tokens {
    static func estimate(_ text: String) -> Int { (text.utf8.count * 10 + 35) / 36 }
    static func estimate(_ value: JSONValue) -> Int {
        switch value {
        case .string(let text): estimate(text) + 1
        case .array(let items): items.reduce(1) { $0 + estimate($1) }
        case .object(let object): object.reduce(1) { $0 + estimate($1.key) + estimate($1.value) + 1 }
        default: 1
        }
    }
    static func estimate(_ blob: Blob) -> Int {
        if blob.mimeType.hasPrefix("image/") { return 1_600 }
        return blob.mimeType == "application/pdf" ? max(500, blob.data.count / 12) : min(blob.data.count, Attachments.limit) * 10 / 36
    }
    static func estimate(_ part: ContentPart) -> Int {
        switch part {
        case .text(let text): estimate(text)
        case .reasoning, .citation: 0
        case .image(let blob), .file(let blob): estimate(blob)
        case .toolCall(let call): estimate(call.name) + estimate(call.arguments) + 12
        case .toolResult(let result): estimate(result.output) + result.images.reduce(12) { $0 + estimate($1) }
        case .opaque(_, let value): estimate(value)
        }
    }
    static func estimate(_ message: ChatMessage) -> Int { message.parts.reduce(5) { $0 + estimate($1) } }
    static func estimate(_ messages: [ChatMessage]) -> Int { messages.reduce(0) { $0 + estimate($1) } }
    static func estimate(_ tools: [ToolSpec]) -> Int { tools.reduce(0) { $0 + estimate($1.name) + estimate($1.description) + estimate($1.parameters) + 10 } }
}
