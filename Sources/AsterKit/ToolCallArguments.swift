import Foundation

// Models sometimes write arguments that are not a JSON object. Adapters keep that text as a string
// instead of failing the whole answer: the check against the tool's schema refuses it and the model
// can correct itself.
extension ToolCall {
    /// Reads streamed arguments. Empty text is an empty object; an object written inside a string is
    /// unwrapped; anything else stays as `.string` with the original text.
    public static func arguments(from text: String) -> JSONValue {
        if text.utf8.allSatisfy({ $0 == 0x20 || ($0 >= 0x09 && $0 <= 0x0D) }) { return .object([:]) }
        switch try? JSONValue(parsing: text) {
        case .object(let object)?: return .object(object)
        case .null?: return .object([:])
        case .string(let inner)?: if case .object(let object)? = try? JSONValue(parsing: inner) { return .object(object) }
        default: break
        }
        return .string(text)
    }
}
