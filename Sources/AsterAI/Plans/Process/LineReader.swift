import AsterKit
import Foundation
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Splits bytes into lines, whatever the size of the pieces they arrive in.
struct LineSplitter {
    let limit: Int
    private var partial = Data()
    init(limit: Int) { self.limit = limit }

    /// Throws when a line grows past the limit: a program that never ends a line would fill the memory.
    mutating func feed(_ bytes: UnsafeRawBufferPointer, _ emit: (Data) -> Void) throws {
        var rest = bytes[...]
        while let end = rest.firstIndex(of: 0x0A) {
            let piece = rest[rest.startIndex..<end]
            try reserve(piece.count)
            if partial.isEmpty { emit(Data(piece)) } else {
                partial.append(contentsOf: piece)
                emit(partial)
                partial = Data()
            }
            rest = rest[rest.index(after: end)...]
        }
        try reserve(rest.count)
        partial.append(contentsOf: rest)
    }
    /// What was left without a line end.
    mutating func finish(_ emit: (Data) -> Void) {
        if !partial.isEmpty { emit(partial); partial = Data() }
    }
    private func reserve(_ more: Int) throws {
        if partial.count + more > limit { throw AsterError(.invalidResponse, L("El programa ha enviado un mensaje demasiado grande.")) }
    }
}

enum PipeReader {
    /// Reads a pipe to its end on a thread of its own and closes it. `receive` may block: the pipe
    /// fills and the program at the other end waits, which is all the back-pressure needed.
    static func start(_ descriptor: Int32, name: String, receive: @escaping @Sendable (UnsafeRawBufferPointer) -> Bool, end: @escaping @Sendable () -> Void) {
        let thread = Thread {
            let size = 65_536
            let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
            defer { buffer.deallocate(); close(descriptor); end() }
            while true {
                let count = read(descriptor, buffer.baseAddress, size)
                if count < 0, errno == EINTR { continue }
                guard count > 0, receive(UnsafeRawBufferPointer(rebasing: buffer[..<count])) else { return }
            }
        }
        thread.name = name
        thread.start()
    }
}

/// The last lines a program wrote to its error output, to explain why it failed. Never logged as a whole:
/// some programs print addresses with codes in them.
final class ErrorTail: Sendable {
    private static let limit = 8192
    private let bytes = Locked(Data())
    func append(_ more: UnsafeRawBufferPointer) {
        bytes.withLock {
            $0.append(contentsOf: more.suffix(Self.limit))
            if $0.count > Self.limit { $0 = Data($0.suffix(Self.limit)) }
        }
    }
    /// Ends what was appended, when it came without its line end.
    func newline() { bytes.withLock { $0.append(0x0A) } }
    /// The last line with something in it, without colours or secrets, short enough for an error message.
    var lastLine: String? {
        let text = String(decoding: bytes.current, as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map { Self.clean(String($0)) }
        return lines.last { !$0.isEmpty }
    }
    private static func clean(_ line: String) -> String {
        var plain = line.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        // Anything long without spaces may be a token or a signed address.
        plain = plain.split(separator: " ").map { $0.count > 60 ? "…" : String($0) }.joined(separator: " ")
        return String(plain.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).prefix(200))
    }
}
