import AsterKit
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Waits on 127.0.0.1 for the browser to come back from a sign-in. Answers one address, takes only
/// the query its owner recognises and closes. The port is free and changes every time.
public final class LoopbackReceiver: Sendable {
    public typealias Query = [String: String]
    public let port: UInt16
    private let result = Latch<Result<Query, AsterError>>()
    /// Writing here wakes the thread, which owns every descriptor and closes them.
    private let wake: Locked<Int32>

    /// `accepts` decides whether a query belongs to this sign-in: anything else on this Mac could
    /// call the port, so the rest is refused and the wait goes on.
    public init(path: String, accepts: @escaping @Sendable (Query) -> Bool) throws {
        guard let (listener, port) = Self.listen() else { throw AsterError(.internalError, L("No se ha podido preparar el inicio de sesión en este Mac. Cierra otras apps y vuelve a intentarlo.")) }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { close(listener); throw AsterError(.internalError, L("No se ha podido preparar el inicio de sesión en este Mac. Cierra otras apps y vuelve a intentarlo.")) }
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        self.port = port
        wake = Locked(ends[1])
        let result = result, reader = ends[0]
        Thread.detachNewThread {
            defer { close(listener); close(reader) }
            while Self.waits(listener, reader) {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { continue }
                defer { close(client) }
                guard let query = Self.request(client, path: path) else { Self.answer(client, 404, L("Aquí no hay nada.")); continue }
                guard accepts(query) else { Self.answer(client, 400, L("Este enlace no corresponde al inicio de sesión en curso. Vuelve a Aster y empieza de nuevo.")); continue }
                Self.answer(client, 200, query["error"] == nil ? L("Listo. Ya puedes volver a Aster.") : L("No se ha concedido el acceso. Puedes cerrar esta ventana."))
                result.resolve(.success(query))
                return
            }
        }
    }
    deinit { stop() }

    public func wait() async throws -> Query {
        let answer = await withTaskCancellationHandler { await result.wait() } onCancel: { fail(AsterError(.denied, L("Has cancelado el inicio de sesión."))) }
        stop()
        return try answer.get()
    }
    public func fail(_ error: AsterError) { result.resolve(.failure(error)); stop() }
    private func stop() {
        wake.withLock { if $0 >= 0 { close($0); $0 = -1 } }
    }

    // MARK: Sockets

    private static func listen() -> (Int32, UInt16)? {
        #if canImport(Glibc)
        let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard listener >= 0 else { return nil }
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 && getsockname(listener, $0, &length) == 0 }
        }
        #if canImport(Glibc)
        let isReady = isBound && Glibc.listen(listener, 8) == 0
        #else
        let isReady = isBound && Darwin.listen(listener, 8) == 0
        #endif
        guard isReady else { close(listener); return nil }
        return (listener, UInt16(bigEndian: address.sin_port))
    }
    /// True when someone calls, false when the wait is over.
    private static func waits(_ listener: Int32, _ wake: Int32) -> Bool {
        while true {
            var ready = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0), pollfd(fd: wake, events: Int16(POLLIN), revents: 0)]
            let count = poll(&ready, 2, -1)
            if count < 0, errno == EINTR { continue }
            return count > 0 && ready[1].revents == 0
        }
    }
    /// The query of a GET for `path`; nil for anything else. A caller that sends nothing is dropped soon.
    private static func request(_ client: Int32, path: String) -> Query? {
        var limit = timeval(tv_sec: 3, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(client, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size)) }
        var bytes: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 4096)
        while !bytes.contains(0x0A) {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0, bytes.count + count <= 16_384 else { return nil }
            bytes += buffer[..<count]
        }
        let line = String(decoding: bytes.prefix { $0 != 0x0A && $0 != 0x0D }, as: UTF8.self).split(separator: " ")
        guard line.count == 3, line[0] == "GET", let parts = URLComponents(string: "http://127.0.0.1" + line[1]), parts.path == path else { return nil }
        return Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value?.replacingOccurrences(of: "+", with: " ") ?? "") }, uniquingKeysWith: { first, _ in first })
    }
    private static func answer(_ client: Int32, _ status: Int, _ text: String) {
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><title>Aster</title></head><body style="font:18px -apple-system,sans-serif;display:grid;place-items:center;min-height:90vh"><p>\(text)</p></body></html>
        """
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nCache-Control: no-store\r\n"
            + "Referrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n"
        let bytes = Array((head + page).utf8)
        #if canImport(Glibc)
        _ = send(client, bytes, bytes.count, Int32(MSG_NOSIGNAL))
        #else
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = send(client, bytes, bytes.count, 0)
        #endif
    }
}
