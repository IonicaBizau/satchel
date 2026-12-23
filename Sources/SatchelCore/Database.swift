import Foundation
import SQLite3

public struct DatabaseError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin SQLite wrapper. Connections use the serialized threading mode, so one can be shared between tasks.
public final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    public init(url: URL, writable: Bool = false) throws {
        let flags = (writable ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let text = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError(message: "Couldn’t open \(url.lastPathComponent): \(text)")
        }
        sqlite3_busy_timeout(handle, 2000)
        // Backups come from another device; don't let a crafted schema run functions with side effects.
        sqlite3_exec(handle, "PRAGMA trusted_schema=OFF; PRAGMA mmap_size=268435456; PRAGMA cache_size=-16000", nil, nil, nil)
    }

    /// Opens a file that must never be modified (Manifest.db inside a backup folder).
    public init(readOnly url: URL) throws {
        var parts = URLComponents()
        parts.scheme = "file"; parts.path = url.path
        parts.queryItems = [.init(name: "immutable", value: "1")]
        guard let uri = parts.string,
              sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw DatabaseError(message: "Couldn’t open \(url.lastPathComponent)")
        }
        sqlite3_exec(handle, "PRAGMA trusted_schema=OFF; PRAGMA mmap_size=268435456", nil, nil, nil)
    }

    /// Adds `folded(text)`, which drops case and accents. Only for our own queries, never for a backup's schema.
    func addFolding() {
        sqlite3_create_function_v2(handle, "folded", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_DIRECTONLY, nil, { context, _, values in
            guard let p = values.flatMap({ sqlite3_value_text($0[0]) }) else { return sqlite3_result_null(context) }
            sqlite3_result_text(context, MessageIndex.fold(String(cString: p)), -1, sqliteTransient)
        }, nil, nil, nil)
    }

    deinit { sqlite3_close_v2(handle) }

    public struct Row {
        let stmt: OpaquePointer
        public func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
        public func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
        public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
        public func text(_ i: Int32) -> String? {
            guard let p = sqlite3_column_text(stmt, i) else { return nil }
            return String(cString: p)
        }
        public func data(_ i: Int32) -> Data? {
            guard let p = sqlite3_column_blob(stmt, i) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
        }
    }

    public func each(_ sql: String, _ args: [Any?] = [], _ body: (Row) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure() }
        defer { sqlite3_finalize(stmt) }
        for (n, arg) in args.enumerated() {
            let i = Int32(n + 1)
            switch arg {
            case nil: sqlite3_bind_null(stmt, i)
            case let v as Int: sqlite3_bind_int64(stmt, i, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, i, v)
            case let v as Double: sqlite3_bind_double(stmt, i, v)
            case let v as Bool: sqlite3_bind_int(stmt, i, v ? 1 : 0)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, i, $0.baseAddress, Int32(v.count), sqliteTransient) }
            case let v?: sqlite3_bind_text(stmt, i, "\(v)", -1, sqliteTransient)
            }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try body(Row(stmt: stmt))
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    public func rows<T>(_ sql: String, _ args: [Any?] = [], _ map: (Row) throws -> T?) throws -> [T] {
        var out: [T] = []
        try each(sql, args) { if let v = try map($0) { out.append(v) } }
        return out
    }

    public func run(_ sql: String, _ args: [Any?] = []) throws { try each(sql, args) { _ in } }
    public func scalar(_ sql: String, _ args: [Any?] = []) -> Int { (try? rows(sql, args) { Int($0.int(0)) })?.first ?? 0 }

    public func columns(_ table: String) -> Set<String> {
        Set((try? rows("SELECT name FROM pragma_table_info(?)", [table]) { $0.text(0) }) ?? [])
    }
    public func hasTable(_ name: String) -> Bool { !columns(name).isEmpty }

    private func failure() -> DatabaseError { DatabaseError(message: String(cString: sqlite3_errmsg(handle))) }
}
