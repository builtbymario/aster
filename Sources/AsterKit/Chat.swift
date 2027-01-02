import Foundation

// The provider-neutral conversation. Every adapter in AsterAI translates to and from these types.

public enum Role: String, Sendable, Codable, Hashable { case user, assistant, tool }

public struct Blob: Sendable, Codable, Hashable {
    public var name: String
    public var mimeType: String
    public var data: Data
    public init(name: String, mimeType: String, data: Data) { self.name = name; self.mimeType = mimeType; self.data = data }

    private static let textTypes: Set<String> = ["application/json", "application/xml", "application/yaml", "application/x-yaml", "application/toml", "application/javascript",
                                                 "application/x-sh", "application/sql", "application/x-ndjson", "application/rtf", "image/svg+xml"]
    /// What a text file says. nil for pictures, PDFs and every other format. What is sent as text and
    /// what is searched for personal data is decided here, so that nothing is one and not the other.
    public var text: String? {
        let type = mimeType.lowercased(), isUnknown = type.isEmpty || type == "application/octet-stream"
        guard type.hasPrefix("text/") || Self.textTypes.contains(type) || isUnknown else { return nil }
        if isUnknown, data.contains(0) { return nil }
        return String(data: data, encoding: .utf8) ?? (isUnknown ? nil : String(data: data, encoding: .isoLatin1))
    }
}

public struct ToolCall: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var arguments: JSONValue
    public init(id: String, name: String, arguments: JSONValue) { self.id = id; self.name = name; self.arguments = arguments }
}

public struct ToolResult: Sendable, Codable, Hashable {
    public var callID: String
    public var name: String
    public var output: String
    public var images: [Blob]
    public var isError: Bool
    public init(callID: String, name: String, output: String, images: [Blob] = [], isError: Bool = false) {
        self.callID = callID; self.name = name; self.output = output; self.images = images; self.isError = isError
    }
}

public struct Citation: Sendable, Codable, Hashable {
    public var title: String
    public var url: String
    public init(title: String, url: String) { self.title = title; self.url = url }
}

public enum ContentPart: Sendable, Codable, Hashable {
    case text(String)
    case image(Blob)
    case file(Blob)
    /// A readable summary of the model's reasoning, when the provider gives one.
    case reasoning(String)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    case citation(Citation)
    /// A provider's own block (signed thinking, encrypted reasoning, server tool results) that must
    /// be sent back unchanged to the same provider and is skipped for any other.
    case opaque(provider: String, JSONValue)
}

public struct ChatMessage: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var role: Role
    public var parts: [ContentPart]
    public var date: Date
    /// The model that wrote an assistant message.
    public var model: ModelRef?
    public init(id: UUID = UUID(), role: Role, parts: [ContentPart], date: Date = Date(), model: ModelRef? = nil) {
        self.id = id; self.role = role; self.parts = parts; self.date = date; self.model = model
    }
    public init(id: UUID = UUID(), role: Role, text: String, date: Date = Date(), model: ModelRef? = nil) {
        self.init(id: id, role: role, parts: [.text(text)], date: date, model: model)
    }
    public var text: String { parts.compactMap { if case .text(let t) = $0 { return t }; return nil }.joined() }
    public var toolCalls: [ToolCall] { parts.compactMap { if case .toolCall(let c) = $0 { return c }; return nil } }
    public var toolResults: [ToolResult] { parts.compactMap { if case .toolResult(let r) = $0 { return r }; return nil } }
}

/// How hard the model should think. Adapters map it to the nearest level each model accepts.
public enum Effort: String, Sendable, Codable, Hashable, CaseIterable { case minimal, low, medium, high, max }

public struct ModelRequest: Sendable {
    public var model: String
    public var instructions: String
    public var messages: [ChatMessage]
    public var tools: [ToolSpec]
    public var effort: Effort?
    public var maxOutputTokens: Int?
    /// Use the provider's own web search when it has one.
    public var webSearch: Bool
    /// JSON schema the answer must follow, when the caller wants data rather than prose.
    public var responseSchema: JSONValue?
    /// Groups requests that share a long prefix, for providers with keyed prompt caches.
    public var cacheKey: String?
    public init(model: String, instructions: String = "", messages: [ChatMessage], tools: [ToolSpec] = [], effort: Effort? = nil,
                maxOutputTokens: Int? = nil, webSearch: Bool = false, responseSchema: JSONValue? = nil, cacheKey: String? = nil) {
        self.model = model; self.instructions = instructions; self.messages = messages; self.tools = tools; self.effort = effort
        self.maxOutputTokens = maxOutputTokens; self.webSearch = webSearch; self.responseSchema = responseSchema; self.cacheKey = cacheKey
    }
}

public enum FinishReason: String, Sendable, Codable, Hashable { case stop, toolCalls, length, refusal, cancelled, other }

public enum ModelEvent: Sendable, Hashable {
    /// Text for the user, in order.
    case text(String)
    case reasoning(String)
    /// The model has begun to write a call; arguments are still streaming.
    case toolCallStarted(id: String, name: String)
    case toolCallDelta(id: String, json: String)
    /// A complete, parsed call.
    case toolCall(ToolCall)
    case citation(Citation)
    /// What the provider is doing on its side ("Searching the web").
    case activity(String)
    /// The model read content from outside (server-side web search): the conversation is now exposed.
    case external
    case opaque(provider: String, JSONValue)
    /// The usage of this response so far: a later event completes or replaces an earlier one, it is never added to it.
    case usage(TokenUsage)
    case quota(QuotaSnapshot)
    /// Always the last event of a successful stream.
    case finished(FinishReason)
}
