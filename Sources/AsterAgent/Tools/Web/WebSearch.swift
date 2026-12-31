import AsterKit
import AsterPolicy
import Foundation

public struct WebSearch: Sendable, Hashable {
    public enum Recency: String, Sendable, Codable, CaseIterable { case day, week, month, year }
    public var query: String
    public var count: Int
    public var recency: Recency?
    public var domains: [String]
    public init(query: String, count: Int = 8, recency: Recency? = nil, domains: [String] = []) { self.query = query; self.count = count; self.recency = recency; self.domains = domains }
}

public struct WebSearchResult: Sendable, Codable, Hashable {
    public var title: String
    public var url: String
    public var snippet: String
    public var date: String?
    public init(title: String, url: String, snippet: String, date: String? = nil) { self.title = title; self.url = url; self.snippet = snippet; self.date = date }
}

/// Searches the web for models that have no search of their own.
public protocol WebSearchProvider: Sendable {
    func search(_ search: WebSearch) async throws -> [WebSearchResult]
}

public enum WebSearchService: Sendable, Codable, Hashable {
    case brave, tavily, exa
    /// A SearXNG server of the person or the company; it must have the JSON format enabled.
    case searxng(URL)

    public var name: String { switch self { case .brave: "Brave Search"; case .tavily: "Tavily"; case .exa: "Exa"; case .searxng: "SearXNG" } }
    public var needsKey: Bool { if case .searxng = self { false } else { true } }
}

public struct WebSearchClient: WebSearchProvider {
    private let service: WebSearchService
    private let transport: any HTTPTransport
    private let key: @Sendable () async throws -> String?
    private let now: @Sendable () -> Date
    private let rules: AddressRules

    /// `rules` gives the address guard in force. The person's own SearXNG may be on this network.
    public init(service: WebSearchService, transport: any HTTPTransport, now: @escaping @Sendable () -> Date = { Date() }, rules: @escaping AddressRules = { WebAddressGuard(localHosts: $0) },
                key: @escaping @Sendable () async throws -> String?) {
        self.service = service; self.transport = transport; self.now = now; self.rules = rules; self.key = key
    }

    public func search(_ search: WebSearch) async throws -> [WebSearchResult] {
        let key = try await key() ?? ""
        guard !service.needsKey || !key.isEmpty else { throw AsterError(.notConfigured, LF("Falta la clave de %@. Añádela en Ajustes › Conectores.", service.name)) }
        // The service's own address never redirects; following one would carry the key along.
        var request = try request(search, key: key)
        request.followRedirects = false
        var own: Set<String> = []
        if case .searxng = service, let host = request.url.host { own = [host.lowercased()] }
        if let refusal = await rules(own).refusal(request.url) { throw AsterError(.blockedByPolicy, refusal) }
        let (response, data) = try await transport.send(request, limit: 8 << 20)
        guard response.status == 200 else { throw failure(response.status) }
        guard let body = try? JSONValue(parsing: data) else { throw AsterError(.invalidResponse, LF("%@ ha respondido algo que no entiendo.", service.name)) }
        return results(body).filter { $0.url.hasPrefix("https://") || $0.url.hasPrefix("http://") }
    }
    private func failure(_ status: Int) -> AsterError {
        if case .searxng = service, status == 403 { return AsterError(.notConfigured, L("El servidor SearXNG no permite respuestas JSON. Añade «json» a search.formats en su configuración.")) }
        return switch status {
        case 401, 403: AsterError(.unauthorized, LF("%@ no acepta la clave. Revísala en Ajustes › Conectores.", service.name))
        case 402, 432, 433: AsterError(.quotaExceeded, LF("Has agotado las búsquedas de tu plan de %@.", service.name))
        case 429: AsterError(.rateLimited, LF("%@ pide esperar un momento antes de buscar otra vez.", service.name))
        default: AsterError(.server, LF("%@ ha respondido con el error %@.", service.name, "\(status)"))
        }
    }

    private func request(_ search: WebSearch, key: String) throws -> HTTPRequest {
        let query = String(search.query.prefix(400)), sites = search.domains.map { "site:" + $0 }.joined(separator: " OR "), scoped = sites.isEmpty ? query : "\(query) (\(sites))"
        let days: [WebSearch.Recency: Int] = [.day: 1, .week: 7, .month: 31, .year: 366], domains = JSONValue.array(search.domains.map(JSONValue.string))
        switch service {
        case .brave:
            var items = ["q": scoped, "count": "\(min(20, search.count))", "result_filter": "web", "text_decorations": "false"]
            if let recency = search.recency { items["freshness"] = [.day: "pd", .week: "pw", .month: "pm", .year: "py"][recency] }
            return HTTPRequest("GET", try Self.url("https://api.search.brave.com/res/v1/web/search", items), headers: ["X-Subscription-Token": key, "Accept": "application/json"], idleTimeout: 30)
        case .tavily:
            var body: JSONValue = ["query": .string(query), "max_results": .int(min(20, search.count)), "search_depth": "basic", "include_published_date": true]
            if let recency = search.recency { body = body.setting("time_range", .string(recency.rawValue)) }
            if !search.domains.isEmpty { body = body.setting("include_domains", domains) }
            return try .json("POST", Self.url("https://api.tavily.com/search", [:]), headers: ["Authorization": "Bearer " + key], body)
        case .exa:
            var body: JSONValue = ["query": .string(query), "type": "auto", "numResults": .int(min(20, search.count)), "contents": ["highlights": true]]
            if let recency = search.recency { body = body.setting("startPublishedDate", .string(DateText.day(now().addingTimeInterval(-86_400 * Double(days[recency] ?? 366)), in: .gmt) + "T00:00:00.000Z")) }
            if !search.domains.isEmpty { body = body.setting("includeDomains", domains) }
            return try .json("POST", Self.url("https://api.exa.ai/search", [:]), headers: ["x-api-key": key], body)
        case .searxng(let base):
            var items = ["q": scoped, "format": "json"]
            if let recency = search.recency { items["time_range"] = recency == .week ? "month" : recency.rawValue }
            return HTTPRequest("GET", try Self.url(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/search", items), headers: key.isEmpty ? [:] : ["Authorization": "Bearer " + key], idleTimeout: 30)
        }
    }
    private static func url(_ text: String, _ items: [String: String]) throws -> URL {
        guard var parts = URLComponents(string: text) else { throw AsterError(.invalidInput, L("La dirección del buscador no es válida.")) }
        if !items.isEmpty { parts.percentEncodedQuery = FormEncoding.encode(items) }
        guard let url = parts.url else { throw AsterError(.invalidInput, L("La dirección del buscador no es válida.")) }
        return url
    }
    private func results(_ body: JSONValue) -> [WebSearchResult] {
        let items = (service == .brave ? body.at("web", "results") : body["results"])?.array ?? []
        return items.compactMap { item in
            guard let url = item["url"]?.string else { return nil }
            let extra = item[service == .brave ? "extra_snippets" : "highlights"]?.array?.compactMap(\.string) ?? []
            let snippet = ([item["description"]?.string ?? item["content"]?.string].compactMap { $0 } + extra).joined(separator: " … ")
            let date = (item["page_age"] ?? item["published_date"] ?? item["publishedDate"])?.string.map { String($0.prefix(10)) }
            return WebSearchResult(title: Entities.decode(item["title"]?.string ?? url), url: url, snippet: Entities.decode(snippet), date: date)
        }
    }
}

/// Names and values for a query or a form body, with everything but unreserved characters escaped.
enum FormEncoding {
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
    static func encode(_ items: [String: String]) -> String { items.sorted { $0.key < $1.key }.map { escape($0.key) + "=" + escape($0.value) }.joined(separator: "&") }
}
