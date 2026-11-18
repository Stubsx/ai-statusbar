import Foundation
import SQLite3

enum SQLiteValue {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)

    var string: String? {
        switch self {
        case .text(let value): return value
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        case .null: return nil
        }
    }

    var int: Int? {
        switch self {
        case .integer(let value): return Int(value)
        case .real(let value): return Int(value)
        case .text(let value): return Int(value)
        case .null: return nil
        }
    }

    var double: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .real(let value): return value
        case .text(let value): return Double(value)
        case .null: return nil
        }
    }
}

enum SQLiteBind {
    case integer(Int64)
    case real(Double)
    case text(String)
    case null
}

enum SQLiteError: Error, CustomStringConvertible {
    case message(String)
    /// 带 SQLite 主错误码，供调用方区分「写入过程中的瞬时不一致」与真正的不兼容。
    case sqlite(code: Int32, message: String)

    var description: String {
        switch self {
        case .message(let message): return message
        case .sqlite(_, let message): return message
        }
    }

    /// 主错误码（去掉扩展位）；非 SQLite 错误返回 nil。
    var primaryCode: Int32? {
        if case .sqlite(let code, _) = self { return code & 0xff }
        return nil
    }
}

final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String, readOnly: Bool = false) throws {
        let flags =
            readOnly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        // URI 形式必须对路径做百分号编码，否则含 `?`、`#`、`%` 的路径会被截断或误解析。
        let target = readOnly ? Self.readOnlyURI(path) : path
        let status = sqlite3_open_v2(target, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开 SQLite 数据库"
            let code = handle.map { sqlite3_extended_errcode($0) } ?? status
            if let handle { sqlite3_close(handle) }
            throw SQLiteError.sqlite(code: code, message: message)
        }
        sqlite3_extended_result_codes(handle, 1)
        // 宿主（如 Codex）以 WAL 模式持续写入；短暂等待锁释放，
        // 避免一次瞬时 SQLITE_BUSY 就让整个读取降级。
        sqlite3_busy_timeout(handle, 250)
    }

    deinit { if let handle { sqlite3_close(handle) } }

    func execute(_ sql: String, binds: [SQLiteBind] = []) throws {
        let statement = try prepare(sql, binds: binds)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw currentError() }
    }

    func query(_ sql: String, binds: [SQLiteBind] = []) throws -> [[String: SQLiteValue]] {
        let statement = try prepare(sql, binds: binds)
        defer { sqlite3_finalize(statement) }
        var rows: [[String: SQLiteValue]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw currentError() }
            var row: [String: SQLiteValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER:
                    row[name] = .integer(sqlite3_column_int64(statement, index))
                case SQLITE_FLOAT:
                    row[name] = .real(sqlite3_column_double(statement, index))
                case SQLITE_TEXT:
                    row[name] =
                        sqlite3_column_text(statement, index).map {
                            .text(String(cString: $0))
                        } ?? .null
                default:
                    row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }

    func columns(in table: String) throws -> Set<String> {
        Set(try query("PRAGMA table_info(\(table))").compactMap { $0["name"]?.string })
    }

    private func prepare(_ sql: String, binds: [SQLiteBind]) throws -> OpaquePointer {
        guard let handle else { throw SQLiteError.message("数据库已关闭") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
            let statement
        else { throw currentError() }
        do {
            for (offset, bind) in binds.enumerated() {
                let index = Int32(offset + 1)
                let result: Int32
                switch bind {
                case .integer(let value): result = sqlite3_bind_int64(statement, index, value)
                case .real(let value): result = sqlite3_bind_double(statement, index, value)
                case .text(let value):
                    result = sqlite3_bind_text(statement, index, value, -1, transient)
                case .null: result = sqlite3_bind_null(statement, index)
                }
                guard result == SQLITE_OK else { throw currentError() }
            }
            return statement
        } catch {
            sqlite3_finalize(statement)
            throw error
        }
    }

    /// 在一个读事务内执行 body：结构校验与数据查询看到同一个 WAL 快照，
    /// 避免两条语句之间宿主提交或 checkpoint 导致前后不一致。
    func readTransaction<T>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        try execute("BEGIN")
        do {
            let value = try body(self)
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    static func readOnlyURI(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        return "file:\(encoded)?mode=ro"
    }

    private func currentError() -> SQLiteError {
        guard let handle else { return .message("数据库已关闭") }
        return .sqlite(code: sqlite3_extended_errcode(handle),
                       message: String(cString: sqlite3_errmsg(handle)))
    }
}
