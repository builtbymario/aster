import Foundation

/// A pattern where `*` stands for any run of characters. Company lists are sets of these, and
/// merging two lists must give exactly the names both allow, so the set operations are exact.
struct Glob: Hashable, Comparable, Sendable {
    /// UTF-8 bytes with `any` for each star; never two stars in a row.
    let bytes: [UInt8]
    /// 0xFF and 0xFE never appear in UTF-8, so they can mark a star and "some character nobody wrote".
    private static let any: UInt8 = 0xFF, fresh: UInt8 = 0xFE

    init(_ text: String) { self.init(raw: text.utf8.map { $0 == UInt8(ascii: "*") ? Self.any : $0 }) }
    private init(raw: [UInt8]) {
        var out: [UInt8] = []
        for byte in raw where !(byte == Self.any && out.last == Self.any) { out.append(byte) }
        bytes = out
    }
    var text: String { String(decoding: bytes.map { $0 == Self.any ? UInt8(ascii: "*") : $0 }, as: UTF8.self) }
    var hasStar: Bool { bytes.contains(Self.any) }
    static func < (a: Self, b: Self) -> Bool { a.bytes.lexicographicallyPrecedes(b.bytes) }

    func matches(_ text: String) -> Bool { var text = text; return text.withUTF8 { matches($0) } }

    /// Greedy matching with one backtrack point: O(pattern × text) at worst, no recursion.
    func matches(_ text: some RandomAccessCollection<UInt8>) -> Bool {
        var t = text.startIndex, p = 0, star = -1, mark = text.startIndex
        while t != text.endIndex {
            if p < bytes.count, bytes[p] == Self.any { star = p; mark = t; p += 1 }
            else if p < bytes.count, bytes[p] == text[t] { p += 1; t = text.index(after: t) }
            else if star >= 0 { p = star + 1; mark = text.index(after: mark); t = mark }
            else { return false }
        }
        while p < bytes.count, bytes[p] == Self.any { p += 1 }
        return p == bytes.count
    }

    /// Everything `other` matches, this matches too. Exact: a star in `other` is replaced by a
    /// character no pattern contains, which only a star here can match.
    func covers(_ other: Glob) -> Bool { matches(other.bytes.map { $0 == Self.any ? Self.fresh : $0 }) }

    /// The patterns that together match exactly what both match. `budget` bounds the work on absurd
    /// patterns; running out returns fewer patterns, which only makes the policy stricter.
    static func intersection(_ a: Glob, _ b: Glob, budget: inout Int) -> Set<Glob> {
        if a.covers(b) { return [b] }
        if b.covers(a) { return [a] }
        var found: Set<Glob> = []
        var prefix: [UInt8] = []
        func walk(_ i: Int, _ j: Int) {
            guard budget > 0 else { return }
            budget -= 1
            let x = i < a.bytes.count ? a.bytes[i] : nil, y = j < b.bytes.count ? b.bytes[j] : nil
            func step(_ byte: UInt8?, _ i: Int, _ j: Int) {
                if let byte { prefix.append(byte) }
                walk(i, j)
                if byte != nil { prefix.removeLast() }
            }
            switch (x == any, y == any) {
            case (true, true): step(any, i + 1, j); step(any, i, j + 1)
            case (true, false): step(nil, i + 1, j); if let y { step(y, i, j + 1) }
            case (false, true): step(nil, i, j + 1); if let x { step(x, i + 1, j) }
            case (false, false):
                if x == nil && y == nil { found.insert(Glob(raw: prefix)) } else if let x, x == y { step(x, i + 1, j + 1) }
            }
        }
        walk(0, 0)
        return found
    }

    /// Drops patterns another one already covers. The result is the only minimal list for that set
    /// of names, so equal sets give equal lists whatever the order they were merged in.
    static func minimal(_ globs: some Sequence<Glob>) -> [Glob] {
        let unique = Array(Set(globs))
        return unique.filter { g in !unique.contains { $0 != g && $0.covers(g) } }.sorted()
    }

    static func intersection(_ a: [Glob], _ b: [Glob]) -> [Glob] {
        var out: Set<Glob> = [], budget = 200_000
        for x in a { for y in b { out.formUnion(intersection(x, y, budget: &budget)) } }
        return minimal(out)
    }
}

extension Collection<Glob> {
    func matches(_ text: String) -> Bool { contains { $0.matches(text) } }
}

/// Host lists as an administrator writes them:
/// `empresa.com` is the host and all its subdomains, `=empresa.com` only that host, and anything
/// with `*` is matched as written (`*.empresa.com` is only the subdomains).
enum HostPattern {
    static func globs(_ pattern: String) -> [Glob] {
        var text = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Administrators often paste an address instead of a host.
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        text = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        let exact = text.hasPrefix("=")
        if exact { text.removeFirst() }
        while text.hasPrefix(".") { text.removeFirst() }
        while text.hasSuffix(".") { text.removeLast() }
        if !text.hasPrefix("["), text.filter({ $0 == ":" }).count == 1 { text = String(text.prefix { $0 != ":" }) }
        guard !text.isEmpty else { return [] }
        text = Punycode.asciiHost(text) ?? text
        return exact || text.contains("*") ? [Glob(text)] : [Glob(text), Glob("*." + text)]
    }
    static func globs(_ patterns: [String]) -> [Glob] { Glob.minimal(patterns.flatMap(globs)) }
    /// Back to the way an administrator writes it.
    static func texts(_ globs: [Glob]) -> [String] {
        let all = Set(globs)
        return globs.compactMap { glob -> String? in
            let text = glob.text
            if text.hasPrefix("*."), all.contains(Glob(String(text.dropFirst(2)))), !text.dropFirst(2).contains("*") { return nil }
            if glob.hasStar { return text }
            return all.contains { $0.covers(Glob("*." + text)) } ? text : "=" + text
        }.sorted()
    }
}
