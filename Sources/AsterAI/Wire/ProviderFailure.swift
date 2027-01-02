import AsterKit
import Foundation

/// A provider's error in its own words, turned into one a person can act on.
struct ProviderFailure: Error, Sendable {
    /// nil when it came inside a stream that had begun with 200.
    var status: Int?
    /// Machine names: type, code, status and detail code, in lowercase.
    var codes: Set<String>
    var message: String
    var retryAfter: TimeInterval?

    static func inStream(_ body: JSONValue) -> ProviderFailure { ProviderFailure(status: nil, headers: [:], body: body, now: Date()) }

    init(status: Int?, headers: [String: String], body: JSONValue?, now: Date) {
        self.status = status
        let error = body?["error"] ?? (body?[0]?["error"]) ?? body
        var codes: Set<String> = []
        for key in ["type", "code", "status", "reason"] { if let code = error?[key]?.string { codes.insert(code.lowercased()) } }
        if let code = error?["code"]?.int, status == nil, (400..<600).contains(code) { self.status = code }
        if let code = error?.at("details", "error_code")?.string { codes.insert(code.lowercased()) }
        if let kind = error?.at("metadata", "error_type")?.string { codes.insert(kind.lowercased()) }
        self.codes = codes
        message = error?["message"]?.string ?? error?.string ?? body?["message"]?.string ?? body?["detail"]?.string ?? ""
        retryAfter = Self.retryAfter(headers, now: now) ?? Self.retryDelay(error?["details"])
    }

    /// `Retry-After` in milliseconds, seconds or as a date.
    static func retryAfter(_ headers: [String: String], now: Date) -> TimeInterval? {
        if let text = headers["retry-after-ms"], let value = Double(text), value >= 0 { return value / 1000 }
        guard let text = headers["retry-after"]?.trimmingCharacters(in: .whitespaces) else { return nil }
        if let seconds = Double(text) { return max(0, seconds) }
        return HTTPDate.parse(text).map { max(0, $0.timeIntervalSince(now)) }
    }
    /// Google puts it in the body: `{"@type": ".../RetryInfo", "retryDelay": "12s"}`.
    private static func retryDelay(_ details: JSONValue?) -> TimeInterval? {
        for detail in details?.array ?? [] { if let text = detail["retryDelay"]?.string, text.hasSuffix("s") { return Double(text.dropLast()) } }
        return nil
    }

    private func has(_ names: String...) -> Bool { names.contains { codes.contains($0) } }
    private func says(_ words: String...) -> Bool { let text = message.lowercased(); return words.contains { text.contains($0) } }

    var code: AsterError.Code {
        // The Hub's own words come first: their status codes also mean other things.
        if has("budget_exceeded") { return .budgetExceeded }
        if has("blocked_by_policy") { return .blockedByPolicy }
        if has("insufficient_quota", "billing_error", "enforced_spend_limit_reached", "billing_hard_limit_reached", "insufficient_balance", "subscription_sharing_usage_limit_exceeded", "quota_exceeded") || status == 402 { return .quotaExceeded }
        // Most vendors report a long prompt as a plain 400, so the text is the only hint.
        if has("context_length_exceeded", "request_too_large", "context_too_long") || status == 413
            || says("prompt is too long", "maximum context length", "context window", "context length", "too many tokens", "exceeds the maximum number of tokens", "exceeds the available context") { return .contextTooLong }
        if has("content_policy_violation", "content_filter", "safety", "prohibited_content", "refused") { return .refused }
        if has("model_not_found", "not_found_error", "model_unavailable", "deploymentnotfound") || status == 404 { return .modelUnavailable }
        if has("authentication_error", "invalid_api_key", "unauthenticated", "unauthorized") || status == 401 { return .unauthorized }
        if has("resource_exhausted"), says("per day", "perday", "billing", "current quota") { return .quotaExceeded }
        if has("rate_limit_error", "rate_limit_exceeded", "rate_limited", "resource_exhausted") || status == 429 { return .rateLimited }
        if has("permission_error", "permission_denied") || status == 403 { return says("credit", "balance", "spending limit") ? .quotaExceeded : .unauthorized }
        if has("timeout_error", "deadline_exceeded") || status == 408 || status == 504 { return .timeout }
        if has("invalid_request_error", "invalid_argument", "bad_request") || status == 400 || status == 422 { return .invalidInput }
        if has("api_error", "overloaded_error", "server_error", "server_is_overloaded", "internal", "unavailable") { return .server }
        if let status { return status >= 500 ? .server : (300..<400).contains(status) ? .invalidResponse : .invalidInput }
        return .server
    }

    func error(provider: String, model: String) -> AsterError {
        let code = code
        let text: String = switch code {
        case .quotaExceeded: LF("«%@» dice que no queda saldo o cuota. Recarga la cuenta, espera a que se renueve o elige otro modelo.", provider)
        case .budgetExceeded: LF("Se agotó el presupuesto asignado en «%@». Pide más a quien lo administra o espera al próximo mes.", provider)
        case .blockedByPolicy: LF("La política de tu empresa no permite esto en «%@». Elige otro modelo o consulta a quien la administra.", provider)
        case .contextTooLong: LF("La conversación no cabe en %@. Empieza una nueva, quita archivos o elige un modelo con más contexto.", model)
        case .refused: LF("%@ se negó a responder por sus normas de uso. Reformula la petición o prueba otro modelo.", model)
        case .modelUnavailable: LF("«%@» no ofrece el modelo %@ a tu cuenta. Elige otro en el selector de modelos.", provider, model)
        case .unauthorized where status == 403: LF("Tu cuenta de «%@» no tiene permiso para usar %@. Revisa la clave y los permisos de la cuenta.", provider, model)
        case .unauthorized: LF("La clave de «%@» no es válida o ha caducado. Cámbiala en Ajustes › Modelos y planes.", provider)
        case .rateLimited: LF("«%@» recibe demasiadas peticiones tuyas ahora. Espera un momento y vuelve a intentarlo.", provider)
        case .timeout: LF("«%@» tardó demasiado en responder. Vuelve a intentarlo.", provider)
        case .server: LF("«%@» tiene un problema en este momento. Vuelve a intentarlo o elige otro modelo.", provider)
        case .invalidResponse: LF("«%@» respondió algo que Aster no entiende. Revisa la dirección de la conexión.", provider)
        default: detail.isEmpty ? LF("«%@» rechazó la petición. Prueba con otro modelo.", provider) : LF("«%@» rechazó la petición: %@", provider, detail)
        }
        return AsterError(code, text, retryAfter: retryAfter)
    }
    /// The provider's explanation, shortened. Only shown for rejected requests, never for key errors, which may echo the key.
    private var detail: String {
        let line = message.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 300 ? line.prefix(300) + "…" : line
    }
}

enum HTTPDate {
    /// "Wed, 21 Oct 2026 07:28:00 GMT".
    static func parse(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }
    /// RFC 3339, with or without fractions.
    static func iso(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}

/// What rate-limit headers say is left.
enum RateLimitHeaders {
    private static let kinds: [(suffix: String, label: String)] = [
        ("requests", "Peticiones"), ("requests-day", "Peticiones al día"), ("tokens", "Tokens"), ("input-tokens", "Tokens de entrada"), ("output-tokens", "Tokens de salida"), ("project-tokens", "Tokens del proyecto"),
    ]
    static func snapshot(_ headers: [String: String], provider: String, now: Date) -> QuotaSnapshot? {
        var windows: [QuotaWindow] = []
        for (suffix, label) in kinds {
            for (limit, remaining, reset) in [("anthropic-ratelimit-\(suffix)-limit", "anthropic-ratelimit-\(suffix)-remaining", "anthropic-ratelimit-\(suffix)-reset"),
                                              ("x-ratelimit-limit-\(suffix)", "x-ratelimit-remaining-\(suffix)", "x-ratelimit-reset-\(suffix)")] {
                guard let total = headers[limit].flatMap(Double.init), total > 0, let left = headers[remaining].flatMap(Double.init) else { continue }
                windows.append(QuotaWindow(label: L(label), used: min(1, max(0, 1 - left / total)), resets: headers[reset].flatMap { Self.reset($0, now: now) }))
            }
        }
        return windows.isEmpty ? nil : QuotaSnapshot(provider: provider, windows: windows, date: now)
    }
    /// A date, seconds, or a duration such as "6m0s", "2m59.56s" or "120ms".
    static func reset(_ text: String, now: Date) -> Date? {
        if let date = HTTPDate.iso(text) { return date }
        if let number = Double(text) { return number > 1_000_000_000 ? Date(timeIntervalSince1970: number) : now.addingTimeInterval(number) }
        var total = 0.0, digits = "", unit = ""
        func add() -> Bool {
            guard let value = Double(digits), let scale = ["ms": 0.001, "s": 1, "m": 60, "h": 3600, "d": 86_400][unit] else { return false }
            total += value * scale; digits = ""; unit = ""
            return true
        }
        for character in text {
            if character.isNumber || character == "." { if !unit.isEmpty, !add() { return nil }; digits.append(character) } else { unit.append(character) }
        }
        return add() ? now.addingTimeInterval(total) : nil
    }
}
