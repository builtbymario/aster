import Foundation

// Models sometimes write arguments that are not a JSON object. Adapters keep that text as a string
// instead of failing the whole answer, and whoever runs the tool answers with `argumentsProblem` so
// the model can correct itself.
extension ToolCall {
    /// What to tell the model when its arguments cannot be used; nil when they are an object.
    public var argumentsProblem: String? {
        if case .object = arguments { return nil }
        return "The arguments of \(name) were not a valid JSON object, so the tool did not run. Call it again with a complete JSON object that follows its schema."
    }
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
