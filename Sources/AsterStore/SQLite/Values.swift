import CSQLite
import Foundation

/// A Swift value that can be bound to a statement.
protocol SQLBindable {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32
}
extension Int: SQLBindable { func bind(to s: OpaquePointer, at i: Int32) -> Int32 { sqlite3_bind_int64(s, i, Int64(self)) } }
extension Int64: SQLBindable { func bind(to s: OpaquePointer, at i: Int32) -> Int32 { sqlite3_bind_int64(s, i, self) } }
extension Bool: SQLBindable { func bind(to s: OpaquePointer, at i: Int32) -> Int32 { sqlite3_bind_int(s, i, self ? 1 : 0) } }
extension Double: SQLBindable { func bind(to s: OpaquePointer, at i: Int32) -> Int32 { sqlite3_bind_double(s, i, self) } }
/// Seconds since 2001, exactly as `Date` stores them, so a date reads back identical.
extension Date: SQLBindable { func bind(to s: OpaquePointer, at i: Int32) -> Int32 { sqlite3_bind_double(s, i, timeIntervalSinceReferenceDate) } }
extension String: SQLBindable {
    func bind(to s: OpaquePointer, at i: Int32) -> Int32 {
        var copy = self
        return copy.withUTF8 { bytes in
            // A nil pointer would bind NULL instead of an empty text.
            guard let base = bytes.baseAddress else { return aster_bind_text(s, i, "", 0) }
            return base.withMemoryRebound(to: CChar.self, capacity: bytes.count) { aster_bind_text(s, i, $0, UInt64(bytes.count)) }
        }
    }
}
extension Data: SQLBindable {
    func bind(to s: OpaquePointer, at i: Int32) -> Int32 {
        withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return sqlite3_bind_zeroblob(s, i, 0) }
            return aster_bind_blob(s, i, base, UInt64(bytes.count))
        }
    }
}
extension UUID: SQLBindable {
    func bind(to s: OpaquePointer, at i: Int32) -> Int32 { withUnsafeBytes(of: uuid) { aster_bind_blob(s, i, $0.baseAddress, 16) } }
}

/// The current row of a running statement. Only valid inside the closure that receives it.
struct Row {
    let statement: OpaquePointer

    func isNull(_ i: Int32) -> Bool { sqlite3_column_type(statement, i) == SQLITE_NULL }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(statement, i)) }
    func bool(_ i: Int32) -> Bool { sqlite3_column_int(statement, i) != 0 }
    func double(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
    func date(_ i: Int32) -> Date { Date(timeIntervalSinceReferenceDate: double(i)) }
    func text(_ i: Int32) -> String {
        guard let start = sqlite3_column_text(statement, i) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(statement, i))), as: UTF8.self)
    }
    func data(_ i: Int32) -> Data {
        guard let start = sqlite3_column_blob(statement, i) else { return Data() }
        return Data(bytes: start, count: Int(sqlite3_column_bytes(statement, i)))
    }
    /// nil when the value is not 16 bytes long.
    func uuid(_ i: Int32) -> UUID? {
        guard let start = sqlite3_column_blob(statement, i), sqlite3_column_bytes(statement, i) == 16 else { return nil }
        return UUID(uuid: start.loadUnaligned(as: uuid_t.self))
    }
    func optional<T>(_ i: Int32, _ read: (Int32) -> T) -> T? { isNull(i) ? nil : read(i) }
}

/// A column copied to another statement as it is, whatever its type.
struct RawColumn: SQLBindable {
    var row: Row
    var index: Int32
    func bind(to s: OpaquePointer, at i: Int32) -> Int32 { sqlite3_bind_value(s, i, sqlite3_column_value(row.statement, index)) }
}
