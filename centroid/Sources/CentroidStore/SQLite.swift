import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// A value as SQLite stores it. Encodes losslessly, so a backup restores the exact
/// stored types (an integer stays an integer, a blob stays a blob).
public enum SQLValue: Hashable, Sendable, Codable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    private enum Key: String, CodingKey { case i, r, t, b }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), single.decodeNil() {
            self = .null
            return
        }
        let c = try decoder.container(keyedBy: Key.self)
        if let v = try c.decodeIfPresent(Int64.self, forKey: .i) { self = .integer(v) }
        else if let v = try c.decodeIfPresent(Double.self, forKey: .r) { self = .real(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .t) { self = .text(v) }
        else if let v = try c.decodeIfPresent(Data.self, forKey: .b) { self = .blob(v) }
        else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Untyped value")) }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .null:
            var c = encoder.singleValueContainer()
            try c.encodeNil()
        case .integer(let v):
            var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .i)
        case .real(let v):
            var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .r)
        case .text(let v):
            var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .t)
        case .blob(let v):
            var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .b)
        }
    }
}

public protocol SQLConvertible {
    var sqlValue: SQLValue { get }
}

extension SQLValue: SQLConvertible { public var sqlValue: SQLValue { self } }
extension String: SQLConvertible { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLConvertible { public var sqlValue: SQLValue { .integer(Int64(self)) } }
extension Int64: SQLConvertible { public var sqlValue: SQLValue { .integer(self) } }
extension Double: SQLConvertible { public var sqlValue: SQLValue { .real(self) } }
extension Bool: SQLConvertible { public var sqlValue: SQLValue { .integer(self ? 1 : 0) } }
extension Data: SQLConvertible { public var sqlValue: SQLValue { .blob(self) } }
/// Instants are stored as seconds since 1970, UTC.
extension Date: SQLConvertible { public var sqlValue: SQLValue { .real(timeIntervalSince1970) } }
extension UUID: SQLConvertible { public var sqlValue: SQLValue { .text(uuidString.lowercased()) } }
extension Optional: SQLConvertible where Wrapped: SQLConvertible {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public struct SQLiteError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String
    public let sql: String?
    public var description: String { "SQLite \(code): \(message)" + (sql.map { " [\($0)]" } ?? "") }
    /// A UNIQUE, CHECK, FOREIGN KEY or trigger constraint refused the write.
    public var isConstraint: Bool { code & 0xff == SQLITE_CONSTRAINT }
}

public struct Row: Sendable {
    public let columns: [String]
    public let values: [SQLValue]

    public subscript(_ name: String) -> SQLValue {
        guard let i = columns.firstIndex(of: name) else { preconditionFailure("No column \(name)") }
        return values[i]
    }

    public func string(_ name: String) -> String? {
        switch self[name] {
        case .text(let s): s
        case .integer(let i): String(i)
        case .real(let d): String(d)
        default: nil
        }
    }

    public func int(_ name: String) -> Int? {
        switch self[name] {
        case .integer(let i): Int(i)
        case .real(let d): Int(d)
        default: nil
        }
    }

    public func double(_ name: String) -> Double? {
        switch self[name] {
        case .integer(let i): Double(i)
        case .real(let d): d
        default: nil
        }
    }

    public func bool(_ name: String) -> Bool { (int(name) ?? 0) != 0 }

    public func date(_ name: String) -> Date? { double(name).map(Date.init(timeIntervalSince1970:)) }

    public func data(_ name: String) -> Data? {
        if case .blob(let d) = self[name] { return d }
        return nil
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A connection with foreign keys enforced and write-ahead logging, so a committed
/// write survives a forced quit.
public final class Database {
    private var handle: OpaquePointer?
    public let path: String
    private var transactionDepth = 0

    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close_v2(handle)
            throw SQLiteError(code: rc, message: message, sql: nil)
        }
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL;")
    }

    deinit { sqlite3_close_v2(handle) }

    private func error(_ rc: Int32, _ sql: String?) -> SQLiteError {
        SQLiteError(code: sqlite3_extended_errcode(handle), message: String(cString: sqlite3_errmsg(handle)), sql: sql)
    }

    /// Runs one or more statements without parameters.
    public func execute(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &message)
        if rc != SQLITE_OK {
            let text = message.map { String(cString: $0) } ?? "error"
            sqlite3_free(message)
            throw SQLiteError(code: rc, message: text, sql: sql)
        }
    }

    private func prepare(_ sql: String, _ params: [SQLConvertible]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard rc == SQLITE_OK, let statement else { throw error(rc, sql) }
        for (index, param) in params.enumerated() {
            let i = Int32(index + 1)
            let bound: Int32
            switch param.sqlValue {
            case .null: bound = sqlite3_bind_null(statement, i)
            case .integer(let v): bound = sqlite3_bind_int64(statement, i, v)
            case .real(let v): bound = sqlite3_bind_double(statement, i, v)
            case .text(let v): bound = sqlite3_bind_text(statement, i, v, -1, SQLITE_TRANSIENT)
            case .blob(let v):
                bound = v.withUnsafeBytes { sqlite3_bind_blob(statement, i, $0.baseAddress, Int32(v.count), SQLITE_TRANSIENT) }
            }
            guard bound == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw error(bound, sql)
            }
        }
        return statement
    }

    /// Runs one statement and returns the number of rows it changed.
    @discardableResult
    public func run(_ sql: String, _ params: SQLConvertible...) throws -> Int {
        try run(sql, params)
    }

    @discardableResult
    public func run(_ sql: String, _ params: [SQLConvertible]) throws -> Int {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var rc = sqlite3_step(statement)
        while rc == SQLITE_ROW { rc = sqlite3_step(statement) }
        guard rc == SQLITE_DONE else { throw error(rc, sql) }
        return Int(sqlite3_changes(handle))
    }

    public func query(_ sql: String, _ params: SQLConvertible...) throws -> [Row] {
        try query(sql, params)
    }

    public func query(_ sql: String, _ params: [SQLConvertible]) throws -> [Row] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        let count = sqlite3_column_count(statement)
        let columns = (0..<count).map { String(cString: sqlite3_column_name(statement, $0)) }
        var rows: [Row] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc, sql) }
            var values: [SQLValue] = []
            values.reserveCapacity(Int(count))
            for i in 0..<count {
                switch sqlite3_column_type(statement, i) {
                case SQLITE_INTEGER: values.append(.integer(sqlite3_column_int64(statement, i)))
                case SQLITE_FLOAT: values.append(.real(sqlite3_column_double(statement, i)))
                case SQLITE_TEXT: values.append(.text(String(cString: sqlite3_column_text(statement, i))))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(statement, i))
                    if n > 0, let p = sqlite3_column_blob(statement, i) {
                        values.append(.blob(Data(bytes: p, count: n)))
                    } else {
                        values.append(.blob(Data()))
                    }
                default: values.append(.null)
                }
            }
            rows.append(Row(columns: columns, values: values))
        }
        return rows
    }

    public func scalarInt(_ sql: String, _ params: SQLConvertible...) throws -> Int? {
        try query(sql, params).first.flatMap { r in r.columns.first.flatMap { r.int($0) } }
    }

    /// Runs `body` atomically. Nested calls become savepoints, so an inner failure
    /// rolls back only its own part when the caller handles the error.
    @discardableResult
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        let depth = transactionDepth
        let name = "sp\(depth)"
        try execute(depth == 0 ? "BEGIN IMMEDIATE" : "SAVEPOINT \(name)")
        transactionDepth += 1
        defer { transactionDepth -= 1 }
        do {
            let result = try body()
            try execute(depth == 0 ? "COMMIT" : "RELEASE \(name)")
            return result
        } catch {
            try? execute(depth == 0 ? "ROLLBACK" : "ROLLBACK TO \(name); RELEASE \(name)")
            throw error
        }
    }

    public var userVersion: Int {
        get throws { try scalarInt("PRAGMA user_version") ?? 0 }
    }

    public func setUserVersion(_ v: Int) throws { try execute("PRAGMA user_version = \(v)") }

    /// Every foreign key violation in the database. Empty for a consistent file.
    public func foreignKeyViolations() throws -> [Row] { try query("PRAGMA foreign_key_check") }
}
