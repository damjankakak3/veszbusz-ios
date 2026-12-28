import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

enum SQLValue: Hashable, Sendable {
    case null, int(Int), real(Double), text(String)
}

protocol SQLConvertible { var sql: SQLValue { get } }
extension Int: SQLConvertible { var sql: SQLValue { .int(self) } }
extension Bool: SQLConvertible { var sql: SQLValue { .int(self ? 1 : 0) } }
extension Double: SQLConvertible { var sql: SQLValue { .real(self) } }
extension String: SQLConvertible { var sql: SQLValue { .text(self) } }
extension Optional: SQLConvertible where Wrapped: SQLConvertible {
    var sql: SQLValue { self?.sql ?? .null }
}

struct SQLError: LocalizedError, Sendable {
    var message: String
    var code: Int32 = SQLITE_ERROR
    /// The file itself is broken, or is no database at all.
    var isDamage: Bool { [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xFF) }
    var errorDescription: String? { "Adatbázishiba: \(message)" }
}

struct SQLRow: Sendable {
    fileprivate var columns: [String: SQLValue]

    func int(_ name: String) -> Int? { if case .int(let value) = columns[name] { value } else { nil } }
    func bool(_ name: String) -> Bool { int(name) ?? 0 != 0 }
    func string(_ name: String) -> String? { if case .text(let value) = columns[name] { value } else { nil } }

    func double(_ name: String) -> Double? {
        switch columns[name] {
        case .real(let value): value
        case .int(let value): Double(value)
        default: nil
        }
    }
}

/// A thin SQLite connection. Only ever used from inside `Database`.
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// `path` nil keeps everything in memory.
    init(path: String?) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path ?? ":memory:", &handle, flags, nil) == SQLITE_OK else { throw lastError }
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA busy_timeout = 3000")
    }

    deinit { sqlite3_close_v2(handle) }

    private var lastError: SQLError { 
        SQLError(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "nem nyílt meg", code: sqlite3_errcode(handle))
    }

    @discardableResult
    func run(_ sql: String, _ arguments: [any SQLConvertible] = []) throws -> [SQLRow] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError }
        defer { sqlite3_finalize(statement) }
        for (offset, argument) in arguments.enumerated() {
            let index = Int32(offset + 1)
            let result = switch argument.sql {
            case .null: sqlite3_bind_null(statement, index)
            case .int(let value): sqlite3_bind_int64(statement, index, Int64(value))
            case .real(let value): sqlite3_bind_double(statement, index, value)
            case .text(let value): sqlite3_bind_text(statement, index, value, -1, Self.transient)
            }
            guard result == SQLITE_OK else { throw lastError }
        }
        var rows: [SQLRow] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(row(statement))
            case SQLITE_DONE: return rows
            default: throw lastError
            }
        }
    }

    private func row(_ statement: OpaquePointer?) -> SQLRow {
        var columns: [String: SQLValue] = [:]
        for index in 0..<sqlite3_column_count(statement) {
            let value: SQLValue = switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER: .int(Int(sqlite3_column_int64(statement, index)))
            case SQLITE_FLOAT: .real(sqlite3_column_double(statement, index))
            case SQLITE_TEXT: .text(String(cString: sqlite3_column_text(statement, index)))
            default: .null
            }
            columns[String(cString: sqlite3_column_name(statement, index))] = value
        }
        return SQLRow(columns: columns)
    }

    var lastInsertId: Int { Int(sqlite3_last_insert_rowid(handle)) }
    var changes: Int { Int(sqlite3_changes(handle)) }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }
}
