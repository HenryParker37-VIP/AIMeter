import Foundation
import CSQLite

public struct SQLiteError: Error, CustomStringConvertible {
    public var code: Int32
    public var message: String
    public var description: String { "SQLite error \(code): \(message)" }
}

/// Minimal SQLite wrapper. Not thread-safe by design: the owner confines it to one serial queue.
public final class SQLiteDB {
    private(set) var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String, readOnly: Bool = false) throws {
        var db: OpaquePointer?
        let flags = readOnly ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX) : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX)
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw SQLiteError(code: rc, message: msg)
        }
        handle = db
        sqlite3_busy_timeout(db, 3000)
    }

    deinit { sqlite3_close(handle) }

    public func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg)
        }
    }

    public func prepare(_ sql: String) throws -> Statement {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let s = stmt else {
            throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)))
        }
        return Statement(stmt: s, db: self)
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let v = try body()
            try exec("COMMIT")
            return v
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    public var changes: Int { Int(sqlite3_changes(handle)) }

    public final class Statement {
        let stmt: OpaquePointer
        unowned let db: SQLiteDB

        init(stmt: OpaquePointer, db: SQLiteDB) { self.stmt = stmt; self.db = db }
        deinit { sqlite3_finalize(stmt) }

        @discardableResult
        public func bind(_ values: [Any?]) -> Statement {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            for (i, v) in values.enumerated() {
                let idx = Int32(i + 1)
                switch v {
                case nil: sqlite3_bind_null(stmt, idx)
                case let x as Int: sqlite3_bind_int64(stmt, idx, Int64(x))
                case let x as Int64: sqlite3_bind_int64(stmt, idx, x)
                case let x as Bool: sqlite3_bind_int64(stmt, idx, x ? 1 : 0)
                case let x as Double: sqlite3_bind_double(stmt, idx, x)
                case let x as String: sqlite3_bind_text(stmt, idx, x, -1, SQLiteDB.transient)
                default: sqlite3_bind_text(stmt, idx, String(describing: v!), -1, SQLiteDB.transient)
                }
            }
            return self
        }

        /// Runs a statement that returns no rows.
        public func run() throws {
            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
                throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(db.handle)))
            }
            sqlite3_reset(stmt)
        }

        public func rows(_ each: (Row) throws -> Void) throws {
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW { try each(Row(stmt: stmt)) }
                else if rc == SQLITE_DONE { break }
                else { throw SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(db.handle))) }
            }
            sqlite3_reset(stmt)
        }
    }

    public struct Row {
        let stmt: OpaquePointer
        public func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(stmt, i)) }
        public func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        public func string(_ i: Int32) -> String? {
            guard sqlite3_column_type(stmt, i) != SQLITE_NULL, let c = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: c)
        }
        public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
    }
}
