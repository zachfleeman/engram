import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// Safe, zero-dependency Swift wrapper around macOS's built-in `libsqlite3` (with FTS5).
/// Designed to be owned exclusively by a single serialized actor (`DatabaseWriter`) or a dedicated reader (`DatabaseReader`).
public final class SQLiteConnection: @unchecked Sendable {
    public let path: String
    private var db: OpaquePointer?

    public init(path: String, readOnly: Bool = false) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags: Int32 = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX)

        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open SQLite database"
            if let handle { sqlite3_close(handle) }
            throw EngramError.database(code: rc, message: msg)
        }
        self.db = opened
        sqlite3_busy_timeout(opened, 5_000)

        if !readOnly {
            try execute("PRAGMA journal_mode = WAL;")
            try execute("PRAGMA synchronous = NORMAL;")
            try execute("PRAGMA foreign_keys = ON;")
            try execute("PRAGMA secure_delete = ON;")
            try execute("PRAGMA temp_store = MEMORY;")
        } else {
            try execute("PRAGMA query_only = ON;")
            try execute("PRAGMA foreign_keys = ON;")
        }
    }

    deinit {
        close()
    }

    public func close() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    /// Thread-safe interruption for cancelling an in-flight read query (e.g. superseded live search).
    public func interrupt() {
        if let db {
            sqlite3_interrupt(db)
        }
    }

    public func execute(_ sql: String) throws {
        guard let db else { throw EngramError.database(code: SQLITE_MISUSE, message: "Database closed") }
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errPtr { sqlite3_free(errPtr) }
            throw EngramError.database(code: rc, message: msg)
        }
    }

    @discardableResult
    public func inTransaction<T>(immediate: Bool = true, _ body: () throws -> T) throws -> T {
        try execute(immediate ? "BEGIN IMMEDIATE;" : "BEGIN DEFERRED;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    public func prepare(_ sql: String) throws -> SQLiteStatement {
        guard let db else { throw EngramError.database(code: SQLITE_MISUSE, message: "Database closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw EngramError.database(code: rc, message: "\(msg) [SQL: \(sql)]")
        }
        return SQLiteStatement(db: db, stmt: prepared)
    }

    @discardableResult
    public func run(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int {
        let stmt = try prepare(sql)
        try stmt.bind(bindings)
        try stmt.stepDone()
        return Int(sqlite3_changes(db))
    }

    public func query<T>(_ sql: String, bindings: [SQLiteValue] = [], map: (SQLiteRow) throws -> T) throws -> [T] {
        let stmt = try prepare(sql)
        try stmt.bind(bindings)
        var results: [T] = []
        while try stmt.stepRow() {
            results.append(try map(SQLiteRow(stmt: stmt)))
        }
        return results
    }

    public func queryOne<T>(_ sql: String, bindings: [SQLiteValue] = [], map: (SQLiteRow) throws -> T) throws -> T? {
        let stmt = try prepare(sql)
        try stmt.bind(bindings)
        if try stmt.stepRow() {
            return try map(SQLiteRow(stmt: stmt))
        }
        return nil
    }

    public func lastInsertRowID() -> Int64 {
        guard let db else { return 0 }
        return sqlite3_last_insert_rowid(db)
    }

    public var userVersion: Int32 {
        get throws {
            try queryOne("PRAGMA user_version;") { $0.int32(0) } ?? 0
        }
    }

    public func setUserVersion(_ version: Int32) throws {
        try execute("PRAGMA user_version = \(version);")
    }

    /// Runs a TRUNCATE WAL checkpoint (used when locking notes so deleted plaintext pages are scrubbed from WAL).
    /// Retries briefly on SQLITE_BUSY if a concurrent reader is active.
    public func checkpointTruncate() throws {
        guard let db else { return }
        var logFrames: Int32 = 0
        var ckptFrames: Int32 = 0
        var rc: Int32 = SQLITE_BUSY
        for attempt in 0..<6 {
            rc = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &ckptFrames)
            if rc == SQLITE_OK { return }
            if rc != SQLITE_BUSY {
                throw EngramError.database(code: rc, message: String(cString: sqlite3_errmsg(db)))
            }
            if attempt < 5 {
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    public static var sqliteVersionNumber: Int32 {
        sqlite3_libversion_number()
    }
}

public enum SQLiteValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public static func bool(_ v: Bool) -> SQLiteValue { .int(v ? 1 : 0) }
    public static func int(_ v: Int) -> SQLiteValue { .int(Int64(v)) }
    public static func optionalText(_ v: String?) -> SQLiteValue { v.map(SQLiteValue.text) ?? .null }
    public static func optionalInt(_ v: Int?) -> SQLiteValue { v.map { .int(Int64($0)) } ?? .null }
    public static func optionalInt64(_ v: Int64?) -> SQLiteValue { v.map(SQLiteValue.int) ?? .null }
    public static func optionalBlob(_ v: Data?) -> SQLiteValue { v.map(SQLiteValue.blob) ?? .null }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class SQLiteStatement {
    fileprivate let db: OpaquePointer
    fileprivate var stmt: OpaquePointer?

    fileprivate init(db: OpaquePointer, stmt: OpaquePointer) {
        self.db = db
        self.stmt = stmt
    }

    deinit {
        if let stmt {
            sqlite3_finalize(stmt)
        }
    }

    public func bind(_ values: [SQLiteValue]) throws {
        guard let stmt else { throw EngramError.database(code: SQLITE_MISUSE, message: "Statement finalized") }
        for (idx, val) in values.enumerated() {
            let pos = Int32(idx + 1)
            let rc: Int32
            switch val {
            case .null:
                rc = sqlite3_bind_null(stmt, pos)
            case let .int(v):
                rc = sqlite3_bind_int64(stmt, pos, v)
            case let .double(v):
                rc = sqlite3_bind_double(stmt, pos, v)
            case let .text(s):
                rc = s.withCString { cstr in
                    sqlite3_bind_text(stmt, pos, cstr, -1, sqliteTransient)
                }
            case let .blob(data):
                rc = data.withUnsafeBytes { rawBuf in
                    if let base = rawBuf.baseAddress {
                        return sqlite3_bind_blob(stmt, pos, base, Int32(data.count), sqliteTransient)
                    } else {
                        return sqlite3_bind_zeroblob(stmt, pos, 0)
                    }
                }
            }
            if rc != SQLITE_OK {
                throw EngramError.database(code: rc, message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    public func stepRow() throws -> Bool {
        guard let stmt else { return false }
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW { return true }
        if rc == SQLITE_DONE { return false }
        throw EngramError.database(code: rc, message: String(cString: sqlite3_errmsg(db)))
    }

    public func stepDone() throws {
        guard let stmt else { return }
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            throw EngramError.database(code: rc, message: String(cString: sqlite3_errmsg(db)))
        }
    }
}

public struct SQLiteRow {
    private let stmt: SQLiteStatement

    fileprivate init(stmt: SQLiteStatement) {
        self.stmt = stmt
    }

    public func isNull(_ col: Int32) -> Bool {
        guard let s = stmt.stmt else { return true }
        return sqlite3_column_type(s, col) == SQLITE_NULL
    }

    public func int64(_ col: Int32) -> Int64 {
        guard let s = stmt.stmt else { return 0 }
        return sqlite3_column_int64(s, col)
    }

    public func int(_ col: Int32) -> Int {
        Int(int64(col))
    }

    public func int32(_ col: Int32) -> Int32 {
        Int32(int64(col))
    }

    public func optionalInt(_ col: Int32) -> Int? {
        isNull(col) ? nil : int(col)
    }

    public func optionalInt64(_ col: Int32) -> Int64? {
        isNull(col) ? nil : int64(col)
    }

    public func bool(_ col: Int32) -> Bool {
        int64(col) != 0
    }

    public func string(_ col: Int32) -> String {
        guard let s = stmt.stmt, let cstr = sqlite3_column_text(s, col) else { return "" }
        return String(cString: cstr)
    }

    public func optionalString(_ col: Int32) -> String? {
        isNull(col) ? nil : string(col)
    }

    public func data(_ col: Int32) -> Data? {
        guard let s = stmt.stmt, !isNull(col) else { return nil }
        let len = Int(sqlite3_column_bytes(s, col))
        guard len > 0, let ptr = sqlite3_column_blob(s, col) else { return Data() }
        return Data(bytes: ptr, count: len)
    }
}
