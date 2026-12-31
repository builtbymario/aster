import Foundation

/// RFC 3492, enough to compare international host names and to show what an `xn--` name hides.
enum Punycode {
    private static func adapt(_ delta: Int, _ points: Int, _ first: Bool) -> Int {
        var delta = first ? delta / 700 : delta / 2, k = 0
        delta += delta / points
        while delta > 455 { delta /= 35; k += 36 }
        return k + 36 * delta / (delta + 38)
    }
    private static func digit(_ value: Int) -> UInt8 { UInt8(value < 26 ? value + 97 : value + 22) }

    static func encode(_ label: String) -> String? {
        let scalars = label.unicodeScalars.map { Int($0.value) }
        guard scalars.count < 256 else { return nil }
        var out = scalars.filter { $0 < 128 }.map { UInt8($0) }
        let basic = out.count
        var handled = basic, n = 128, delta = 0, bias = 72
        if basic > 0 { out.append(UInt8(ascii: "-")) }
        while handled < scalars.count {
            guard let next = scalars.filter({ $0 >= n }).min() else { return nil }
            delta += (next - n) * (handled + 1); n = next
            for scalar in scalars {
                if scalar < n { delta += 1 }
                guard scalar == n else { continue }
                var q = delta, k = 36
                while true {
                    let t = k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias
                    if q < t { break }
                    out.append(digit(t + (q - t) % (36 - t))); q = (q - t) / (36 - t); k += 36
                }
                out.append(digit(q))
                bias = adapt(delta, handled + 1, handled == basic); delta = 0; handled += 1
            }
            delta += 1; n += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func decode(_ label: String) -> String? {
        let bytes = Array(label.utf8)
        guard bytes.count < 256 else { return nil }
        let split = bytes.lastIndex(of: UInt8(ascii: "-"))
        var out = split.map { bytes[..<$0].map { UInt32($0) } } ?? []
        var n = 128, i = 0, bias = 72, position = split.map { $0 + 1 } ?? 0
        while position < bytes.count {
            let start = i; var w = 1, k = 36
            while true {
                guard position < bytes.count else { return nil }
                let byte = bytes[position]; position += 1
                let value: Int
                switch byte {
                case 97...122: value = Int(byte) - 97
                case 65...90: value = Int(byte) - 65
                case 48...57: value = Int(byte) - 22
                default: return nil
                }
                i += value * w
                guard i < 1 << 40 else { return nil }
                let t = k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias
                if value < t { break }
                w *= 36 - t; k += 36
                guard w < 1 << 40 else { return nil }
            }
            bias = adapt(i - start, out.count + 1, start == 0)
            n += i / (out.count + 1); i %= out.count + 1
            guard n <= 0x10FFFF else { return nil }
            out.insert(UInt32(n), at: i); i += 1
        }
        var text = ""
        for value in out { guard let scalar = Unicode.Scalar(value) else { return nil }; text.unicodeScalars.append(scalar) }
        return text
    }

    /// Lowercase ASCII form of a host; nil when a label cannot be encoded. `*` passes through.
    static func asciiHost(_ host: String) -> String? {
        if host.utf8.allSatisfy({ $0 < 128 }) { return host.lowercased() }
        var labels: [String] = []
        // Browsers map full-width letters and the ideographic full stops before looking a name up.
        let mapped = host.precomposedStringWithCompatibilityMapping.lowercased().precomposedStringWithCompatibilityMapping
        for label in mapped.split(omittingEmptySubsequences: false, whereSeparator: { ".。．｡".contains($0) }) {
            let visible = String(String.UnicodeScalarView(label.unicodeScalars.filter { !TextFold.isInvisible($0.value) }))
            if visible.utf8.allSatisfy({ $0 < 128 }) { labels.append(visible); continue }
            guard let encoded = encode(visible) else { return nil }
            labels.append("xn--" + encoded)
        }
        return labels.joined(separator: ".")
    }
}
