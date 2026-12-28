import Foundation
import SQLite3
import Combine

struct SQLiteRow: Identifiable {
    let id: Int
    let values: [String]
}

final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(
            url.path,
            &database,
            SQLITE_OPEN_READONLY,
            nil
        )
        guard result == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open database"
            if let database { sqlite3_close(database) }
            throw NSError(
                domain: "SQLiteDatabase",
                code: Int(result),
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
        handle = database
    }

    deinit {
        if let handle {
            sqlite3_close(handle)
        }
    }

    func tables() throws -> [String] {
        let statement = try prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
        defer { sqlite3_finalize(statement) }

        var tables: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) {
                tables.append(String(cString: text))
            }
        }
        return tables
    }

    func columns(table: String) throws -> [String] {
        let statement = try prepare("PRAGMA table_info(\(quoteIdentifier(table)))")
        defer { sqlite3_finalize(statement) }

        var columns: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 1) {
                columns.append(String(cString: text))
            }
        }
        return columns
    }

    func rows(table: String, limit: Int = 200) throws -> [SQLiteRow] {
        let statement = try prepare("SELECT * FROM \(quoteIdentifier(table)) LIMIT \(max(1, limit))")
        defer { sqlite3_finalize(statement) }

        var rows: [SQLiteRow] = []
        var rowIndex = 0
        while sqlite3_step(statement) == SQLITE_ROW {
            let columnCount = sqlite3_column_count(statement)
            var values: [String] = []
            for index in 0..<columnCount {
                values.append(displayValue(statement: statement, index: index))
            }
            rows.append(SQLiteRow(id: rowIndex, values: values))
            rowIndex += 1
        }
        return rows
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else {
            throw NSError(domain: "SQLiteDatabase", code: 1, userInfo: [NSLocalizedDescriptionKey: "Database is closed"])
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            let message = String(cString: sqlite3_errmsg(handle))
            throw NSError(domain: "SQLiteDatabase", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return statement
    }

    private func quoteIdentifier(_ identifier: String) -> String {
        "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func displayValue(statement: OpaquePointer, index: Int32) -> String {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_NULL:
            return "NULL"
        case SQLITE_INTEGER:
            return String(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return String(sqlite3_column_double(statement, index))
        case SQLITE_BLOB:
            let byteCount = Int(sqlite3_column_bytes(statement, index))
            return "<blob \(byteCount) bytes>"
        case SQLITE_TEXT:
            if let text = sqlite3_column_text(statement, index) {
                return String(cString: text)
            }
            return ""
        default:
            return "<unknown>"
        }
    }
}

@MainActor
final class SQLitePreviewModel: ObservableObject {
    private let database: SQLiteDatabase

    @Published private(set) var tables: [String] = []
    @Published private(set) var columns: [String] = []
    @Published private(set) var rows: [SQLiteRow] = []
    @Published private(set) var selectedTable: String?
    @Published private(set) var errorMessage: String?

    init(database: SQLiteDatabase) throws {
        self.database = database
        let tables = try database.tables()
        self.tables = tables
        if let first = tables.first {
            try selectTable(first)
        }
    }

    func selectTable(_ table: String) throws {
        selectedTable = table
        do {
            columns = try database.columns(table: table)
            rows = try database.rows(table: table)
            errorMessage = nil
        } catch {
            columns = []
            rows = []
            errorMessage = error.localizedDescription
        }
    }
}
