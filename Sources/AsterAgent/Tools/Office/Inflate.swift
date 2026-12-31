import AsterKit
import Foundation

/// DEFLATE (RFC 1951) decompression with a hard limit on the output, so a zip bomb stops early.
struct Inflate {
    private var input: UnsafeBufferPointer<UInt8>
    private var position = 0
    private var bits: UInt64 = 0
    private var available = 0
    private var output: [UInt8] = []
    private let limit: Int

    static func decompress(_ data: ArraySlice<UInt8>, limit: Int, expected: Int) throws -> [UInt8] {
        try data.withUnsafeBufferPointer { buffer in
            var inflate = Inflate(input: buffer, limit: limit)
            inflate.output.reserveCapacity(min(max(expected, 0), limit))
            return try inflate.run()
        }
    }
    private init(input: UnsafeBufferPointer<UInt8>, limit: Int) { self.input = input; self.limit = limit }
    static var corrupt: AsterError { AsterError(.invalidInput, L("El archivo comprimido está dañado.")) }
    static var tooLarge: AsterError { AsterError(.invalidInput, L("El archivo ocupa demasiado al descomprimirlo. No lo he abierto.")) }

    /// Canonical Huffman codes: a direct table for short codes and the counting method for the long ones.
    private struct Codes {
        static let fast = 9
        var table = [UInt16](repeating: 0, count: 1 << fast)
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [UInt16] = []

        init(_ lengths: ArraySlice<UInt8>) throws {
            for length in lengths { counts[Int(length)] += 1 }
            counts[0] = 0
            var left = 1
            for length in 1...15 { left = left * 2 - counts[length]; if left < 0 { throw Inflate.corrupt } }
            var offsets = [Int](repeating: 0, count: 17), codes = [Int](repeating: 0, count: 17)
            for length in 1...15 { offsets[length + 1] = offsets[length] + counts[length]; codes[length + 1] = (codes[length] + counts[length]) << 1 }
            symbols = [UInt16](repeating: 0, count: lengths.count)
            for (symbol, length) in lengths.enumerated() where length != 0 {
                let size = Int(length)
                symbols[offsets[size]] = UInt16(symbol); offsets[size] += 1
                let code = codes[size]; codes[size] += 1
                guard size <= Self.fast else { continue }
                var reversed = 0
                for bit in 0..<size where code & (1 << bit) != 0 { reversed |= 1 << (size - 1 - bit) }
                for index in stride(from: reversed, to: 1 << Self.fast, by: 1 << size) { table[index] = UInt16(symbol << 4 | size) }
            }
        }
    }

    private mutating func fill() {
        while available <= 56, position < input.count { bits |= UInt64(input[position]) << UInt64(available); position += 1; available += 8 }
    }
    private mutating func take(_ count: Int) throws -> Int {
        if available < count { fill(); if available < count { throw Self.corrupt } }
        let value = Int(bits & ((1 << UInt64(count)) - 1))
        bits >>= UInt64(count); available -= count
        return value
    }
    private mutating func symbol(_ codes: borrowing Codes) throws -> Int {
        if available < 15 { fill() }
        let entry = Int(codes.table[Int(bits & UInt64((1 << Codes.fast) - 1))])
        if entry != 0 {
            let size = entry & 15
            guard size <= available else { throw Self.corrupt }
            bits >>= UInt64(size); available -= size
            return entry >> 4
        }
        var code = 0, first = 0, index = 0
        for length in 1...15 {
            guard length <= available else { throw Self.corrupt }
            code |= Int(bits >> UInt64(length - 1)) & 1
            let count = codes.counts[length]
            if code - count < first { bits >>= UInt64(length); available -= length; return Int(codes.symbols[index + code - first]) }
            index += count; first = (first + count) << 1; code <<= 1
        }
        throw Self.corrupt
    }

    private mutating func run() throws -> [UInt8] {
        var last = false
        while !last {
            last = try take(1) == 1
            switch try take(2) {
            case 0: try stored()
            case 1: try block(Self.fixedLiterals.get(), Self.fixedDistances.get())
            case 2: let (literals, distances) = try dynamicCodes(); try block(literals, distances)
            default: throw Self.corrupt
            }
        }
        return output
    }
    private mutating func stored() throws {
        _ = try take(available % 8)
        let length = try take(16), check = try take(16)
        guard length == ~check & 0xffff else { throw Self.corrupt }
        guard output.count + length <= limit else { throw Self.tooLarge }
        for _ in 0..<length { output.append(UInt8(try take(8))) }
    }
    private static let fixedLiterals = Result {
        var lengths = [UInt8](repeating: 8, count: 288)
        for symbol in 144..<256 { lengths[symbol] = 9 }
        for symbol in 256..<280 { lengths[symbol] = 7 }
        return try Codes(lengths[...])
    }
    private static let fixedDistances = Result { try Codes([UInt8](repeating: 5, count: 30)[...]) }

    private mutating func dynamicCodes() throws -> (Codes, Codes) {
        let literals = try take(5) + 257, distances = try take(5) + 1, lengths = try take(4) + 4
        guard literals <= 286, distances <= 30 else { throw Self.corrupt }
        var order = [UInt8](repeating: 0, count: 19)
        for index in 0..<lengths { order[[16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15][index]] = UInt8(try take(3)) }
        let codes = try Codes(order[...])
        var all: [UInt8] = []
        while all.count < literals + distances {
            let value = try symbol(codes)
            switch value {
            case 0..<16: all.append(UInt8(value))
            case 16:
                guard let previous = all.last else { throw Self.corrupt }
                all += [UInt8](repeating: previous, count: try take(2) + 3)
            case 17: all += [UInt8](repeating: 0, count: try take(3) + 3)
            default: all += [UInt8](repeating: 0, count: try take(7) + 11)
            }
        }
        guard all.count == literals + distances else { throw Self.corrupt }
        return (try Codes(all[..<literals]), try Codes(ArraySlice(Array(all[literals...]))))
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

    private mutating func block(_ literals: borrowing Codes, _ distances: borrowing Codes) throws {
        while true {
            let value = try symbol(literals)
            if value < 256 {
                guard output.count < limit else { throw Self.tooLarge }
                output.append(UInt8(value))
            } else if value == 256 { return } else {
                let index = value - 257
                guard index < Self.lengthBase.count else { throw Self.corrupt }
                let length = Self.lengthBase[index] + (try take(Self.lengthExtra[index]))
                let far = try symbol(distances)
                guard far < Self.distanceBase.count else { throw Self.corrupt }
                let distance = Self.distanceBase[far] + (try take(Self.distanceExtra[far]))
                guard distance <= output.count else { throw Self.corrupt }
                guard output.count + length <= limit else { throw Self.tooLarge }
                let start = output.count - distance
                for offset in 0..<length { output.append(output[start + offset]) }
            }
        }
    }
}
