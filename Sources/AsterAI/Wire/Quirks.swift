import AsterKit

/// The API a connection speaks, with what is particular about this vendor's version of it.
public enum WireStyle: Sendable, Hashable {
    case anthropic(AnthropicQuirks = .init())
    case responses(ResponsesQuirks = .init())
    case chat(ChatQuirks = .init())
    /// Gemini Interactions.
    case gemini
    /// Aster Hub: picks one of the others for each model.
    case hub
    /// Built by whoever registered the preset: plans, agents, on-device models.
    case custom
}

/// How ids of tool calls must look.
public enum CallIDStyle: Sendable, Hashable {
    /// Letters, digits, `_` and `-`, up to 64 characters.
    case standard
    /// Exactly nine letters or digits (Mistral).
    case nineAlphanumerics
}

public struct ChatQuirks: Sendable, Hashable {
    public enum EffortStyle: Sendable, Hashable {
        case unsupported
        /// `reasoning_effort: "low"`.
        case field
        /// `reasoning: {"effort": "low"}`.
        case object
        /// `thinking: {"type": "enabled"}` plus `reasoning_effort`.
        case thinkingAndField
    }
    public enum SchemaStyle: Sendable, Hashable { case jsonSchema, jsonObject, unsupported }
    public enum SearchStyle: Sendable, Hashable {
        case unsupported
        /// OpenRouter's server tool.
        case openRouter
    }
    /// How earlier reasoning goes back, for models that need it inside a tool loop.
    public enum ReasoningReplay: Sendable, Hashable {
        case none
        /// `reasoning_content` on the assistant message.
        case content
        /// `reasoning_details` blocks, unchanged.
        case details
    }
    public var maxTokensField = "max_tokens"
    /// Sent when the caller sets no limit, for vendors that reserve quota for the largest answer.
    public var defaultMaxTokens: Int?
    /// Ask for `stream_options.include_usage`.
    public var streamUsage = true
    /// `image_url` is a plain string instead of an object.
    public var imageURLIsString = false
    public var effort = EffortStyle.field
    public var schema = SchemaStyle.jsonSchema
    public var search = SearchStyle.unsupported
    public var reasoning = ReasoningReplay.none
    public var callIDs = CallIDStyle.standard
    /// Accepts `prompt_cache_key`.
    public var cacheKey = false
    /// Accepts PDF files as `file` parts.
    public var files = false
    /// Accepts Anthropic-style `cache_control` marks on content blocks (OpenRouter, for Claude models).
    public var cacheMarks = false
    /// Header that carries a stable id for the conversation.
    public var sessionHeader: String?
    public init(_ change: (inout ChatQuirks) -> Void = { _ in }) { change(&self) }
}

public struct ResponsesQuirks: Sendable, Hashable {
    public var maxOutputTokens = true
    public var cacheKey = true
    public var search = true
    /// Ask for a readable summary of the reasoning.
    public var reasoningSummary = true
    /// Ask for encrypted reasoning, needed to keep it between turns without storing anything.
    public var encryptedReasoning = true
    /// Accepts files as `input_file`.
    public var files = true
    public var sessionHeader: String?
    public init(_ change: (inout ResponsesQuirks) -> Void = { _ in }) { change(&self) }
}

public struct AnthropicQuirks: Sendable, Hashable {
    /// Anthropic itself, not a compatible server: may use its server tools, effort levels and beta controls.
    public var native = true
    public var files = true
    public init(_ change: (inout AnthropicQuirks) -> Void = { _ in }) { change(&self) }
}
