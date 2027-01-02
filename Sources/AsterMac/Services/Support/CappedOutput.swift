import AsterKit

/// The first and last part of a long output: the beginning says what it is and the end how it went.
struct CappedOutput: Sendable {
    private let half: Int
    private var head: [UInt8] = []
    private var tail: [UInt8] = []
    private(set) var omitted = 0
    init(limit: Int) { half = max(1, limit / 2) }

    mutating func append(_ bytes: ArraySlice<UInt8>) {
        let room = half - head.count
        head += bytes.prefix(room)
        tail += bytes.dropFirst(room)
        // Trimmed only when it doubles, so a long output is not copied on every read.
        if tail.count > half * 2 { trim() }
    }
    private mutating func trim() { let extra = tail.count - half; if extra > 0 { tail.removeFirst(extra); omitted += extra } }
    var text: String {
        mutating get {
            trim()
            let start = String(decoding: head, as: UTF8.self), end = String(decoding: tail, as: UTF8.self)
            return omitted == 0 ? String(decoding: head + tail, as: UTF8.self) : start + "\n" + LF("[… %@ bytes omitidos …]", String(omitted)) + "\n" + end
        }
    }
}
