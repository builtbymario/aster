import Foundation

public struct ServerSentEvent: Sendable, Hashable {
    /// "message" when the server gives no name.
    public var name: String
    /// The data lines joined with `\n`.
    public var data: Data
    public var id: String?
    /// Reconnection delay in milliseconds, when this event sets it.
    public var retry: Int?
    public init(name: String = "message", data: Data, id: String? = nil, retry: Int? = nil) { self.name = name; self.data = data; self.id = id; self.retry = retry }
    public var text: String { String(decoding: data, as: UTF8.self) }
}

/// Incremental `text/event-stream` parser. Works on bytes, so chunks may end anywhere: inside a
/// character, a field or a CRLF. Lines inside one chunk are read in place, without copies.
public struct ServerSentEvents: Sendable {
    private let limit: Int
    /// The start of a line whose end has not arrived.
    private var partial: [UInt8] = []
    private var data: [UInt8] = []
    private var hasData = false
    private var name = "message"
    private var id: String?
    private var retry: Int?
    /// The last chunk ended in CR: an LF that opens the next one belongs to it.
    private var skipsLineFeed = false
    private var isFirstLine = true

    /// `limit`: the largest event accepted, in bytes.
    public init(limit: Int = 32 << 20) { self.limit = limit }

    public mutating func feed(_ chunk: Data, _ emit: (ServerSentEvent) throws -> Void) throws {
        try chunk.withUnsafeBytes { raw in
            try feed(raw.bindMemory(to: UInt8.self), emit)
        }
    }

    private mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>, _ emit: (ServerSentEvent) throws -> Void) throws {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        func find(_ byte: Int32, from: Int, to: Int) -> Int {
            guard from < to, let hit = memchr(base + from, byte, to - from) else { return to }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
        }
        let count = bytes.count
        var start = 0
        if skipsLineFeed { skipsLineFeed = false; if bytes[0] == 0x0A { start = 1 } }
        var lineFeed = -1
        while start < count {
            // Remember the next LF: a stream that ends lines with CR alone must not search for it again and again.
            if lineFeed < start { lineFeed = find(0x0A, from: start, to: count) }
            let end = find(0x0D, from: start, to: lineFeed)
            let piece = UnsafeBufferPointer(rebasing: bytes[start..<end])
            guard end < count else {
                try reserve(piece.count)
                partial.append(contentsOf: piece)
                return
            }
            if partial.isEmpty { try line(piece, emit) } else {
                try reserve(piece.count)
                partial.append(contentsOf: piece)
                let whole = partial
                partial.removeAll(keepingCapacity: whole.count < 65_536)
                try whole.withUnsafeBufferPointer { try line($0, emit) }
            }
            start = end + 1
            if bytes[end] == 0x0D {
                if start == count { skipsLineFeed = true } else if bytes[start] == 0x0A { start += 1 }
            }
        }
    }

    /// The end of the stream. The specification drops an event without its blank line, but several
    /// servers close right after the last one, so it is delivered.
    public mutating func finish(_ emit: (ServerSentEvent) throws -> Void) throws {
        if !partial.isEmpty {
            let whole = partial
            partial = []
            try whole.withUnsafeBufferPointer { try line($0, emit) }
        }
        try dispatch(emit)
    }

    private func reserve(_ more: Int) throws {
        if partial.count + data.count + more > limit { throw AsterError(.invalidResponse, L("El servidor envió un mensaje demasiado grande. Vuelve a intentarlo.")) }
    }

    private mutating func line(_ line: UnsafeBufferPointer<UInt8>, _ emit: (ServerSentEvent) throws -> Void) throws {
        var line = line
        if isFirstLine {
            isFirstLine = false
            if line.count >= 3, line[0] == 0xEF, line[1] == 0xBB, line[2] == 0xBF { line = UnsafeBufferPointer(rebasing: line[3...]) }
        }
        guard !line.isEmpty else { return try dispatch(emit) }
        let colon = line.firstIndex(of: UInt8(ascii: ":")) ?? line.count
        if colon == 0 { return }
        var valueStart = min(colon + 1, line.count)
        if valueStart < line.count, line[valueStart] == 0x20 { valueStart += 1 }
        let value = UnsafeBufferPointer(rebasing: line[valueStart...])
        switch colon {
        case 4 where line.starts(with: "data".utf8):
            try reserve(value.count)
            if hasData { data.append(0x0A) }
            hasData = true
            data.append(contentsOf: value)
        case 5 where line.starts(with: "event".utf8):
            // Streams repeat the same names: keep the string when it has not changed.
            if !name.utf8.elementsEqual(value) { name = String(decoding: value, as: UTF8.self) }
        case 2 where line.starts(with: "id".utf8):
            if !value.contains(0) { id = String(decoding: value, as: UTF8.self) }
        case 5 where line.starts(with: "retry".utf8):
            retry = Int(String(decoding: value, as: UTF8.self)).flatMap { $0 >= 0 ? $0 : nil }
        default: break
        }
        named = named || (colon == 5 && line[0] == UInt8(ascii: "e"))
    }
    /// Whether the event being read named itself; otherwise `name` is left from the previous one.
    private var named = false

    private mutating func dispatch(_ emit: (ServerSentEvent) throws -> Void) throws {
        defer { retry = nil; named = false }
        guard hasData else { return }
        let event = ServerSentEvent(name: named && !name.isEmpty ? name : "message", data: Data(data), id: id, retry: retry)
        data.removeAll(keepingCapacity: data.count < 65_536)
        hasData = false
        try emit(event)
    }
}

/// The events of a response body, in order.
public struct ServerSentEventSequence: AsyncSequence, Sendable {
    public typealias Element = ServerSentEvent
    let chunks: AsyncThrowingStream<Data, Error>
    let limit: Int
    public struct AsyncIterator: AsyncIteratorProtocol {
        var chunks: AsyncThrowingStream<Data, Error>.AsyncIterator
        var parser: ServerSentEvents
        var ready: [ServerSentEvent] = []
        var index = 0
        var ended = false
        public mutating func next() async throws -> ServerSentEvent? {
            while index == ready.count {
                if ended { return nil }
                ready.removeAll(keepingCapacity: true)
                index = 0
                if let chunk = try await chunks.next() { try parser.feed(chunk) { ready.append($0) } }
                else { ended = true; try parser.finish { ready.append($0) } }
            }
            defer { index += 1 }
            return ready[index]
        }
    }
    public func makeAsyncIterator() -> AsyncIterator { .init(chunks: chunks.makeAsyncIterator(), parser: ServerSentEvents(limit: limit)) }
}

extension AsyncThrowingStream where Element == Data, Failure == Error {
    /// Reads a `text/event-stream` body.
    public func serverSentEvents(limit: Int = 32 << 20) -> ServerSentEventSequence { .init(chunks: self, limit: limit) }
}
