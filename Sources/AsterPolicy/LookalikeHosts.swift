import Foundation

/// Recognises addresses made to be mistaken for another one: «pаypal.com» with a Cyrillic letter,
/// "paypa1.com", "paypal.com.pagos.example".
public enum LookalikeHosts {
    private static let brands = """
    apple icloud google gmail youtube microsoft outlook office live amazon paypal facebook instagram whatsapp netflix linkedin twitter github gitlab dropbox slack notion \
    openai chatgpt anthropic claude stripe visa mastercard bizum binance coinbase kraken revolut wise bbva santander caixabank bancosantander sabadell bancsabadell bankinter openbank unicaja \
    abanca ibercaja kutxabank ingdirect correos hacienda agenciatributaria seur dhl fedex telegram discord docusign adobe spotify booking airbnb
    """.split(separator: " ").map(String.init)
    private static let bySkeleton = Dictionary(brands.map { (skeleton($0), $0) }, uniquingKeysWith: { a, _ in a })
    private static let bait: Set<String> = ["login", "signin", "secure", "security", "verify", "verification", "account", "accounts", "support", "id", "update", "seguridad", "seguro", "verificar", "verificacion", "acceso", "cuenta", "soporte", "pago", "pagos", "banca", "cliente", "clientes", "aviso"]
    private static let sharedSuffixes: Set<String> = ["co", "com", "org", "net", "gob", "gov", "edu", "ac", "nom"]

    /// Letters that look the same become the same letter.
    private static func skeleton(_ text: String) -> String {
        var out: [UInt8] = []
        for byte in text.utf8 {
            let last = out.last
            switch byte {
            case UInt8(ascii: "0"): out.append(UInt8(ascii: "o"))
            case UInt8(ascii: "1"), UInt8(ascii: "i"): out.append(UInt8(ascii: "l"))
            case UInt8(ascii: "3"): out.append(UInt8(ascii: "e"))
            case UInt8(ascii: "4"): out.append(UInt8(ascii: "a"))
            case UInt8(ascii: "5"): out.append(UInt8(ascii: "s"))
            case UInt8(ascii: "n") where last == UInt8(ascii: "r"): out[out.count - 1] = UInt8(ascii: "m")
            case UInt8(ascii: "v") where last == UInt8(ascii: "v"): out[out.count - 1] = UInt8(ascii: "w")
            default: out.append(byte)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// What the host pretends to be, or nil when nothing looks wrong. `host` in lowercase ASCII.
    public static func imitated(by host: String) -> String? {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2, IPAddress(host) == nil else { return nil }
        for label in labels where label.hasPrefix("xn--") { if let shown = disguise(label) { return shown } }
        let shared = labels.count >= 3 && labels[labels.count - 1].count == 2 && sharedSuffixes.contains(labels[labels.count - 2])
        let own = labels.count - (shared ? 3 : 2), name = labels[own]
        let plain = name.hasPrefix("xn--") ? TextFold.words(Punycode.decode(String(name.dropFirst(4))) ?? "").joined() : name
        if let brand = bySkeleton[skeleton(plain)], brand != name { return brand }
        let parts = plain.split(separator: "-").map(String.init)
        if parts.count > 1, parts.contains(where: bait.contains), let brand = parts.lazy.compactMap({ bySkeleton[skeleton($0)] }).first { return brand }
        // "paypal.com" followed by the real domain.
        for i in 0..<own where ["com", "es", "org", "net"].contains(where: { labels[i + 1] == $0 || labels[i + 1].hasPrefix($0 + "-") }) {
            if let brand = bySkeleton[skeleton(labels[i])] { return brand }
        }
        return nil
    }

    /// The Latin reading of an international name that hides characters, mixes alphabets that look
    /// alike, or is written in another alphabet but reads entirely as Latin letters.
    private static func disguise(_ label: String) -> String? {
        guard let shown = Punycode.decode(String(label.dropFirst(4))) else { return label }
        var latin = false, other = false, hidden = false, readable = true
        for scalar in shown.unicodeScalars {
            let v = scalar.value
            if TextFold.isInvisible(v) { hidden = true }
            else if v < 128 { if v > 64 { latin = true } }
            else if TextFold.isOtherAlphabet(v) { other = true; if TextFold.letters(v) == 0 { readable = false } }
            else if v < 0x250 { latin = true }
        }
        return hidden || (latin && other) || (other && readable) ? TextFold.words(shown).joined() : nil
    }
}
