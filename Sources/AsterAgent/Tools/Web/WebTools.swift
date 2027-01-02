import AsterKit
import AsterPolicy
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Opens public web addresses. Each hop is checked: the address, what its name resolves to, and every redirect.
public struct WebAccess: Sendable {
    let transport: any HTTPTransport
    let guarding: @Sendable () async -> WebAddressGuard
    let resolve: @Sendable (String) async -> [String]
    static let limit = 12 << 20

    /// `guarding` gives the current address rules: `PolicyEngine.webGuard()` in the app.
    public init(transport: any HTTPTransport, guarding: @escaping @Sendable () async -> WebAddressGuard = { WebAddressGuard() }, resolve: @escaping @Sendable (String) async -> [String] = HostNames.addresses) {
        self.transport = transport; self.guarding = guarding; self.resolve = resolve
    }

    struct Answer: Sendable { var url: URL; var type: String; var charset: String?; var data: Data }

    func get(_ address: String) async throws -> Answer {
        let rules = await guarding()
        var url = try rules.check(address.contains("://") ? address : "https://" + address)
        for _ in 0..<8 {
            let host = url.host(percentEncoded: false) ?? ""
            // A public name may point inside this network. An unknown name is left for the connection to report.
            for found in await resolve(host) { if let reason = rules.refusal(resolved: found, for: host) { throw AsterError(.blockedByPolicy, reason) } }
            let headers = ["User-Agent": "Mozilla/5.0 (compatible; Aster/1.0)", "Accept": "text/markdown, text/html;q=0.9, application/json;q=0.8, */*;q=0.5", "Accept-Language": "es, en;q=0.8"]
            let (response, data) = try await transport.send(HTTPRequest("GET", url, headers: headers, idleTimeout: 30, followRedirects: false), limit: Self.limit)
            if [301, 302, 303, 307, 308].contains(response.status), let target = response.headers["location"] {
                guard let next = URL(string: target, relativeTo: url)?.absoluteString else { throw AsterError(.invalidResponse, L("La página redirige a una dirección que no es válida.")) }
                url = try rules.check(next); continue
            }
            guard (200..<300).contains(response.status) else { throw Self.failure(response.status, url) }
            let parts = (response.headers["content-type"] ?? "").lowercased().split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            let charset = parts.dropFirst().first { $0.hasPrefix("charset=") }?.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            return Answer(url: url, type: parts.first ?? "", charset: charset, data: data)
        }
        throw AsterError(.network, L("La página redirige demasiadas veces."))
    }
    private static func failure(_ status: Int, _ url: URL) -> AsterError {
        let host = url.host(percentEncoded: false) ?? ""
        return switch status {
        case 401, 403: AsterError(.denied, LF("%@ no deja abrir esa página sin sesión o a programas (%@).", host, "\(status)"))
        case 404, 410: AsterError(.notFound, LF("%@ no tiene esa página.", host))
        case 429: AsterError(.rateLimited, LF("%@ pide esperar antes de abrir más páginas.", host))
        default: AsterError(.network, LF("%@ ha respondido con el error %@.", host, "\(status)"))
        }
    }
}

public enum HostNames {
    /// The addresses a name resolves to, or none when it does not.
    @Sendable public static func addresses(_ host: String) async -> [String] {
        await withCheckedContinuation { continuation in
            // getaddrinfo blocks for as long as the network takes: never on a task's thread.
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: lookup(host)) }
        }
    }
    private static func lookup(_ host: String) -> [String] {
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var found: Set<String> = [], next = list
        while let entry = next?.pointee {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(entry.ai_addr, entry.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                found.insert(String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
            }
            next = entry.ai_next
        }
        return found.sorted()
    }
}

struct WebTools: Sendable {
    let access: WebAccess
    var search: (any WebSearchProvider)?
    var readers: [String: DocumentReader] = [:]
    static let pageCharacters = 16_000

    var tools: [any AgentTool] { [fetch] + (search.map { [searchTool($0)] } ?? []) }

    private var fetch: LocalTool {
        LocalTool("web_fetch", "Abre una dirección web pública y devuelve su texto en Markdown, o el JSON o texto tal cual. Si es larga, sigue con page.", effect: .readExternal,
                  [.text("url", "Dirección completa"), Field.integer("page", "Parte del texto, desde 1", 1...1_000).optional], title: { LF("Leer %@", $0.text("url").clipped(120)) }) { arguments, _ in
            let answer = try await access.get(try arguments.required("url"))
            if ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(answer.type) {
                guard answer.data.count <= 5 << 20 else { throw AsterError(.invalidInput, L("La imagen pasa de 5 MB.")) }
                return ToolOutput(LF("Imagen de %@", answer.url.absoluteString), images: [Blob(name: answer.url.lastPathComponent, mimeType: answer.type, data: answer.data)], summary: answer.url.lastPathComponent)
            }
            let (title, text) = try await read(answer), page = arguments.int("page", 1), pages = max(1, (text.count + Self.pageCharacters - 1) / Self.pageCharacters)
            guard page <= pages else { throw AsterError(.invalidInput, LF("La página solo tiene %@ partes.", "\(pages)")) }
            let body = String(text.dropFirst((page - 1) * Self.pageCharacters).prefix(Self.pageCharacters))
            var head = answer.url.absoluteString + (title.isEmpty ? "" : "\n# " + title)
            if pages > 1 { head += "\n" + LF("[Parte %@ de %@]", "\(page)", "\(pages)") }
            return ToolOutput(head + "\n\n" + (body.isEmpty ? L("La página no tiene texto que se pueda leer; puede que lo cargue con JavaScript.") : body), summary: title.isEmpty ? answer.url.host(percentEncoded: false) : title)
        }
    }
    private func read(_ answer: WebAccess.Answer) async throws -> (title: String, text: String) {
        let kind = answer.url.pathExtension.lowercased(), type = answer.type
        if type == "application/pdf" || (type == "application/octet-stream" && kind == "pdf") {
            guard let reader = readers["pdf"] else { throw AsterError(.unsupported, L("Aquí no puedo leer PDF.")) }
            return (answer.url.lastPathComponent, try await reader(answer.data))
        }
        if type.hasSuffix("wordprocessingml.document") { return (answer.url.lastPathComponent, try OfficeReader.docx(answer.data)) }
        if type.hasSuffix("presentationml.presentation") { return (answer.url.lastPathComponent, try OfficeReader.pptx(answer.data)) }
        guard type.hasPrefix("text/") || type.isEmpty || type.contains("json") || type.contains("xml") || type.contains("javascript") || type.contains("yaml"), let text = Self.decode(answer) else {
            throw AsterError(.unsupported, LF("La dirección devuelve un archivo de tipo %@, que no sé leer.", type.clipped(80)))
        }
        guard type.contains("html") || (type.isEmpty && text.prefix(1_000).lowercased().contains("<html")) else { return ("", text) }
        let page = HTMLReader.read(text, base: answer.url)
        return (page.title, (page.published.map { LF("Publicado: %@", $0) + "\n\n" } ?? "") + page.markdown)
    }
    private static func decode(_ answer: WebAccess.Answer) -> String? {
        var charset = answer.charset ?? ""
        if charset.isEmpty, answer.type.contains("html") || answer.type.isEmpty {
            let head = String(decoding: answer.data.prefix(2_048), as: UTF8.self).lowercased()
            if let range = head.range(of: "charset=") { charset = String(head[range.upperBound...].drop { "\"' ".contains($0) }.prefix { $0.isLetter || $0.isNumber || $0 == "-" }) }
        }
        switch charset {
        case "iso-8859-1", "latin1", "windows-1252", "iso-8859-15": return String(data: answer.data, encoding: .windowsCP1252) ?? String(data: answer.data, encoding: .isoLatin1)
        case "utf-16", "utf-16le", "utf-16be": return String(data: answer.data, encoding: .utf16)
        case "shift_jis", "shift-jis": return String(data: answer.data, encoding: .shiftJIS)
        case "euc-jp": return String(data: answer.data, encoding: .japaneseEUC)
        case "iso-8859-2": return String(data: answer.data, encoding: .isoLatin2)
        case "windows-1251": return String(data: answer.data, encoding: .windowsCP1251)
        case "utf-8": return String(decoding: answer.data, as: UTF8.self)
        default: return TextFile.decode(answer.data)?.text
        }
    }

    private func searchTool(_ provider: any WebSearchProvider) -> LocalTool {
        LocalTool("web_search", "Busca en la web y devuelve título, dirección y extracto. Abre con web_fetch las páginas en las que te apoyes.", effect: .readExternal,
                  [.text("query", "Qué buscar", max: 400), Field.integer("count", "Resultados (8 por defecto)", 1...20).optional, Field.choice("recency", "Solo resultados recientes", WebSearch.Recency.allCases.map(\.rawValue)).optional,
                   Field.list("domains", "Buscar solo en estos sitios", of: ["type": "string"], max: 10).optional],
                  title: { LF("Buscar en la web «%@»", $0.text("query")) }) { arguments, _ in
            let search = WebSearch(query: try arguments.required("query"), count: arguments.int("count", 8), recency: arguments.optional("recency").flatMap(WebSearch.Recency.init), domains: arguments.strings("domains"))
            let results = try await provider.search(search).prefix(search.count)
            guard !results.isEmpty else { return ToolOutput(L("La búsqueda no ha dado resultados. Prueba con otras palabras."), summary: L("Sin resultados")) }
            let text = results.enumerated().map { index, result in
                "\(index + 1). \(result.title.oneLine.clipped(200))\n   \(result.url)" + (result.date.map { " · " + $0.clipped(30) } ?? "") + (result.snippet.isEmpty ? "" : "\n   " + result.snippet.oneLine.clipped(700))
            }
            return ToolOutput(text.joined(separator: "\n"), summary: LF("%@ resultados", "\(results.count)"))
        }
    }
}
