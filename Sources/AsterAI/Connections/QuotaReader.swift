import AsterKit
import Foundation

/// Asks a provider what is left of a balance or plan, where it offers that to an ordinary key.
struct QuotaReader: Sendable {
    let endpoint: Endpoint

    func read() async throws -> QuotaSnapshot? {
        switch endpoint.context.preset.quota {
        case .none: return nil
        case .openRouter: return Self.openRouter(try await get("/key"), snapshot())
        case .deepSeek:
            let info = try await get("/user/balance")["balance_infos"]?.array ?? []
            let dollars = info.first { $0["currency"] == "USD" }?["total_balance"]?.number
            return snapshot { $0.balance = dollars }
        case .moonshot: let balance = try await get("/users/me/balance").at("data", "available_balance")?.number; return snapshot { $0.balance = balance }
        case .vercel: let balance = try await get("/credits")["balance"]?.number; return snapshot { $0.balance = balance }
        case .miniMax: return Self.miniMax(try await get("https://api.minimax.io/backend/account/token_plan/remains_percent"), snapshot())
        case .openCode: return Self.openCode(try await get("https://opencode.ai/inference/go/v1/usage"), snapshot())
        case .hub: return Self.hub(try await get("/v1/quota"), snapshot())
        }
    }
    private func get(_ path: String) async throws -> JSONValue { try await endpoint.get(path).value }
    private func snapshot(_ change: (inout QuotaSnapshot) -> Void = { _ in }) -> QuotaSnapshot {
        var result = QuotaSnapshot(provider: endpoint.context.connection.id)
        change(&result)
        return result
    }

    static func openRouter(_ value: JSONValue, _ empty: QuotaSnapshot) -> QuotaSnapshot {
        var result = empty
        let data = value["data"]
        if let limit = data?["limit"]?.number, limit > 0, let left = data?["limit_remaining"]?.number {
            result.windows = [QuotaWindow(label: L("Límite de la clave"), used: min(1, max(0, 1 - left / limit)))]
            result.balance = left
        }
        if data?["is_free_tier"] == true { result.plan = L("Gratuito") }
        return result
    }
    static func miniMax(_ value: JSONValue, _ empty: QuotaSnapshot) -> QuotaSnapshot {
        var result = empty
        for model in value["model_remains"]?.array ?? [] where model["current_interval_status"]?.int != 3 {
            let name = model["model_name"]?.string ?? ""
            for (used, end, label) in [("current_interval_used_percent", "end_time", "Periodo actual"), ("current_weekly_used_percent", "weekly_end_time", "Semana")] {
                guard let percent = model[used]?.string.flatMap({ Double($0.replacingOccurrences(of: "%", with: "")) }) ?? model[used]?.number else { continue }
                let resets = model[end]?.number.map { Date(timeIntervalSince1970: $0 / 1000) }
                result.windows.append(QuotaWindow(label: name.isEmpty ? L(label) : name + " · " + L(label), used: min(1, max(0, percent / 100)), resets: resets))
            }
        }
        return result
    }
    static func openCode(_ value: JSONValue, _ empty: QuotaSnapshot) -> QuotaSnapshot {
        var result = empty
        for (key, label) in [("rolling", "Periodo actual"), ("weekly", "Semana"), ("monthly", "Mes")] {
            guard let window = value.at("usage", key), let percent = window["percent"]?.number else { continue }
            result.windows.append(QuotaWindow(label: L(label), used: min(1, max(0, percent / 100)), resets: window["resetsAt"]?.string.flatMap(HTTPDate.iso)))
        }
        return result
    }
    static func hub(_ value: JSONValue, _ empty: QuotaSnapshot) -> QuotaSnapshot {
        var result = empty
        result.plan = value["plan"]?.string
        result.balance = value["balance"]?.number
        result.windows = (value["windows"]?.array ?? []).compactMap { window in
            guard let label = window["label"]?.string, let used = window["used"]?.number else { return nil }
            return QuotaWindow(label: label, used: min(1, max(0, used)), resets: window["resets"]?.string.flatMap(HTTPDate.iso))
        }
        return result
    }
}

extension Endpoint {
    /// A small JSON document, with errors already in words for the person.
    func get(_ path: String, method: String = "GET", body: JSONValue? = nil, etag: String? = nil) async throws -> (value: JSONValue, response: HTTPResponse) {
        var headers = try await headers()
        headers["Accept"] = "application/json"
        if case .anthropic(let quirks) = context.preset.wire, quirks.native { headers["anthropic-version"] = AnthropicCodec.version }
        if let etag { headers["If-None-Match"] = etag }
        let address = try url(path)
        var request = body.map { HTTPRequest.json(method, address, headers: headers, $0) } ?? HTTPRequest(method, address, headers: headers)
        request.idleTimeout = 30
        let (response, data) = try await context.transport.send(request)
        if response.status == 304 { return (.null, response) }
        guard (200..<300).contains(response.status) else {
            throw ProviderFailure(status: response.status, headers: response.headers, body: try? JSONValue(parsing: data), now: Date()).error(provider: name, model: L("los modelos"))
        }
        guard let value = try? JSONValue(parsing: data) else { throw AsterError(.invalidResponse, LF("«%@» respondió algo que Aster no entiende. Revisa la dirección de la conexión.", name)) }
        return (value, response)
    }
}
