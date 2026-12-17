import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
}

public struct SQLiteRow: Sendable, Equatable {
    public let values: [String: SQLiteValue]

    public init(values: [String: SQLiteValue]) {
        self.values = values
    }

    public func int64(_ column: String) -> Int64? {
        switch values[column] {
        case .integer(let v): v
        case .double(let d) where d.isFinite: Int64(d)
        case .text(let s): Int64(s)
        default: nil
        }
    }

    public func double(_ column: String) -> Double? {
        switch values[column] {
        case .double(let d): d
        case .integer(let v): Double(v)
        case .text(let s): Double(s)
        default: nil
        }
    }

    public func string(_ column: String) -> String? {
        switch values[column] {
        case .text(let s): s
        case .integer(let v): String(v)
        case .double(let d): String(d)
        default: nil
        }
    }
}

/// Short-lived read-only SQLite WAL reader. Never creates or mutates databases or holds long read locks.
public final class ReadOnlySQLiteDatabase {
    private var db: OpaquePointer?

    public init?(path: String, busyTimeoutMs: Int32 = 150) {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            if let handle { sqlite3_close_v2(handle) }
            return nil
        }
        sqlite3_busy_timeout(opened, busyTimeoutMs)
        self.db = opened
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    public func tableExists(_ name: String) -> Bool {
        let rows = query(
            "SELECT 1 AS present FROM sqlite_master WHERE type='table' AND name=? LIMIT 1;",
            bindings: [.text(name)]
        )
        return !rows.isEmpty
    }

    public func columnNames(of table: String) -> Set<String> {
        guard table.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              !table.isEmpty
        else { return [] }
        let rows = query("PRAGMA table_info(\"\(table)\");")
        var cols: Set<String> = []
        for row in rows {
            if let name = row.string("name"), !name.isEmpty {
                cols.insert(name)
            }
        }
        return cols
    }

    public func query(_ sql: String, bindings: [SQLiteValue] = []) -> [SQLiteRow] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        let prep = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prep == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        for (index, value) in bindings.enumerated() {
            let bindIndex = Int32(index + 1)
            switch value {
            case .null:
                sqlite3_bind_null(stmt, bindIndex)
            case .integer(let v):
                sqlite3_bind_int64(stmt, bindIndex, v)
            case .double(let d):
                sqlite3_bind_double(stmt, bindIndex, d)
            case .text(let s):
                _ = s.withCString { cStr in
                    sqlite3_bind_text(stmt, bindIndex, cStr, -1, sqliteTransient)
                }
            }
        }

        let colCount = sqlite3_column_count(stmt)
        var columnNames: [String] = []
        columnNames.reserveCapacity(Int(colCount))
        for col in 0..<colCount {
            if let rawName = sqlite3_column_name(stmt, col) {
                columnNames.append(String(cString: rawName))
            } else {
                columnNames.append("col_\(col)")
            }
        }

        var rows: [SQLiteRow] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                var dict: [String: SQLiteValue] = [:]
                dict.reserveCapacity(Int(colCount))
                for col in 0..<colCount {
                    let name = columnNames[Int(col)]
                    switch sqlite3_column_type(stmt, col) {
                    case SQLITE_NULL:
                        dict[name] = .null
                    case SQLITE_INTEGER:
                        dict[name] = .integer(sqlite3_column_int64(stmt, col))
                    case SQLITE_FLOAT:
                        dict[name] = .double(sqlite3_column_double(stmt, col))
                    case SQLITE_TEXT:
                        if let raw = sqlite3_column_text(stmt, col) {
                            dict[name] = .text(String(cString: raw))
                        } else {
                            dict[name] = .null
                        }
                    default:
                        dict[name] = .null
                    }
                }
                rows.append(SQLiteRow(values: dict))
            } else {
                break
            }
        }
        return rows
    }

    /// Returns the newest modification date across `<db>` and `<db>-wal` without opening SQLite.
    public static func latestModificationDate(forSQLiteFile url: URL) -> Date? {
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        let dbMod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let walMod = (try? walURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        switch (dbMod, walMod) {
        case (let a?, let b?): return max(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }
}
