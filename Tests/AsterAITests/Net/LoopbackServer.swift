import AsterKit
import Foundation
#if canImport(Glibc)
import Glibc
private let streamSocket = Int32(SOCK_STREAM.rawValue)
#else
import Darwin
private let streamSocket = SOCK_STREAM
#endif

/// A tiny HTTP/1.1 server on 127.0.0.1 to check the real URLSession transport without a network.
final class LoopbackServer: Sendable {
    struct Request { var line: String; var headers: [String: String]; var path: String { line.split(separator: " ").dropFirst().first.map(String.init) ?? "" } }
    /// Writes to the client; false once it has gone away.
    typealias Writer = (String) -> Bool
    let port: UInt16
    private let socket: Int32
    let connections = Locked(0)

    init(_ handler: @escaping @Sendable (Request, Writer) -> Void) throws {
        signal(SIGPIPE, SIG_IGN)
        let listener = Self.listen()
        guard listener.fd >= 0 else { throw AsterError(.internalError, "no loopback socket") }
        socket = listener.fd; port = listener.port
        let connections = connections
        let fd = listener.fd
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                connections.withLock { $0 += 1 }
                Thread.detachNewThread { Self.serve(client, handler) }
            }
        }
    }
    deinit { shutdown(socket, Int32(SHUT_RDWR)); close(socket) }
    func url(_ path: String) throws -> URL { guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { throw AsterError(.invalidInput, path) }; return url }

    private static func listen() -> (fd: Int32, port: UInt16) {
        #if canImport(Glibc)
        let fd = Glibc.socket(AF_INET, streamSocket, 0)
        #else
        let fd = Darwin.socket(AF_INET, streamSocket, 0)
        #endif
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        #if canImport(Glibc)
        let ready = bound && Glibc.listen(fd, 16) == 0
        #else
        let ready = bound && Darwin.listen(fd, 16) == 0
        #endif
        return ready ? (fd, UInt16(bigEndian: address.sin_port)) : (-1, 0)
    }
    private static func serve(_ client: Int32, _ handler: (Request, Writer) -> Void) {
        defer { close(client) }
        while let request = read(client) {
            handler(request) { text in
                let bytes = Array(text.utf8)
                var sent = 0
                while sent < bytes.count {
                    let count = bytes[sent...].withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) }
                    if count <= 0 { return false }
                    sent += count
                }
                return true
            }
        }
    }
    private static func read(_ client: Int32) -> Request? {
        var bytes: [UInt8] = [], byte: UInt8 = 0
        while !bytes.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard recv(client, &byte, 1, 0) == 1 else { return nil }
            bytes.append(byte)
        }
        let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        for _ in 0..<(Int(headers["content-length"] ?? "") ?? 0) { guard recv(client, &byte, 1, 0) == 1 else { return nil } }
        return Request(line: lines[0], headers: headers)
    }
    static func chunk(_ text: String) -> String { String(text.utf8.count, radix: 16) + "\r\n" + text + "\r\n" }
    static let chunked = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n"
}
