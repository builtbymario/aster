import Foundation

public struct HTTPRequest: Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    /// Longest silence allowed, not the total time: model answers can be long.
    public var idleTimeout: TimeInterval
    /// False returns a 3xx answer as it is, so the caller can check where it points before going there.
    public var followRedirects: Bool
    public init(_ method: String = "GET", _ url: URL, headers: [String: String] = [:], body: Data? = nil, idleTimeout: TimeInterval = 120, followRedirects: Bool = true) {
        self.method = method; self.url = url; self.headers = headers; self.body = body; self.idleTimeout = idleTimeout; self.followRedirects = followRedirects
    }
    public static func json(_ method: String = "POST", _ url: URL, headers: [String: String] = [:], _ body: JSONValue) -> HTTPRequest {
        .init(method, url, headers: headers.merging(["Content-Type": "application/json"]) { own, _ in own }, body: body.data())
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    /// Header names in lowercase.
    public var headers: [String: String]
    public init(status: Int, headers: [String: String]) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
    }
}

/// The only way out to the network. Tests replace it with recorded answers.
public protocol HTTPTransport: Sendable {
    /// Returns as soon as the headers arrive; chunks follow as they come. Cancelling the task that
    /// reads the body cancels the request.
    func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>)
}
extension HTTPTransport {
    /// The whole body, up to `limit` bytes.
    public func send(_ request: HTTPRequest, limit: Int = 32 << 20) async throws -> (HTTPResponse, Data) {
        let (response, chunks) = try await open(request)
        var data = Data()
        for try await chunk in chunks {
            data.append(chunk)
            if data.count > limit { throw AsterError(.invalidResponse, L("La respuesta es demasiado grande.")) }
        }
        // Cancelling can end the stream without an error, and half a body must not pass for a whole one.
        try Task.checkCancellation()
        return (response, data)
    }
}
