import Foundation
import SQLite3

/// One of Cursor's databases, opened so that nothing is ever written to it.
final class ReadOnlyDatabase {
    private var handle: OpaquePointer?

    /// Nil if the file does not exist or is not a database SQLite can read.
    init?(path: String) {
        guard FileManager.default.fileExists(atPath: path),
            sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK
        else {
            sqlite3_close(handle)
            return nil
        }
        // Cursor writes while it runs; a moment's wait beats failing on its lock.
        sqlite3_busy_timeout(handle, 1000)
    }

    deinit {
        sqlite3_close(handle)
    }

    /// The rows a query returns, each column as text, or nil for NULL. Blobs are read as UTF-8.
    func rows(_ sql: String, _ arguments: [String] = []) -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), argument, -1, transient)
        }
        var result: [[String?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let count = sqlite3_column_count(statement)
            result.append(
                (0..<count).map { column in
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_NULL: return nil
                    case SQLITE_BLOB:
                        guard let bytes = sqlite3_column_blob(statement, column) else { return "" }
                        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
                        return String(decoding: data, as: UTF8.self)
                    default:
                        return sqlite3_column_text(statement, column).map { String(cString: $0) }
                    }
                })
        }
        return result
    }

    /// A value of one of Cursor's key-value tables.
    func item(_ table: String, _ key: String) -> String? {
        rows("SELECT value FROM \(table) WHERE key = ?", [key]).first?.first ?? nil
    }
}
