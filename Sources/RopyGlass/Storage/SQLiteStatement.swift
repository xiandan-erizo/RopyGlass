import Foundation
import SQLite3

enum SQLValue {
    case integer(Int64), real(Double), text(String?)
}

/// A statement never escapes its connection's synchronous read or write operation.
final class SQLiteStatement {
    private let handle: OpaquePointer
    private let connection: OpaquePointer

    init(_ connection: OpaquePointer, _ sql: String, _ values: [SQLValue] = []) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw Self.error(connection)
        }
        self.connection = connection
        self.handle = stmt
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .integer(let n): result = sqlite3_bind_int64(stmt, index, n)
            case .real(let n): result = sqlite3_bind_double(stmt, index, n)
            case .text(nil): result = sqlite3_bind_null(stmt, index)
            case .text(let text?):
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                result = sqlite3_bind_text(stmt, index, text, Int32(text.utf8.count), transient)
            }
            guard result == SQLITE_OK else { throw Self.error(connection) }
        }
    }

    deinit { sqlite3_finalize(handle) }

    static func error(_ db: OpaquePointer?) -> NSError {
        NSError(domain: "ClipDatabase", code: Int(sqlite3_errcode(db)),
                userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case SQLITE_INTERRUPT: throw CancellationError()
        default: throw Self.error(connection)
        }
    }

    func int(_ index: Int32) -> Int64 { sqlite3_column_int64(handle, index) }
    func double(_ index: Int32) -> Double { sqlite3_column_double(handle, index) }

    func text(_ index: Int32) -> String? {
        guard let raw = sqlite3_column_text(handle, index) else { return nil }
        let bytes = UnsafeBufferPointer(start: raw, count: Int(sqlite3_column_bytes(handle, index)))
        return String(decoding: bytes, as: UTF8.self)
    }

    func data(_ index: Int32) -> Data {
        guard let raw = sqlite3_column_blob(handle, index) else { return Data() }
        return Data(bytes: raw, count: Int(sqlite3_column_bytes(handle, index)))
    }
}
