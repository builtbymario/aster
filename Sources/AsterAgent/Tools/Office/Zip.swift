import AsterKit
import Foundation

/// Just enough ZIP for office files: reading stored and deflated entries, writing stored ones.
struct ZipArchive {
    private struct Entry { var method: Int; var compressed: Int; var size: Int; var crc: UInt32; var data: Range<Int> }
    private let bytes: [UInt8]
    private let entries: [String: Entry]
    /// What may still be decompressed from this archive, shared by all its entries.
    private var budget: Int

    var names: [String] { entries.keys.sorted() }

    init(_ data: Data, budget: Int = 256 << 20) throws {
        bytes = [UInt8](data); self.budget = budget
        let failure = AsterError(.invalidInput, L("No es un archivo de Office válido o está dañado."))
        let bytes = bytes
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 65_557), by: -1).first(where: { u32($0) == 0x0605_4b50 }) else { throw failure }
        let count = u16(end + 10)
        var cursor = u32(end + 16)
        guard count <= 10_000, cursor <= end else { throw failure }
        var found: [String: Entry] = [:], ranges: [Range<Int>] = []
        for _ in 0..<count {
            guard cursor + 46 <= end, u32(cursor) == 0x0201_4b50 else { throw failure }
            let flags = u16(cursor + 8), method = u16(cursor + 10), compressed = u32(cursor + 20), size = u32(cursor + 24)
            let nameLength = u16(cursor + 28), header = u32(cursor + 42), next = cursor + 46 + nameLength + u16(cursor + 30) + u16(cursor + 32)
            guard next <= end, header + 30 <= end, u32(header) == 0x0403_4b50 else { throw failure }
            guard flags & 1 == 0 else { throw AsterError(.unsupported, L("El archivo está protegido con contraseña. Guárdalo sin contraseña y vuelve a intentarlo.")) }
            let start = header + 30 + u16(header + 26) + u16(header + 28)
            guard start + compressed <= end else { throw failure }
            let name = String(decoding: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], as: UTF8.self)
            found[name] = Entry(method: method, compressed: compressed, size: size, crc: UInt32(u32(cursor + 16)), data: start..<(start + compressed))
            ranges.append(header..<(start + compressed)); cursor = next
        }
        // Entries that share bytes are how small archives expand to terabytes; no real program writes them.
        ranges.sort { $0.lowerBound < $1.lowerBound }
        for (first, second) in zip(ranges, ranges.dropFirst()) where first.upperBound > second.lowerBound { throw failure }
        entries = found
    }

    func contains(_ name: String) -> Bool { entries[name] != nil }
    /// The entry's bytes, or nil when it is not there.
    mutating func read(_ name: String) throws -> [UInt8]? {
        guard let entry = entries[name] else { return nil }
        guard entry.size <= budget else { throw Inflate.tooLarge }
        let result: [UInt8]
        switch entry.method {
        case 0: result = Array(bytes[entry.data])
        case 8: result = try Inflate.decompress(bytes[entry.data], limit: budget, expected: entry.size)
        default: throw AsterError(.unsupported, L("El archivo usa una compresión que Aster no conoce."))
        }
        budget -= result.count
        guard budget >= 0 else { throw Inflate.tooLarge }
        guard result.count == entry.size, CRC32.checksum(result) == entry.crc else { throw Inflate.corrupt }
        return result
    }
    mutating func text(_ name: String) throws -> String? { try read(name).map { String(decoding: $0, as: UTF8.self) } }

    static func write(_ files: [(name: String, text: String)]) -> Data {
        var data = Data(), directory = Data()
        func put(_ value: Int, _ size: Int, _ target: inout Data) { for shift in 0..<size { target.append(UInt8(truncatingIfNeeded: value >> (shift * 8))) } }
        for file in files {
            let content = Array(file.text.utf8), name = Array(file.name.utf8), offset = data.count
            // Version 2.0, UTF-8 names, stored, and a fixed date so equal content gives equal bytes.
            var common = Data()
            put(20, 2, &common); put(0x0800, 2, &common); put(0, 2, &common); put(0, 2, &common); put(0x21, 2, &common)
            put(Int(CRC32.checksum(content)), 4, &common); put(content.count, 4, &common); put(content.count, 4, &common); put(name.count, 2, &common); put(0, 2, &common)
            put(0x0403_4b50, 4, &data); data.append(common); data.append(contentsOf: name); data.append(contentsOf: content)
            put(0x0201_4b50, 4, &directory); put(20, 2, &directory); directory.append(common)
            put(0, 2, &directory); put(0, 2, &directory); put(0, 2, &directory); put(0, 4, &directory); put(offset, 4, &directory); directory.append(contentsOf: name)
        }
        let start = data.count
        data.append(directory)
        put(0x0605_4b50, 4, &data); put(0, 4, &data); put(files.count, 2, &data); put(files.count, 2, &data)
        put(directory.count, 4, &data); put(start, 4, &data); put(0, 2, &data)
        return data
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xedb8_8320 ^ (value >> 1) : value >> 1 } }
    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            ~bytes.reduce(UInt32.max) { table[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
        }
    }
}
