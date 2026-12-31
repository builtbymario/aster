import AsterKit
import Foundation

/// One event as it was recorded.
public struct AuditEntry: Sendable, Hashable, Identifiable {
    /// 1, 2, 3… with no gaps.
    public var sequence: Int
    public var id: UUID
    public var event: AuditEvent
    /// SHA-256 of the previous entry's hash and this event.
    public var hash: [UInt8]
}

public struct AuditVerification: Sendable, Hashable {
    public struct Break: Sendable, Hashable {
        public enum Reason: String, Sendable { case changed, missing, checkpoint, end }
        /// The first entry that does not fit.
        public var sequence: Int
        public var reason: Reason
        /// For the person.
        public var message: String {
            switch reason {
            case .changed: LF("La entrada %@ se ha modificado después de registrarse.", String(sequence))
            case .missing: LF("Falta la entrada %@.", String(sequence))
            case .checkpoint: LF("El punto de control anterior a la entrada %@ se ha modificado.", String(sequence))
            case .end: LF("El final del registro, en la entrada %@, no coincide con lo último que se anotó.", String(sequence))
            }
        }
    }
    /// Entries read, up to the broken one.
    public var entries: Int
    public var broken: Break?
    /// The end of the chain is signed with this Mac's key, so rewriting the whole file also shows.
    public var isSealed: Bool
    public var isIntact: Bool { broken == nil }
}

/// The hashes of the audit chain. The encoding is part of the file format: changing it breaks every
/// existing chain.
enum AuditChain {
    static let genesis = [UInt8](repeating: 0, count: 32)

    /// Every text goes with its length, so no two different events share an encoding.
    static func hash(previous: [UInt8], sequence: Int, id: UUID, event: AuditEvent) -> [UInt8] {
        var bytes = Array("aster-audit-1".utf8) + previous
        append(UInt64(sequence), to: &bytes)
        withUnsafeBytes(of: id.uuid) { bytes.append(contentsOf: $0) }
        append(event.date.timeIntervalSinceReferenceDate.bitPattern, to: &bytes)
        for text in [event.action, event.actor, event.target, event.outcome] { append(text, to: &bytes) }
        append(UInt64(event.detail.count), to: &bytes)
        for (key, value) in event.detail.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) { append(key, to: &bytes); append(value, to: &bytes) }
        return SHA256.hash(bytes)
    }
    /// Signs a position of the chain: with the key when there is one, otherwise only as a checksum.
    static func seal(_ purpose: String, sequence: Int, hash: [UInt8], key: [UInt8]?) -> [UInt8] {
        var bytes = Array("aster-audit-\(purpose)".utf8)
        append(UInt64(sequence), to: &bytes)
        bytes += hash
        return key.map { SHA256.hmac(key: $0, bytes) } ?? SHA256.hash(bytes)
    }
    private static func append(_ number: UInt64, to bytes: inout [UInt8]) { withUnsafeBytes(of: number.bigEndian) { bytes.append(contentsOf: $0) } }
    private static func append(_ text: String, to bytes: inout [UInt8]) { append(UInt64(text.utf8.count), to: &bytes); bytes.append(contentsOf: text.utf8) }
}
