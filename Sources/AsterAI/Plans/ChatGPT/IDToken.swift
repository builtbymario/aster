import AsterKit
import Foundation

/// Who signed in, from an ID token whose signature and claims have been checked.
struct IDToken: Sendable, Hashable {
    var subject: String
    var email: String?

    struct Expected: Sendable { var issuer: String; var audience: String; var nonce: String; var now: Date }
    /// Tolerance between clocks that OpenAI's guide allows.
    private static let tolerance: TimeInterval = 5

    init(_ token: String, keys: JSONValue, expected: Expected) throws {
        let failure = AsterError(.unauthorized, L("La respuesta de inicio de sesión de ChatGPT no se ha podido comprobar, así que no se ha guardado. Vuelve a intentarlo."))
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let header = Self.json(parts[0]), let claims = Self.json(parts[1]), let signature = Data(base64URL: parts[2]),
              // The algorithm is fixed: a token must not choose how it is checked.
              header["alg"] == "RS256", let key = Self.key(header["kid"]?.string, in: keys), key.verifies(signature, of: Data((parts[0] + "." + parts[1]).utf8)),
              claims["iss"]?.string == expected.issuer, claims["nonce"]?.string == expected.nonce,
              claims["aud"]?.string == expected.audience || claims["aud"]?.array?.contains(.string(expected.audience)) == true,
              let expires = claims["exp"]?.number, expires > expected.now.timeIntervalSince1970 - Self.tolerance,
              claims["iat"]?.number ?? 0 <= expected.now.timeIntervalSince1970 + Self.tolerance,
              let subject = claims["sub"]?.string, !subject.isEmpty else { throw failure }
        self.subject = subject
        email = claims["email"]?.string
    }
    private static func json(_ part: String) -> JSONValue? { Data(base64URL: part).flatMap { try? JSONValue(parsing: $0) } }
    private static func key(_ id: String?, in set: JSONValue) -> RSAKey? {
        let match = set["keys"]?.array?.first { $0["kty"] == "RSA" && $0["kid"]?.string == id && ($0["use"] == nil || $0["use"] == "sig") }
        guard let modulus = match?["n"]?.string.flatMap(Data.init(base64URL:)), let exponent = match?["e"]?.string.flatMap(Data.init(base64URL:)) else { return nil }
        return RSAKey(modulus: modulus, exponent: exponent)
    }
}
