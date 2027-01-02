import Foundation

/// An address split the way a browser does it, including the tricks: `https:\\host`, tabs inside,
/// full-width letters, a trailing dot. Two readers disagreeing about the host is how filters are fooled.
public struct WebAddress: Sendable, Hashable {
    /// Lowercase, without the colon.
    public let scheme: String
    /// Lowercase ASCII without trailing dot or brackets; empty when the scheme has no host.
    public let host: String
    public let port: Int?
    public let hasCredentials: Bool
    /// Path, query and fragment as written.
    public let rest: String
    /// Long or with a query: enough room to carry data out.
    public var carriesData: Bool { rest.contains("?") || rest.contains("#") || rest.utf8.count > 80 || host.utf8.count > 60 }

    public init?(_ text: String) {
        // Browsers drop tabs, line breaks and other control characters.
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })).trimmingCharacters(in: .whitespaces)
        guard clean.utf8.count <= 16_384, let colon = clean.firstIndex(of: ":"), let scheme = Self.scheme(clean[..<colon]) else { return nil }
        self.scheme = scheme
        var tail = clean[clean.index(after: colon)...]
        guard scheme == "http" || scheme == "https" || tail.hasPrefix("//") else {
            host = ""; port = nil; hasCredentials = false; rest = String(tail)
            return
        }
        tail = scheme == "file" ? tail.dropFirst(2) : tail.drop { $0 == "/" || $0 == "\\" }
        let end = tail.firstIndex { "/\\?#".contains($0) } ?? tail.endIndex
        var authority = tail[..<end]
        rest = String(tail[end...])
        if let at = authority.lastIndex(of: "@") { hasCredentials = true; authority = authority[authority.index(after: at)...] } else { hasCredentials = false }
        let bracketed = authority.hasPrefix("[")
        let nameEnd = bracketed ? authority.firstIndex(of: "]") : authority.lastIndex(of: ":") ?? authority.endIndex
        guard let nameEnd else { return nil }
        let after = authority[nameEnd...].dropFirst(bracketed ? 1 : 0)
        guard after.isEmpty || after.hasPrefix(":") else { return nil }
        if after.count > 1 { guard let value = Int(after.dropFirst()), (1...65535).contains(value) else { return nil }; port = value } else { port = nil }
        guard let decoded = String(authority[..<nameEnd].dropFirst(bracketed ? 1 : 0)).removingPercentEncoding, var name = Punycode.asciiHost(decoded) else { return nil }
        if name.hasSuffix(".") { name.removeLast() }
        if scheme == "file", name.isEmpty { host = ""; return }
        guard !name.isEmpty, name.utf8.count <= 253, !name.hasPrefix("."), !name.hasSuffix("."), !name.contains(".."), name.utf8.allSatisfy({ byte in
            switch byte {
            case 48...57, 97...122, UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"): true
            case UInt8(ascii: ":"), UInt8(ascii: "%"): bracketed
            default: false
            }
        }) else { return nil }
        host = name
    }

    private static func scheme(_ text: Substring) -> String? {
        var out: [UInt8] = []
        for scalar in text.unicodeScalars where !TextFold.isInvisible(scalar.value) {
            guard scalar.isASCII else { return nil }
            let byte = UInt8(scalar.value)
            switch byte {
            case 97...122: out.append(byte)
            case 65...90: out.append(byte + 32)
            case 48...57, UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."): if out.isEmpty { return nil }; out.append(byte)
            default: return nil
            }
        }
        return out.isEmpty ? nil : String(decoding: out, as: UTF8.self)
    }
}

/// A numeric address in any of the ways programs accept one.
public enum IPAddress: Sendable, Hashable {
    case v4(UInt32)
    case v6(high: UInt64, low: UInt64)

    public init?(_ text: String) {
        if text.contains(":") { self.init(v6: text) } else if let value = Self.v4(text) { self = .v4(value) } else { return nil }
    }

    /// Like `inet_aton`: 127.1, 2130706433, 0x7f.0.0.1 and 0177.0.0.1 are all this Mac.
    private static func v4(_ text: String) -> UInt32? {
        guard text.utf8.first.map({ $0 >= 48 && $0 <= 57 }) == true else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var values: [UInt64] = []
        for part in parts {
            let lower = part.lowercased(), value: UInt64?
            if lower.hasPrefix("0x") { value = lower.count == 2 ? 0 : UInt64(lower.dropFirst(2), radix: 16) }
            else if lower.hasPrefix("0"), lower.count > 1 { value = UInt64(lower, radix: 8) }
            else { value = UInt64(lower) }
            guard let value else { return nil }
            values.append(value)
        }
        let last = values.removeLast()
        guard values.allSatisfy({ $0 < 256 }), last < 1 << UInt64(8 * (4 - values.count)) else { return nil }
        return UInt32(values.enumerated().reduce(last) { $0 | $1.element << UInt64(24 - 8 * $1.offset) })
    }

    private init?(v6 text: String) {
        var body = String(text.prefix { $0 != "%" })
        if body.contains(".") {
            guard let colon = body.lastIndex(of: ":"), let tail = Self.v4(String(body[body.index(after: colon)...])) else { return nil }
            body = body[...colon] + String(tail >> 16, radix: 16) + ":" + String(tail & 0xFFFF, radix: 16)
        }
        func groups(_ text: Substring) -> [UInt64]? {
            if text.isEmpty { return [] }
            var out: [UInt64] = []
            for part in text.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(part.count), let value = UInt64(part, radix: 16) else { return nil }
                out.append(value)
            }
            return out
        }
        var all: [UInt64]
        if let gap = body.range(of: "::") {
            guard let head = groups(body[..<gap.lowerBound]), let tail = groups(body[gap.upperBound...]), head.count + tail.count < 8 else { return nil }
            all = head + Array(repeating: 0, count: 8 - head.count - tail.count) + tail
        } else { guard let whole = groups(body[...]), whole.count == 8 else { return nil }; all = whole }
        self = .v6(high: all[..<4].reduce(0) { $0 << 16 | $1 }, low: all[4...].reduce(0) { $0 << 16 | $1 })
    }

    /// Networks that are not the public internet (IANA special-purpose registries).
    private static let reserved: [(UInt32, UInt32)] = [
        (0x0000_0000, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8), (0xA9FE_0000, 16), (0xAC10_0000, 12), (0xC000_0000, 24), (0xC000_0200, 24),
        (0xC058_6300, 24), (0xC0A8_0000, 16), (0xC612_0000, 15), (0xC633_6400, 24), (0xCB00_7100, 24), (0xE000_0000, 4), (0xF000_0000, 4)
    ]
    public var isPublic: Bool {
        switch self {
        case .v4(let value): return !Self.reserved.contains { value >> (32 - $0.1) == $0.0 >> (32 - $0.1) }
        case .v6(let high, let low):
            // Addresses that carry an IPv4 one inside are as private as that one.
            if high == 0, low >> 32 == 0xFFFF { return IPAddress.v4(UInt32(truncatingIfNeeded: low)).isPublic }
            if high == 0x0064_FF9B_0000_0000, low >> 32 == 0 { return IPAddress.v4(UInt32(truncatingIfNeeded: low)).isPublic }
            if high >> 48 == 0x2002 { return IPAddress.v4(UInt32(truncatingIfNeeded: high >> 16)).isPublic }
            guard high >> 61 == 1 else { return false }
            return !(high >> 32 == 0x2001_0000 || high >> 32 == 0x2001_0DB8 || high >> 44 == 0x3FFF0)
        }
    }
}

/// A set of hosts where each one also stands for its subdomains. One pass over the name.
struct HostTable: Sendable {
    private let hashes: Set<UInt64>
    init(_ hosts: String) { hashes = Set(hosts.split(separator: " ").map { Vocabulary.hash($0.utf8.reversed()) }) }
    func contains(_ host: String) -> Bool {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in host.utf8.reversed() {
            if byte == UInt8(ascii: "."), hashes.contains(hash) { return true }
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return hashes.contains(hash)
    }
}
