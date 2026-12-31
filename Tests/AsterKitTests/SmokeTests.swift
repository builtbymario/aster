import AsterKit
import Foundation
import Testing

@Suite struct HashTests {
    @Test func knownVectors() {
        #expect(SHA256.hex("".utf8) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hex("abc".utf8) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(SHA256.hex([UInt8](repeating: 97, count: 1000)) == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
        #expect(SHA256.hmac(key: "key".utf8, "The quick brown fox jumps over the lazy dog".utf8).hexString == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
    }
}

@Suite struct BenchmarkTests {
    @Test func percentiles() {
        let r = BenchmarkResult(name: "x", milliseconds: (1...100).map(Double.init), budgetMS: 95)
        #expect(r.medianMS == 50); #expect(r.p95MS == 95); #expect(r.passed)
        #expect(BenchmarkResult(name: "empty", milliseconds: []).p95MS == 0)
    }
}

@Suite struct LocalizationTests {
    @Test func placeholdersFillInOrder() {
        #expect(LF("%@ de %@", "1", "3") == "1 de 3")
        #expect(LF("sin huecos", "x") == "sin huecos")
    }
}
