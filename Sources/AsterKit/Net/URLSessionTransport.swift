import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The network over `URLSession`: one session for the whole app, so connections (HTTP/2 included) are
/// reused. No cookies, no cache, no stored credentials; system proxies and TLS defaults apply.
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession
    private let delegate: SessionDelegate

    public init(connectionsPerHost: Int = 12) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = connectionsPerHost
        // Each request sets its own idle limit; this is only the ceiling.
        configuration.timeoutIntervalForRequest = 3600
        delegate = SessionDelegate()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "aster.network"
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
    }
    deinit { session.finishTasksAndInvalidate() }

    public func open(_ request: HTTPRequest) async throws -> (HTTPResponse, AsyncThrowingStream<Data, Error>) {
        try Task.checkCancellation()
        guard let scheme = request.url.scheme?.lowercased(), ["http", "https"].contains(scheme), request.url.host?.isEmpty == false else {
            throw AsterError(.invalidInput, LF("La dirección «%@» no es válida. Debe empezar por https://.", request.url.absoluteString))
        }
        let task = session.dataTask(with: urlRequest(request))
        let exchange = Exchange(task: task, host: request.url.host ?? "", followRedirects: request.followRedirects)
        delegate.add(exchange)
        let response = try await exchange.start()
        let body = Body(exchange)
        return (response, AsyncThrowingStream { try await body.next() })
    }

    private func urlRequest(_ request: HTTPRequest) -> URLRequest {
        var result = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData)
        // The Linux implementation counts whole seconds and reads 0 as "now".
        result.timeoutInterval = max(1, request.idleTimeout.rounded(.up))
        result.httpMethod = request.method
        result.httpBody = request.body
        result.httpShouldHandleCookies = false
        for (name, value) in request.headers { result.setValue(value, forHTTPHeaderField: name) }
        return result
    }
}

/// Dropping the stream without reading it to the end releases this object and stops the download.
private final class Body: Sendable {
    let exchange: Exchange
    init(_ exchange: Exchange) { self.exchange = exchange }
    deinit { exchange.cancel() }
    func next() async throws -> Data? { try await exchange.next() }
}

/// One request: joins the delegate's callbacks with the task that reads the answer.
private final class Exchange: @unchecked Sendable {
    // Safe to share: everything mutable is touched only while `lock` is held, and continuations are
    // resumed after releasing it.
    private let lock = NSLock()
    private let task: URLSessionDataTask
    private let host: String
    let followRedirects: Bool
    private var headers: CheckedContinuation<HTTPResponse, Error>?
    private var reader: CheckedContinuation<Data?, Error>?
    private var buffer = Data()
    private var outcome: Result<Void, Error>?
    private var isPaused = false

    /// Unread bytes that pause the download until the reader takes them. Only on Apple's Foundation:
    /// on Linux, resuming a paused task sends the whole request again, which could be charged twice.
    private static let highWater = 1 << 20

    init(task: URLSessionDataTask, host: String, followRedirects: Bool) { self.task = task; self.host = host; self.followRedirects = followRedirects }
    var identifier: Int { task.taskIdentifier }

    func start() async throws -> HTTPResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let early: Error? = lock.withLock {
                    if case .failure(let error)? = outcome { return error }
                    headers = continuation
                    return nil
                }
                if let early { continuation.resume(throwing: early) } else { task.resume() }
            }
        } onCancel: { cancel() }
    }

    func next() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer: Result<Data?, Error>? = lock.withLock {
                    if !buffer.isEmpty { return .success(take()) }
                    if let outcome { return outcome.map { nil } }
                    reader = continuation
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: { cancel() }
    }
    /// Called with the lock held.
    private func take() -> Data {
        let data = buffer
        buffer = Data()
        if isPaused { isPaused = false; task.resume() }
        return data
    }

    func cancel() {
        let isOver = lock.withLock { outcome != nil }
        if isOver { return }
        task.cancel()
        finish(.failure(CancellationError()))
    }

    func received(_ response: URLResponse) {
        guard let http = response as? HTTPURLResponse else { return }
        let pairs = http.allHeaderFields.compactMap { key, value in (key as? String).map { ($0, String(describing: value)) } }
        let result = HTTPResponse(status: http.statusCode, headers: Dictionary(pairs, uniquingKeysWith: { $1 }))
        let waiting = lock.withLock { defer { headers = nil }; return headers }
        waiting?.resume(returning: result)
    }

    func received(_ data: Data) {
        let waiting: CheckedContinuation<Data?, Error>? = lock.withLock {
            if let reader { self.reader = nil; return reader }
            buffer.append(data)
            #if canImport(Darwin)
            if buffer.count > Self.highWater, !isPaused { isPaused = true; task.suspend() }
            #endif
            return nil
        }
        waiting?.resume(returning: data)
    }

    func finish(_ result: Result<Void, Error>) {
        let result = result.mapError { AsterError.network($0, host: host) }
        let (first, second) = lock.withLock { () -> (CheckedContinuation<HTTPResponse, Error>?, CheckedContinuation<Data?, Error>?) in
            guard outcome == nil else { return (nil, nil) }
            outcome = result
            defer { headers = nil; reader = nil }
            return (headers, reader)
        }
        switch result {
        case .success:
            first?.resume(throwing: AsterError(.invalidResponse, L("El servidor cerró la conexión sin responder. Vuelve a intentarlo.")))
            second?.resume(returning: nil)
        case .failure(let error):
            first?.resume(throwing: error)
            second?.resume(throwing: error)
        }
    }
}

private final class SessionDelegate: NSObject, URLSessionDataDelegate {
    private let exchanges = Locked<[Int: Exchange]>([:])
    func add(_ exchange: Exchange) { exchanges.withLock { $0[exchange.identifier] = exchange } }
    private func exchange(_ task: URLSessionTask) -> Exchange? { exchanges.withLock { $0[task.taskIdentifier] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        exchange(dataTask)?.received(response)
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { exchange(dataTask)?.received(data) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let exchange = exchanges.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        exchange?.finish(error.map { .failure($0) } ?? .success(()))
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let exchange = exchange(task), exchange.followRedirects, let from = response.url, let to = request.url else { return completionHandler(nil) }
        completionHandler(Self.redirect(request, from: from, to: to))
    }

    /// Keys travel in headers URLSession does not know (`x-api-key`), so only harmless ones follow to
    /// another origin, and a secure request never continues in the clear.
    static func redirect(_ request: URLRequest, from: URL, to: URL) -> URLRequest? {
        let secure = to.scheme?.lowercased() == "https"
        if from.scheme?.lowercased() == "https", !secure { return nil }
        if from.host?.lowercased() == to.host?.lowercased(), from.port == to.port, from.scheme?.lowercased() == to.scheme?.lowercased() { return request }
        var request = request
        let harmless: Set<String> = ["accept", "accept-language", "accept-encoding", "content-type", "content-length", "user-agent"]
        for name in (request.allHTTPHeaderFields ?? [:]).keys where !harmless.contains(name.lowercased()) { request.setValue(nil, forHTTPHeaderField: name) }
        return request
    }
}

extension AsterError {
    /// What a failure below HTTP means for the person. Cancellation stays `CancellationError`.
    static func network(_ error: Error, host: String) -> Error {
        if error is AsterError || error is CancellationError { return error }
        guard let error = error as? URLError else { return AsterError(.network, L("Falló la conexión. Comprueba la red y vuelve a intentarlo.")) }
        switch error.code {
        case .cancelled: return CancellationError()
        case .timedOut: return AsterError(.timeout, LF("«%@» tardó demasiado en responder. Vuelve a intentarlo.", host))
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return AsterError(.network, L("No hay conexión a internet. Conéctate y vuelve a intentarlo."))
        case .cannotFindHost, .dnsLookupFailed: return AsterError(.network, LF("No se encuentra «%@». Revisa la dirección y la conexión.", host))
        case .cannotConnectToHost: return AsterError(.network, LF("No se puede conectar con «%@». Comprueba que está en marcha y que la dirección es correcta.", host))
        case .networkConnectionLost: return AsterError(.network, L("Se cortó la conexión. Vuelve a intentarlo."))
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired:
            return AsterError(.network, LF("La conexión con «%@» no es segura: su certificado no es válido. Avisa a quien administra la red o el servidor.", host))
        case .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection:
            return AsterError(.invalidInput, LF("No se puede abrir la dirección de «%@». Usa una que empiece por https://.", host))
        default: return AsterError(.network, LF("Falló la conexión con «%@». Comprueba la red y vuelve a intentarlo.", host))
        }
    }
}
