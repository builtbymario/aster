import AsterKit
import Foundation

/// Checks RS256 signatures with a public key. Only public values pass through here, so it does not
/// need constant time; written here because the core has no Apple-only code and no dependencies.
struct RSAKey: Sendable {
    /// Little-endian limbs.
    private let modulus: [UInt32]
    private let exponent: UInt32
    private let inverse: UInt32
    private let size: Int

    /// 2048 to 8192 bits, as in a JSON Web Key.
    init?(modulus bytes: Data, exponent: Data) {
        let bytes = Data(bytes.drop { $0 == 0 }), exponent = exponent.drop { $0 == 0 }
        guard (256...1024).contains(bytes.count), bytes.count % 4 == 0, let last = bytes.last, last & 1 == 1, (1...4).contains(exponent.count) else { return nil }
        size = bytes.count
        modulus = Self.limbs(bytes)
        self.exponent = exponent.reduce(0) { $0 << 8 | UInt32($1) }
        guard self.exponent >= 3, self.exponent & 1 == 1 else { return nil }
        // Newton's method for the inverse of the lowest limb: each step doubles the correct bits.
        var inverse: UInt32 = 1
        for _ in 0..<5 { inverse = inverse &* (2 &- modulus[0] &* inverse) }
        self.inverse = 0 &- inverse
    }

    /// PKCS #1 v1.5 with SHA-256. Builds the only valid encoding and compares it whole, which leaves
    /// no room for the forgeries that lenient parsers accept.
    func verifies(_ signature: Data, of message: Data) -> Bool {
        guard signature.count == size else { return false }
        let base = Self.limbs(signature)
        guard Self.isLess(base, modulus) else { return false }
        let prefix: [UInt8] = [0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]
        let digest = prefix + SHA256.hash(message)
        let expected = [0x00, 0x01] + [UInt8](repeating: 0xff, count: size - digest.count - 3) + [0x00] + digest
        return power(base) == Self.limbs(Data(expected))
    }

    private func power(_ base: [UInt32]) -> [UInt32] {
        var square = [UInt32](repeating: 0, count: modulus.count)
        square[0] = 1
        for _ in 0..<(modulus.count * 64) { square = double(square) }
        let base = multiply(base, square)
        var result = base
        for bit in (0..<(UInt32.bitWidth - exponent.leadingZeroBitCount - 1)).reversed() {
            result = multiply(result, result)
            if exponent >> UInt32(bit) & 1 == 1 { result = multiply(result, base) }
        }
        var one = [UInt32](repeating: 0, count: modulus.count)
        one[0] = 1
        return multiply(result, one)
    }
    /// Montgomery's product: a·b·R⁻¹ mod n.
    private func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let count = modulus.count
        var sum = [UInt32](repeating: 0, count: count + 2)
        for i in 0..<count {
            var carry: UInt64 = 0
            for j in 0..<count {
                let value = UInt64(a[j]) * UInt64(b[i]) + UInt64(sum[j]) + carry
                sum[j] = UInt32(truncatingIfNeeded: value); carry = value >> 32
            }
            var top = UInt64(sum[count]) + carry
            sum[count] = UInt32(truncatingIfNeeded: top); sum[count + 1] = UInt32(top >> 32)
            let factor = UInt64(sum[0] &* inverse)
            carry = (UInt64(sum[0]) + factor * UInt64(modulus[0])) >> 32
            for j in 1..<count {
                let value = UInt64(sum[j]) + factor * UInt64(modulus[j]) + carry
                sum[j - 1] = UInt32(truncatingIfNeeded: value); carry = value >> 32
            }
            top = UInt64(sum[count]) + carry
            sum[count - 1] = UInt32(truncatingIfNeeded: top)
            sum[count] = sum[count + 1] &+ UInt32(top >> 32)
        }
        return reduced(Array(sum[..<count]), overflow: sum[count] != 0)
    }
    private func double(_ value: [UInt32]) -> [UInt32] {
        var result = value, carry: UInt32 = 0
        for index in result.indices { let next = result[index] >> 31; result[index] = result[index] << 1 | carry; carry = next }
        return reduced(result, overflow: carry != 0)
    }
    private func reduced(_ value: [UInt32], overflow: Bool) -> [UInt32] {
        guard overflow || !Self.isLess(value, modulus) else { return value }
        var result = value, borrow: Int64 = 0
        for index in result.indices {
            let difference = Int64(result[index]) - Int64(modulus[index]) - borrow
            result[index] = UInt32(truncatingIfNeeded: difference); borrow = difference < 0 ? 1 : 0
        }
        return result
    }
    private static func isLess(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for index in a.indices.reversed() where a[index] != b[index] { return a[index] < b[index] }
        return false
    }
    private static func limbs(_ bytes: Data) -> [UInt32] {
        let bytes = [UInt8](bytes)
        return stride(from: bytes.count, to: 0, by: -4).map { end in bytes[(end - 4)..<end].reduce(0) { $0 << 8 | UInt32($1) } }
    }
}
