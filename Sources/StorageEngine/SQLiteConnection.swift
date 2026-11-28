import CoreModels
import Foundation
import SQLite3

/// Destructor sentinel telling SQLite to copy bound string/blob buffers immediately.
private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Typed parameter or column value exchanged with `SQLiteConnection`.
public enum SQLiteValue: Sendable, Hashable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    public static func int(_ value: Int) -> SQLiteValue {
        .integer(Int64(value))
    }

    public static func int(_ value: Int?) -> SQLiteValue {
        value.map { .integer(Int64($0)) } ?? .null
    }

    public static func uint64(_ value: UInt64) -> SQLiteValue {
        .integer(Int64(bitPattern: value))
    }

    public static func bool(_ value: Bool) -> SQLiteValue {
        .integer(value ? 1 : 0)
    }

    public static func double(_ value: Double?) -> SQLiteValue {
        value.map { .real($0) } ?? .null
    }

    public static func text(_ value: String?) -> SQLiteValue {
        value.map { .text($0) } ?? .null
    }

    public static func blob(_ value: Data?) -> SQLiteValue {
        value.map { .blob($0) } ?? .null
    }

    public static func date(_ value: Date) -> SQLiteValue {
        .real(value.timeIntervalSinceReferenceDate)
    }

    public static func date(_ value: Date?) -> SQLiteValue {
        value.map { .real($0.timeIntervalSinceReferenceDate) } ?? .null
    }

    public static func ulid(_ value: ULID) -> SQLiteValue {
        .text(value.canonicalString)
    }

    public static func ulid(_ value: ULID?) -> SQLiteValue {
        value.map { .text($0.canonicalString) } ?? .null
    }
}

/// Materialized row returned from `SQLiteConnection.query(...)`.
public struct SQLiteRow: Sendable, Hashable {
    public let values: [SQLiteValue]
    private let columnIndex: [String: Int]

    public init(values: [SQLiteValue], columnIndex: [String: Int]) {
        self.values = values
        self.columnIndex = columnIndex
    }

    public func value(at index: Int) throws -> SQLiteValue {
        guard index >= 0 && index < values.count else {
            throw StorageError.corruptedData(message: "Column index \(index) out of range (count \(values.count))")
        }
        return values[index]
    }

    public func value(for column: String) throws -> SQLiteValue {
        guard let idx = columnIndex[column] else {
            throw StorageError.corruptedData(message: "Missing expected SQLite column '\(column)'")
        }
        return values[idx]
    }

    public func int64(_ column: String) throws -> Int64 {
        switch try value(for: column) {
        case .integer(let v):
            return v
        case .real(let v):
            return Int64(v)
        case let other:
            throw StorageError.corruptedData(message: "Expected integer in column '\(column)', got \(other)")
        }
    }

    public func optionalInt64(_ column: String) throws -> Int64? {
        switch try value(for: column) {
        case .null:
            return nil
        case .integer(let v):
            return v
        case .real(let v):
            return Int64(v)
        case let other:
            throw StorageError.corruptedData(message: "Expected optional integer in column '\(column)', got \(other)")
        }
    }

    public func int(_ column: String) throws -> Int {
        Int(try int64(column))
    }

    public func optionalInt(_ column: String) throws -> Int? {
        try optionalInt64(column).map { Int($0) }
    }

    public func uint64(_ column: String) throws -> UInt64 {
        UInt64(bitPattern: try int64(column))
    }

    public func bool(_ column: String) throws -> Bool {
        try int64(column) != 0
    }

    public func double(_ column: String) throws -> Double {
        switch try value(for: column) {
        case .real(let v):
            return v
        case .integer(let v):
            return Double(v)
        case let other:
            throw StorageError.corruptedData(message: "Expected real in column '\(column)', got \(other)")
        }
    }

    public func optionalDouble(_ column: String) throws -> Double? {
        switch try value(for: column) {
        case .null:
            return nil
        case .real(let v):
            return v
        case .integer(let v):
            return Double(v)
        case let other:
            throw StorageError.corruptedData(message: "Expected optional real in column '\(column)', got \(other)")
        }
    }

    public func string(_ column: String) throws -> String {
        switch try value(for: column) {
        case .text(let s):
            return s
        case let other:
            throw StorageError.corruptedData(message: "Expected text in column '\(column)', got \(other)")
        }
    }

    public func optionalString(_ column: String) throws -> String? {
        switch try value(for: column) {
        case .null:
            return nil
        case .text(let s):
            return s
        case let other:
            throw StorageError.corruptedData(message: "Expected optional text in column '\(column)', got \(other)")
        }
    }

    public func data(_ column: String) throws -> Data {
        switch try value(for: column) {
        case .blob(let d):
            return d
        case .text(let s):
            return Data(s.utf8)
        case let other:
            throw StorageError.corruptedData(message: "Expected blob in column '\(column)', got \(other)")
        }
    }

    public func optionalData(_ column: String) throws -> Data? {
        switch try value(for: column) {
        case .null:
            return nil
        case .blob(let d):
            return d
        case .text(let s):
            return Data(s.utf8)
        case let other:
            throw StorageError.corruptedData(message: "Expected optional blob in column '\(column)', got \(other)")
        }
    }

    public func date(_ column: String) throws -> Date {
        Date(timeIntervalSinceReferenceDate: try double(column))
    }

    public func optionalDate(_ column: String) throws -> Date? {
        try optionalDouble(column).map { Date(timeIntervalSinceReferenceDate: $0) }
    }

    public func ulid(_ column: String) throws -> ULID {
        let raw = try string(column)
        guard let parsed = ULID(raw) else {
            throw StorageError.corruptedData(message: "Invalid ULID '\(raw)' in column '\(column)'")
        }
        return parsed
    }

    public func optionalULID(_ column: String) throws -> ULID? {
        guard let raw = try optionalString(column) else { return nil }
        guard let parsed = ULID(raw) else {
            throw StorageError.corruptedData(message: "Invalid ULID '\(raw)' in column '\(column)'")
        }
        return parsed
    }

    public func rawEnum<E: RawRepresentable>(
        _ column: String,
        as type: E.Type
    ) throws -> E where E.RawValue == String {
        let raw = try string(column)
        guard let value = E(rawValue: raw) else {
            throw StorageError.corruptedData(message: "Invalid \(E.self) raw value '\(raw)' in column '\(column)'")
        }
        return value
    }

    public func optionalRawEnum<E: RawRepresentable>(
        _ column: String,
        as type: E.Type
    ) throws -> E? where E.RawValue == String {
        guard let raw = try optionalString(column) else { return nil }
        guard let value = E(rawValue: raw) else {
            throw StorageError.corruptedData(message: "Invalid \(E.self) raw value '\(raw)' in column '\(column)'")
        }
        return value
    }

    public func intEnum<E: RawRepresentable>(
        _ column: String,
        as type: E.Type
    ) throws -> E where E.RawValue == Int {
        let raw = try int(column)
        guard let value = E(rawValue: raw) else {
            throw StorageError.corruptedData(message: "Invalid \(E.self) int raw value '\(raw)' in column '\(column)'")
        }
        return value
    }

    public func optionalIntEnum<E: RawRepresentable>(
        _ column: String,
        as type: E.Type
    ) throws -> E? where E.RawValue == Int {
        guard let raw = try optionalInt(column) else { return nil }
        guard let value = E(rawValue: raw) else {
            throw StorageError.corruptedData(message: "Invalid \(E.self) int raw value '\(raw)' in column '\(column)'")
        }
        return value
    }

    public func json<T: Decodable>(
        _ column: String,
        as type: T.Type,
        decoder: JSONDecoder
    ) throws -> T {
        let raw = try string(column)
        do {
            return try decoder.decode(T.self, from: Data(raw.utf8))
        } catch {
            throw StorageError.corruptedData(
                message: "Failed to decode JSON column '\(column)' as \(T.self): \(error.localizedDescription)"
            )
        }
    }

    public func optionalJSON<T: Decodable>(
        _ column: String,
        as type: T.Type,
        decoder: JSONDecoder
    ) throws -> T? {
        guard let raw = try optionalString(column) else { return nil }
        do {
            return try decoder.decode(T.self, from: Data(raw.utf8))
        } catch {
            throw StorageError.corruptedData(
                message: "Failed to decode optional JSON column '\(column)' as \(T.self): \(error.localizedDescription)"
            )
        }
    }
}

/// Configuration options for opening a `SQLiteConnection`.
public struct SQLiteConfiguration: Sendable, Hashable {
    public let enableWAL: Bool
    public let enableForeignKeys: Bool
    public let busyTimeoutMs: Int
    public let mmapSizeBytes: Int
    public let cacheSizeKiB: Int

    public static let canonicalDefault = SQLiteConfiguration(
        enableWAL: true,
        enableForeignKeys: true,
        busyTimeoutMs: 5_000,
        mmapSizeBytes: 64 * 1024 * 1024,
        cacheSizeKiB: 16_384
    )

    public static let searchCacheDefault = SQLiteConfiguration(
        enableWAL: true,
        enableForeignKeys: true,
        busyTimeoutMs: 5_000,
        mmapSizeBytes: 64 * 1024 * 1024,
        cacheSizeKiB: 16_384
    )

    public init(
        enableWAL: Bool = true,
        enableForeignKeys: Bool = true,
        busyTimeoutMs: Int = 5_000,
        mmapSizeBytes: Int = 64 * 1024 * 1024,
        cacheSizeKiB: Int = 16_384
    ) {
        self.enableWAL = enableWAL
        self.enableForeignKeys = enableForeignKeys
        self.busyTimeoutMs = busyTimeoutMs
        self.mmapSizeBytes = mmapSizeBytes
        self.cacheSizeKiB = cacheSizeKiB
    }
}

/// Thread-safe, Swift 6 strict-concurrency wrapper around macOS system `libsqlite3`.
/// Enforces WAL mode, `synchronous = NORMAL`, `foreign_keys = ON`, bounded `mmap_size`,
/// nested savepoint transactions, and typed `StorageError` mapping.
public final class SQLiteConnection: @unchecked Sendable {
    public let path: String
    public let isInMemory: Bool

    private let lock = NSRecursiveLock()
    private var handle: OpaquePointer?
    private var transactionDepth: Int = 0

    public init(path: String, configuration: SQLiteConfiguration = .canonicalDefault) throws {
        self.path = path
        self.isInMemory = (path == ":memory:" || path.isEmpty)

        if !isInMemory {
            let fileURL = URL(fileURLWithPath: path)
            let parentDir = fileURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
            } catch {
                throw StorageError.vaultIOError(
                    path: parentDir.path,
                    message: "Unable to create SQLite parent directory: \(error.localizedDescription)"
                )
            }
        }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let message = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "Unknown SQLite open error"
            if let db {
                sqlite3_close(db)
            }
            throw StorageError.databaseOpenFailed(path: path, code: rc, message: message)
        }
        self.handle = opened

        sqlite3_extended_result_codes(opened, 1)
        sqlite3_busy_timeout(opened, Int32(configuration.busyTimeoutMs))

        do {
            if !isInMemory && configuration.enableWAL {
                _ = try query("PRAGMA journal_mode = WAL;")
            }
            try execute("PRAGMA synchronous = NORMAL;")
            try execute("PRAGMA foreign_keys = \(configuration.enableForeignKeys ? "ON" : "OFF");")
            try execute("PRAGMA temp_store = MEMORY;")
            if !isInMemory {
                try execute("PRAGMA mmap_size = \(configuration.mmapSizeBytes);")
            }
            try execute("PRAGMA cache_size = -\(configuration.cacheSizeKiB);")
        } catch {
            close()
            throw error
        }
    }

    deinit {
        close()
    }

    /// Closes the underlying SQLite handle cleanly. Safe to call multiple times.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let db = handle {
            sqlite3_close_v2(db)
            handle = nil
        }
    }

    /// Executes one or more semicolon-separated SQL statements (ideal for DDL/migrations).
    public func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle(operation: "execute")

        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message: String
            if let errMsg {
                message = String(cString: errMsg)
                sqlite3_free(errMsg)
            } else {
                message = lastErrorMessage(db)
            }
            throw mapError(operation: sql, code: rc, message: message)
        }
    }

    /// Prepares, binds, and executes a parameterized write statement, returning rows changed.
    @discardableResult
    public func run(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle(operation: sql)
        let stmt = try prepare(sql, db: db)
        defer { sqlite3_finalize(stmt) }

        try bind(bindings, to: stmt, db: db, operation: sql)

        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw mapError(operation: sql, code: rc, message: lastErrorMessage(db))
        }
        return Int(sqlite3_changes(db))
    }

    /// Executes a parameterized SELECT/PRAGMA statement and returns all resulting rows.
    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle(operation: sql)
        let stmt = try prepare(sql, db: db)
        defer { sqlite3_finalize(stmt) }

        try bind(bindings, to: stmt, db: db, operation: sql)

        let columnCount = Int(sqlite3_column_count(stmt))
        var columnIndex: [String: Int] = [:]
        columnIndex.reserveCapacity(columnCount)
        for col in 0..<columnCount {
            if let namePtr = sqlite3_column_name(stmt, Int32(col)) {
                columnIndex[String(cString: namePtr)] = col
            }
        }

        var rows: [SQLiteRow] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var values: [SQLiteValue] = []
                values.reserveCapacity(columnCount)
                for col in 0..<columnCount {
                    values.append(readValue(stmt: stmt, column: Int32(col)))
                }
                rows.append(SQLiteRow(values: values, columnIndex: columnIndex))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw mapError(operation: sql, code: rc, message: lastErrorMessage(db))
            }
        }
        return rows
    }

    /// Executes a parameterized query and returns the first row, if any.
    public func queryOne(_ sql: String, bindings: [SQLiteValue] = []) throws -> SQLiteRow? {
        try query(sql, bindings: bindings).first
    }

    /// Streams rows without intermediate `SQLiteRow` dictionary allocations for hot paths (e.g. vector cache loading).
    public func queryRaw(
        _ sql: String,
        bindings: [SQLiteValue] = [],
        rowHandler: (OpaquePointer) throws -> Void
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        let db = try requireHandle(operation: sql)
        let stmt = try prepare(sql, db: db)
        defer { sqlite3_finalize(stmt) }

        try bind(bindings, to: stmt, db: db, operation: sql)

        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                try rowHandler(stmt)
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw mapError(operation: sql, code: rc, message: lastErrorMessage(db))
            }
        }
    }

    public func scalarInt64(_ sql: String, bindings: [SQLiteValue] = []) throws -> Int64? {
        guard let row = try queryOne(sql, bindings: bindings), !row.values.isEmpty else {
            return nil
        }
        switch row.values[0] {
        case .integer(let v): return v
        case .real(let v): return Int64(v)
        case .null: return nil
        default:
            throw StorageError.corruptedData(message: "Expected integer scalar for query: \(sql)")
        }
    }

    public func scalarString(_ sql: String, bindings: [SQLiteValue] = []) throws -> String? {
        guard let row = try queryOne(sql, bindings: bindings), !row.values.isEmpty else {
            return nil
        }
        switch row.values[0] {
        case .text(let s): return s
        case .null: return nil
        default:
            throw StorageError.corruptedData(message: "Expected text scalar for query: \(sql)")
        }
    }

    /// Runs `body` inside an ACID transaction (`BEGIN IMMEDIATE` at top level, `SAVEPOINT` if nested).
    public func inTransaction<T>(_ body: (SQLiteConnection) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }

        let isTopLevel = (transactionDepth == 0)
        let savepointName = "oln_sp_\(transactionDepth)"
        if isTopLevel {
            try execute("BEGIN IMMEDIATE;")
        } else {
            try execute("SAVEPOINT \(savepointName);")
        }
        transactionDepth += 1

        do {
            let result = try body(self)
            transactionDepth -= 1
            if isTopLevel {
                try execute("COMMIT;")
            } else {
                try execute("RELEASE SAVEPOINT \(savepointName);")
            }
            return result
        } catch {
            transactionDepth -= 1
            if isTopLevel {
                try? execute("ROLLBACK;")
            } else {
                try? execute("ROLLBACK TO SAVEPOINT \(savepointName);")
                try? execute("RELEASE SAVEPOINT \(savepointName);")
            }
            throw error
        }
    }

    /// Reads SQLite `PRAGMA user_version` used for deterministic schema migrations.
    public func userVersion() throws -> Int {
        Int(try scalarInt64("PRAGMA user_version;") ?? 0)
    }

    /// Updates SQLite `PRAGMA user_version`.
    public func setUserVersion(_ version: Int) throws {
        try execute("PRAGMA user_version = \(version);")
    }

    /// Returns the active SQLite journal mode (e.g. `"wal"` on disk, `"memory"` in-memory).
    public func journalMode() throws -> String {
        (try scalarString("PRAGMA journal_mode;") ?? "").lowercased()
    }

    /// Returns whether SQLite `PRAGMA foreign_keys` is currently enabled.
    public func foreignKeysEnabled() throws -> Bool {
        (try scalarInt64("PRAGMA foreign_keys;") ?? 0) != 0
    }

    /// Lists all user table and virtual table names in `sqlite_master`.
    public func tableNames() throws -> Set<String> {
        let rows = try query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';"
        )
        return Set(try rows.map { try $0.string("name") })
    }

    /// Releases unused SQLite page-cache memory (State 1 Deep Idle `<= 80 MB` contract).
    public func shrinkMemory() {
        lock.lock()
        defer { lock.unlock() }
        guard handle != nil else { return }
        try? execute("PRAGMA optimize;")
        try? execute("PRAGMA shrink_memory;")
    }

    /// Performs a passive WAL checkpoint.
    public func checkpointWAL() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isInMemory else { return }
        _ = try query("PRAGMA wal_checkpoint(PASSIVE);")
    }

    // MARK: - Private Helpers

    private func requireHandle(operation: String) throws -> OpaquePointer {
        guard let db = handle else {
            throw StorageError.queryFailed(
                operation: operation,
                code: SQLITE_MISUSE,
                message: "SQLite connection is already closed"
            )
        }
        return db
    }

    private func prepare(_ sql: String, db: OpaquePointer) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw mapError(operation: sql, code: rc, message: lastErrorMessage(db))
        }
        return prepared
    }

    private func bind(
        _ bindings: [SQLiteValue],
        to stmt: OpaquePointer,
        db: OpaquePointer,
        operation: String
    ) throws {
        for (offset, value) in bindings.enumerated() {
            let idx = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(stmt, idx)
            case .integer(let v):
                rc = sqlite3_bind_int64(stmt, idx, v)
            case .real(let v):
                rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let s):
                rc = s.withCString { cStr in
                    sqlite3_bind_text(stmt, idx, cStr, -1, sqliteTransientDestructor)
                }
            case .blob(let data):
                if data.isEmpty {
                    var emptyByte: UInt8 = 0
                    rc = withUnsafeBytes(of: &emptyByte) { raw in
                        sqlite3_bind_blob(stmt, idx, raw.baseAddress, 0, sqliteTransientDestructor)
                    }
                } else {
                    rc = data.withUnsafeBytes { raw in
                        sqlite3_bind_blob(stmt, idx, raw.baseAddress, Int32(raw.count), sqliteTransientDestructor)
                    }
                }
            }
            guard rc == SQLITE_OK else {
                throw mapError(operation: operation, code: rc, message: lastErrorMessage(db))
            }
        }
    }

    private func readValue(stmt: OpaquePointer, column: Int32) -> SQLiteValue {
        switch sqlite3_column_type(stmt, column) {
        case SQLITE_NULL:
            return .null
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(stmt, column))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(stmt, column))
        case SQLITE_TEXT:
            if let ptr = sqlite3_column_text(stmt, column) {
                let len = Int(sqlite3_column_bytes(stmt, column))
                let buffer = UnsafeBufferPointer(start: ptr, count: len)
                return .text(String(decoding: buffer, as: UTF8.self))
            }
            return .text("")
        case SQLITE_BLOB:
            let len = Int(sqlite3_column_bytes(stmt, column))
            if len == 0 {
                return .blob(Data())
            }
            if let ptr = sqlite3_column_blob(stmt, column) {
                return .blob(Data(bytes: ptr, count: len))
            }
            return .blob(Data())
        default:
            return .null
        }
    }

    private func lastErrorMessage(_ db: OpaquePointer) -> String {
        sqlite3_errmsg(db).map { String(cString: $0) } ?? "SQLite error"
    }

    private func mapError(operation: String, code: Int32, message: String) -> StorageError {
        let primaryCode = code & 0xFF
        if primaryCode == SQLITE_CONSTRAINT || primaryCode == SQLITE_ABORT {
            return .constraintViolation(message: message)
        }
        return .queryFailed(operation: operation, code: code, message: message)
    }
}
