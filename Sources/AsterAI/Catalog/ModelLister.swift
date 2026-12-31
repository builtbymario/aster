import AsterKit
import Foundation

/// Asks a connection for its models and reads the many shapes vendors answer with.
struct ModelLister: Sendable {
    let endpoint: Endpoint
    private var connection: Connection { endpoint.context.connection }
    private static let maximumPages = 25
    init(endpoint: Endpoint) { self.endpoint = endpoint }

    func list(etag: String?) async throws -> ModelList {
        switch endpoint.context.preset.models {
        case .manual, .catalog: return ModelList(records: [], etag: nil)
        case .ollama: return ModelList(records: try await ollama(), etag: nil)
        case .get(let path, let shape): return try await pages(path, shape, etag: etag)
        }
    }

    // MARK: Pages

    private func pages(_ path: String, _ shape: ProviderPreset.ListShape, etag: String?) async throws -> ModelList {
        var records: [ModelRecord] = [], next: String? = Self.first(path, shape), tag: String?, count = 0
        while let page = next, count < Self.maximumPages {
            let (value, response) = try await endpoint.get(page, etag: count == 0 ? etag : nil)
            if response.status == 304 { return ModelList(records: nil, etag: etag) }
            count += 1
            let items = value["data"]?.array ?? value["models"]?.array ?? value["result"]?.array ?? value.array ?? []
            records += items.compactMap { ModelReader.record($0, shape: shape, connection: connection.id) }
            next = Self.next(after: value, path: path, shape)
            tag = response.headers["etag"]
        }
        // An etag speaks for its own page only.
        return ModelList(records: records, etag: count == 1 ? tag : nil)
    }
    private static func add(_ query: String, to path: String) -> String { path + (path.contains("?") ? "&" : "?") + query }
    private static func first(_ path: String, _ shape: ProviderPreset.ListShape) -> String {
        switch shape {
        case .anthropic: add("limit=1000", to: path)
        case .gemini: add("pageSize=1000", to: path)
        default: path
        }
    }
    private static func next(after page: JSONValue, path: String, _ shape: ProviderPreset.ListShape) -> String? {
        func escaped(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text }
        let first = first(path, shape)
        switch shape {
        case .gemini, .fireworks: return page["nextPageToken"]?.string.flatMap { $0.isEmpty ? nil : add("pageToken=" + escaped($0), to: first) }
        case .cohere: return page["next_page_token"]?.string.flatMap { $0.isEmpty ? nil : add("page_token=" + escaped($0), to: first) }
        case .cloudflare:
            guard let number = page.at("result_info", "page")?.int, let total = page.at("result_info", "total_pages")?.int, number < total else { return nil }
            return add("page=\(number + 1)", to: first)
        default:
            guard page["has_more"] == true, let last = page["last_id"]?.string else { return nil }
            return add((shape == .anthropic ? "after_id=" : "after=") + escaped(last), to: first)
        }
    }

    // MARK: Ollama

    private func ollama() async throws -> [ModelRecord] {
        let tags = try await endpoint.get("root:/api/tags").value["models"]?.array ?? []
        return await withTaskGroup(of: (Int, ModelRecord?).self) { group in
            var records = [ModelRecord?](repeating: nil, count: tags.count), waiting = Array(tags.enumerated())[...]
            func add() { if let (index, tag) = waiting.popFirst() { group.addTask { (index, await self.ollama(tag)) } } }
            for _ in 0..<6 { add() }
            for await (index, record) in group { records[index] = record; add() }
            return records.compactMap { $0 }
        }
    }
    private func ollama(_ tag: JSONValue) async -> ModelRecord? {
        guard let name = tag["model"]?.string ?? tag["name"]?.string else { return nil }
        let detail = try? await endpoint.get("root:/api/show", method: "POST", body: ["model": .string(name)]).value
        return ModelReader.ollama(name: name, tag: tag, detail: detail, connection: connection.id)
    }
}

/// Reads one element of a model list. Field names differ by vendor but do not clash, so one reader
/// covers them all and keeps working when a vendor adopts another's names.
enum ModelReader {
    static func record(_ item: JSONValue, shape: ProviderPreset.ListShape, connection: String) -> ModelRecord? {
        let raw = shape == .cohere || shape == .gemini || shape == .fireworks || shape == .cloudflare ? item["name"]?.string : item["id"]?.string ?? item["key"]?.string ?? item["name"]?.string
        guard var id = raw ?? item.string, !id.isEmpty else { return nil }
        if shape == .gemini, id.hasPrefix("models/") { id.removeFirst(7) }
        if shape == .fireworks, item["supportsServerless"] == false { return nil }
        let extra = item["aster"]
        let name = extra?["name"]?.string ?? item["display_name"]?.string ?? item["displayName"]?.string ?? (shape == .fireworks || shape == .cloudflare ? nil : item["name"]?.string)
        var info = ModelInfo(ref: ModelRef(provider: connection, model: id), name: name.flatMap { $0.isEmpty || $0 == id || $0 == "models/" + id ? nil : $0 } ?? ModelNames.readable(id))
        let served = (item["providers"]?.array ?? []).first { $0["status"] == "live" } ?? item["providers"]?[0]
        info.contextWindow = first(item, ["max_input_tokens", "context_length", "context_window", "max_context_length", "contextLength", "inputTokenLimit", "max_model_len"])
            ?? extra?["context"]?.int ?? item.at("meta", "n_ctx_train")?.int ?? served?["context_length"]?.int ?? property("context_window", item)?.number.map { Int($0) }
        info.maxOutput = first(item, ["max_output_tokens", "max_tokens", "outputTokenLimit", "max_completion_tokens"]) ?? extra?["max_output"]?.int ?? item.at("top_provider", "max_completion_tokens")?.int ?? served?["max_completion_tokens"]?.int
        info.released = (item["created"]?.number ?? item["created_at"]?.number).flatMap { $0 > 1_000_000_000 ? Date(timeIntervalSince1970: $0) : nil } ?? item["created_at"]?.string.flatMap(HTTPDate.iso)
        info.pricing = pricing(item, served: served, shape: shape)
        let known = capabilities(item, served: served, shape: shape)
        info.capabilities = known ?? []
        var record = ModelRecord(info, wireEfforts: efforts(item), isChat: isChat(item, id: id, shape: shape), vendor: extra?["vendor"]?.string ?? vendor(id, shape), isDescribed: known != nil, traits: traits(item, shape))
        record.deprecated = item["is_deprecated"] == true || (item["deprecation"].map { !$0.isNull } ?? false) || (item["shutdown_date"].map { !$0.isNull } ?? false)
        return record
    }

    private static func first(_ item: JSONValue, _ keys: [String]) -> Int? { for key in keys { if let value = item[key]?.int, value > 0 { return value } }; return nil }
    private static func property(_ name: String, _ item: JSONValue) -> JSONValue? { item["properties"]?.array?.first { $0["property_id"]?.string == name }?["value"] }
    private static func strings(_ value: JSONValue?) -> Set<String> { Set((value?.array ?? []).compactMap(\.string)) }

    private static func efforts(_ item: JSONValue) -> [String] {
        if let levels = item.at("capabilities", "effort")?.object { return ["low", "medium", "high", "xhigh", "max"].filter { levels[$0]?["supported"] == true } }
        let list = item.at("capabilities", "reasoning_effort") ?? item["reasoning_efforts"] ?? item.at("effort", "supported_levels") ?? item.at("reasoning", "supported_efforts")
        return (list?.array ?? []).compactMap(\.string)
    }
    private static func traits(_ item: JSONValue, _ shape: ProviderPreset.ListShape) -> Set<String> {
        guard shape == .anthropic, let types = item.at("capabilities", "thinking", "types") else { return [] }
        return types.at("adaptive", "supported") == true ? ["adaptive"] : types.at("enabled", "supported") == true ? ["budget"] : []
    }
    private static func vendor(_ id: String, _ shape: ProviderPreset.ListShape) -> String? {
        guard case .priced = shape, let slash = id.firstIndex(of: "/") else { return nil }
        return String(id[..<slash])
    }

    private static func pricing(_ item: JSONValue, served: JSONValue?, shape: ProviderPreset.ListShape) -> ModelPricing? {
        let prices: JSONValue?, scale: Double, names: [[String]]
        switch shape {
        case .xai:
            prices = item; scale = 1 / 10_000
            names = [["prompt_text_token_price"], ["completion_text_token_price"], ["cached_prompt_text_token_price"], []]
        case .priced(let perToken):
            prices = item["pricing"]; scale = perToken ? 1_000_000 : 1
            names = [["prompt", "input"], ["completion", "output"], ["input_cache_read", "cache_read"], ["input_cache_write", "cache_write"]]
        case .huggingFace: prices = served?["pricing"]; scale = 1; names = [["input"], ["output"], [], []]
        case .hub: prices = item.at("aster", "pricing"); scale = 1; names = [["input"], ["output"], ["cached_input"], ["cache_write"]]
        default: return nil
        }
        // Routers write -1 for "depends on where it goes".
        func price(_ keys: [String]) -> Double? { keys.lazy.compactMap { prices?[$0]?.number }.first.flatMap { $0 >= 0 ? ($0 * scale * 1e6).rounded() / 1e6 : nil } }
        guard let input = price(names[0]), let output = price(names[1]) else { return nil }
        return ModelPricing(input: input, output: output, cachedInput: price(names[2]), cacheWrite: price(names[3]))
    }

    /// nil when the list says nothing about what the model can do.
    private static func capabilities(_ item: JSONValue, served: JSONValue?, shape: ProviderPreset.ListShape) -> ModelCapabilities? {
        var result: ModelCapabilities = []
        let own = item["capabilities"]
        func add(_ capability: ModelCapabilities, _ condition: Bool) { if condition { result.insert(capability) } }
        switch shape {
        case .anthropic:
            guard own?.object != nil else { return nil }
            result = [.tools, .webSearch]
            let sees = own?.at("image_input", "supported") == true
            add(.vision, sees); add(.files, own?.at("pdf_input", "supported").map { $0 == true } ?? sees)
            add(.structuredOutput, own?.at("structured_outputs", "supported") == true); add(.reasoning, own?.at("thinking", "supported") == true)
        case .hub:
            guard let names = item.at("aster", "capabilities")?.array else { return nil }
            result = ModelNames.capabilities(names.compactMap(\.string))
        case .mistral:
            guard own?.object != nil else { return nil }
            add(.tools, own?["function_calling"] == true); add(.vision, own?["vision"] == true); add(.reasoning, own?["reasoning"] == true); add(.audio, own?["audio"] == true)
            result.insert(.structuredOutput)
        case .priced:
            let inputs = strings(item.at("architecture", "input_modalities") ?? item.at("modalities", "input"))
            let features = strings(item["supported_parameters"]).union(strings(item["tags"]))
            guard !inputs.isEmpty || !features.isEmpty else { return nil }
            add(.vision, inputs.contains("image") || features.contains("vision")); add(.files, inputs.contains("file")); add(.audio, inputs.contains("audio"))
            add(.tools, features.contains("tools") || features.contains("tool-use")); add(.reasoning, features.contains("reasoning"))
            add(.structuredOutput, features.contains("structured_outputs") || features.contains("response_format"))
        case .huggingFace:
            guard let served else { return nil }
            add(.vision, strings(item.at("architecture", "input_modalities")).contains("image")); add(.tools, served["supports_tools"] == true)
            add(.structuredOutput, served["supports_structured_output"] == true); add(.reasoning, item["reasoning"].map { !$0.isNull && $0 != false } ?? false)
        case .cohere:
            let features = strings(item["features"])
            guard !features.isEmpty else { return nil }
            add(.tools, features.contains("tools")); add(.vision, features.contains("vision")); add(.reasoning, features.contains("reasoning")); add(.structuredOutput, features.contains("json_schema"))
        case .fireworks:
            guard item["supportsTools"] != nil || item["supportsImageInput"] != nil else { return nil }
            add(.tools, item["supportsTools"] == true); add(.vision, item["supportsImageInput"] == true); result.insert(.structuredOutput)
        case .lmStudio:
            guard own?.object != nil else { return nil }
            add(.tools, own?["trained_for_tool_use"] == true); add(.vision, own?["vision"] == true)
            add(.reasoning, own?["reasoning"].map { !$0.isNull && $0 != false } ?? false); result.insert(.structuredOutput)
        case .cloudflare:
            guard item["properties"] != nil else { return nil }
            add(.tools, property("function_calling", item).map { $0 == true || $0 == "true" } ?? false)
            add(.vision, property("vision", item).map { $0 == true || $0 == "true" } ?? false)
        case .gemini, .xai, .openAI: return nil
        }
        return result
    }

    private static func isChat(_ item: JSONValue, id: String, shape: ProviderPreset.ListShape) -> Bool {
        switch shape {
        case .cohere: return strings(item["endpoints"]).contains("chat")
        case .lmStudio: return item["type"].map { $0 == "llm" || $0 == "vlm" } ?? true
        case .mistral where item.at("capabilities", "completion_chat") != nil: return item.at("capabilities", "completion_chat") == true
        case .cloudflare: return item.at("task", "name") == "Text Generation"
        case .gemini: if let methods = item["supportedGenerationMethods"]?.array, !methods.contains(where: { $0 == "generateContent" || $0 == "createInteraction" }) { return false }
        case .hub: return true
        default: break
        }
        if let type = item["type"]?.string, ["embedding", "image", "rerank", "moderation", "audio", "video"].contains(type) { return false }
        let outputs = strings(item.at("architecture", "output_modalities") ?? item.at("modalities", "output"))
        if !outputs.isEmpty, !outputs.contains("text") { return false }
        return ModelNames.looksLikeChat(id)
    }

    static func ollama(name: String, tag: JSONValue, detail: JSONValue?, connection: String) -> ModelRecord {
        let listed = strings(detail?["capabilities"])
        var info = ModelInfo(ref: ModelRef(provider: connection, model: name), name: name)
        info.contextWindow = detail?["model_info"]?.object?.first { $0.key.hasSuffix(".context_length") }?.value.int
        if listed.contains("tools") { info.capabilities.insert(.tools) }
        if listed.contains("vision") { info.capabilities.insert(.vision) }
        if listed.contains("thinking") { info.capabilities.insert(.reasoning) }
        if listed.contains("audio") { info.capabilities.insert(.audio) }
        if !listed.isEmpty { info.capabilities.insert(.structuredOutput) }
        let isRemote = tag["remote_host"]?.string?.isEmpty == false || tag["remote_model"]?.string?.isEmpty == false || name.hasSuffix("-cloud") || name.hasSuffix(":cloud")
        return ModelRecord(info, wireEfforts: listed.contains("thinking") ? ["low", "medium", "high"] : [], isChat: listed.isEmpty ? ModelNames.looksLikeChat(name) : listed.contains("completion"),
                           isDescribed: !listed.isEmpty, traits: isRemote ? ["remote"] : [])
    }
}

enum ModelNames {
    private static let otherUses: Set<String> = ["embed", "embedding", "embeddings", "whisper", "tts", "image", "images", "dall", "sora", "moderation", "transcribe", "transcription", "realtime", "speech", "rerank", "reranker",
                                                 "ocr", "guard", "video", "live", "veo", "imagen", "lyria", "robotics", "babbage", "davinci", "audio", "bge", "genie", "flux", "stable", "diffusion", "aqa", "bert", "clip", "omni", "banana", "voxtral", "orpheus"]
    static func looksLikeChat(_ id: String) -> Bool {
        let words = id.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return !words.contains { otherUses.contains($0) || $0.hasPrefix("embed") }
    }
    /// "claude-opus-5-6" → "Claude Opus 5.6"; keeps the last part of a path.
    static func readable(_ id: String) -> String {
        let last = id.split(separator: "/").last.map(String.init) ?? id
        var words: [String] = []
        for word in last.split(separator: "-") {
            let isNumber = word.allSatisfy(\.isNumber) && word.count <= 2
            if isNumber, let previous = words.last, previous.last?.isNumber == true, previous.allSatisfy({ $0.isNumber || $0 == "." }) { words[words.count - 1] = previous + "." + word }
            else { words.append(word == "gpt" || word == "glm" ? word.uppercased() : word.prefix(1).uppercased() + word.dropFirst()) }
        }
        return words.joined(separator: " ")
    }
    static func capabilities(_ names: [String]) -> ModelCapabilities {
        let table: [String: ModelCapabilities] = ["tools": .tools, "vision": .vision, "reasoning": .reasoning, "web_search": .webSearch, "structured_output": .structuredOutput, "files": .files, "audio": .audio]
        return names.reduce(into: []) { if let one = table[$1] { $0.insert(one) } }
    }
}
