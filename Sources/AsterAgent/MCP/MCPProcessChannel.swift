import AsterKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A server that is a program on this computer: one JSON message per line on its input and output.
actor MCPProcessChannel: MCPChannel {
    private struct Waiter { var continuation: CheckedContinuation<JSONValue, any Error>; var receive: MCPReceive }
    nonisolated let isWeb = false
    private let pid: pid_t
    private let input: LineWriter
    private let ended: Task<Void, Never>
    private let hasEnded: Locked<Bool>
    private let log: ProcessLog
    private let receive: MCPReceive
    private var waiting: [Int: Waiter] = [:]
    private var open = true
    private static let lineLimit = 16 << 20

    /// `receive` gets what the program says on its own.
    init(command: String, arguments: [String], environment: [String: String], folder: String?, log: ProcessLog, receive: @escaping MCPReceive) throws {
        guard let program = ProgramFinder.find(command, path: environment["PATH"] ?? "") else {
            throw AsterError(.notFound, LF("No encuentro el programa «%@». Instálalo o escribe su ruta completa.", command))
        }
        let process = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = program; process.arguments = arguments; process.environment = environment
        process.currentDirectoryURL = folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
        let (chunks, output) = AsyncStream<Data>.makeStream(), (exit, exited) = AsyncStream<Void>.makeStream(), hasEnded = Locked(false)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; output.finish() } else { output.yield(data) }
        }
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { log.append(data) }
        }
        process.terminationHandler = { _ in hasEnded.withLock { $0 = true }; exited.finish() }
        guard let input = LineWriter(stdin.fileHandleForWriting) else { throw AsterError(.internalError, L("No he podido preparar el servidor.")) }
        do { try process.run() } catch { input.close(); throw AsterError(.notFound, LF("No he podido abrir «%@». Comprueba que es un programa y que tienes permiso.", command)) }
        // Only the writer keeps the program's input open: closing it is how the program learns to finish.
        try? stdin.fileHandleForWriting.close()
        pid = process.processIdentifier; self.input = input; self.hasEnded = hasEnded; self.log = log; self.receive = receive
        ended = Task { for await _ in exit {} }
        Task { [weak self] in
            var buffer: [UInt8] = []
            for await chunk in chunks {
                var start = chunk.startIndex
                while let end = chunk[start...].firstIndex(of: 10) {
                    buffer += chunk[start..<end]; start = chunk.index(after: end)
                    if let message = try? JSONValue(parsing: Data(buffer)) { await self?.handle(message) }
                    buffer.removeAll(keepingCapacity: true)
                }
                buffer += chunk[start...]
                if buffer.count > Self.lineLimit { break }
            }
            await self?.finish()
        }
    }
    deinit { if !hasEnded.current { input.close(); Self.signal(pid, SIGTERM) } }

    var isOpen: Bool { open }
    func exchange(_ request: MCPRequest, receive: @escaping MCPReceive) async throws -> JSONValue {
        let id = request.id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard open else { continuation.resume(throwing: MCPChannelError.ended); return }
                waiting[id] = Waiter(continuation: continuation, receive: receive)
                input.write(request.message.data())
            }
        } onCancel: { Task { await self.abandon(id) } }
    }
    func send(_ message: JSONValue, version: String?) { if open { input.write(message.data()) } }

    private func handle(_ message: JSONValue) async {
        if message["method"] == nil {
            guard let id = message["id"]?.int, let waiter = waiting.removeValue(forKey: id) else { return }
            waiter.continuation.resume(returning: message)
        } else if let token = message.at("params", "progressToken")?.int, let waiter = waiting[token] { await waiter.receive(message) } else { await receive(message) }
    }
    private func abandon(_ id: Int) { waiting.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError()) }
    private func finish() {
        open = false
        let left = waiting
        waiting = [:]
        for waiter in left.values { waiter.continuation.resume(throwing: MCPChannelError.ended) }
    }

    /// Asks it to finish, then insists: input closed, SIGTERM, SIGKILL.
    func close() async {
        finish(); input.close()
        let ended = ended
        for signal in [SIGTERM, SIGKILL] {
            do { try await abandonable(timeout: 2) { await ended.value }; return } catch { if hasEnded.current { return }; Self.signal(pid, signal) }
        }
    }
    /// The whole group when the program leads one, because launchers such as npx start others.
    private static func signal(_ pid: pid_t, _ signal: Int32) { _ = kill(getpgid(pid) == pid ? -pid : pid, signal) }
}

/// Writes lines in order from its own queue: a program that stops reading must not block Aster.
private final class LineWriter: Sendable {
    private let queue = DispatchQueue(label: "aster.mcp.input")
    private let descriptor: Locked<Int32>

    init?(_ handle: FileHandle) {
        // A copy of our own that other programs started meanwhile do not inherit.
        let copy = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { return nil }
        // Writing to a program that ended must be an error, not the end of Aster.
        #if canImport(Darwin)
        _ = fcntl(copy, F_SETNOSIGPIPE, 1)
        #else
        _ = Glibc.signal(SIGPIPE, SIG_IGN)
        #endif
        descriptor = Locked(copy)
    }
    func write(_ line: Data) {
        queue.async { [descriptor] in
            let target = descriptor.current
            guard target >= 0 else { return }
            (line + [10]).withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let count = systemWrite(target, bytes.baseAddress?.advanced(by: sent), bytes.count - sent)
                    if count > 0 { sent += count } else if errno != EINTR { return }
                }
            }
        }
    }
    func close() { queue.async { [descriptor] in descriptor.withLock { if $0 >= 0 { _ = systemClose($0); $0 = -1 } } } }
    deinit { close() }
}
private func systemWrite(_ descriptor: Int32, _ bytes: UnsafeRawPointer?, _ count: Int) -> Int { bytes.map { write(descriptor, $0, count) } ?? 0 }
private func systemClose(_ descriptor: Int32) -> Int32 { close(descriptor) }

/// The last words of a program, for the person to see why it fails.
final class ProcessLog: Sendable {
    private let bytes = Locked<[UInt8]>([])
    private static let limit = 8 << 10
    func append(_ data: Data) { bytes.withLock { $0 += data; if $0.count > Self.limit { $0.removeFirst($0.count - Self.limit) } } }
    var text: String { MCPText.clean(String(decoding: bytes.current, as: UTF8.self), limit: Self.limit) }
}

enum ProgramFinder {
    /// Places where people install programs and that an app opened from the Dock does not have in its PATH.
    private static let usual = ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.bun/bin", "~/.volta/bin", "~/.cargo/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    /// Only what a program needs to run, so keys in Aster's own environment do not reach it.
    static func environment(from current: [String: String] = ProcessInfo.processInfo.environment, adding values: [String: String]) -> [String: String] {
        var result = current.filter { ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TERM"].contains($0.key) }
        var folders: [String] = []
        for folder in (current["PATH"] ?? "").split(separator: ":").map(String.init) + usual.map({ ($0 as NSString).expandingTildeInPath }) where folder.hasPrefix("/") && !folders.contains(folder) { folders.append(folder) }
        result["PATH"] = folders.joined(separator: ":")
        return result.merging(values) { $1 }
    }
    static func find(_ command: String, path: String) -> URL? {
        let full = (command as NSString).expandingTildeInPath
        let candidates = full.hasPrefix("/") ? [full] : full.contains("/") ? [] : path.split(separator: ":").map { "\($0)/\(full)" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}
