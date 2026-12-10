import Foundation
import SQLite3

/// 一行查询结果。只在遍历 SQLite 语句期间有效。
struct Row {
    let statement: OpaquePointer

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func optionalInt(_ column: Int32) -> Int? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func optionalDouble(_ column: Int32) -> Double? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : double(column) }
    func text(_ column: Int32) -> String { String(cString: sqlite3_column_text(statement, column)) }
}

/// SQLite 连接与语句执行。不包含任何业务表结构或查询。
final class Database {
    let url: URL
    private(set) var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &handle,
                              SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError.sqlite("无法打开数据库：\(String(cString: sqlite3_errmsg(handle)))")
        }
        try execute("PRAGMA foreign_keys = ON")
        _ = try query("PRAGMA journal_mode = WAL") { $0.text(0) }
    }

    deinit { sqlite3_close(handle) }

    var lastInsertID: Int { Int(sqlite3_last_insert_rowid(handle)) }

    /// Deleted objects retain sync mappings, so their local numeric IDs must not be reused.
    func nextSyncSafeID(_ kind: String) throws -> Int {
        let table: String
        switch kind {
        case "folder": table = "folders"
        case "prompt": table = "prompts"
        case "branch": table = "branches"
        case "revision": table = "revisions"
        case "fold": table = "fold_groups"
        default: throw StoreError.invalidInput("同步对象类型无效")
        }
        return try query("SELECT MAX(COALESCE((SELECT MAX(id) FROM \(table)), 0), COALESCE((SELECT MAX(local_id) FROM sync_objects WHERE kind = ?), 0)) + 1", [kind]) { $0.int(0) }.first ?? 1
    }

    func execute(_ sql: String, _ values: [String?] = []) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(handle)))
        }
    }

    func query<T>(_ sql: String, _ values: [String?] = [], map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var output: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return output }
            guard result == SQLITE_ROW else {
                throw StoreError.sqlite(String(cString: sqlite3_errmsg(handle)))
            }
            output.append(map(Row(statement: statement!)))
        }
    }

    /// 用 SQLite 在线备份接口生成一致性快照。数据库仍可继续读写，
    /// 不需要先关闭连接，也不会漏掉 WAL 里尚未合并的数据。
    ///
    /// 先写同目录的临时文件，成功后再原子替换目标：目标位置可能已经有一个
    /// 完整的库（把存储位置换到已有文件夹时），备份失败不能把它删掉。
    func backup(to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".backup-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: temporary) }

        var destinationHandle: OpaquePointer?
        guard sqlite3_open_v2(temporary.path, &destinationHandle,
                              SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
                              nil) == SQLITE_OK, let destinationHandle else {
            throw StoreError.sqlite("无法创建数据库副本：\(destination.path)")
        }
        var failure: String?
        if let backup = sqlite3_backup_init(destinationHandle, "main", handle, "main") {
            let step = sqlite3_backup_step(backup, -1)
            let finish = sqlite3_backup_finish(backup)
            if step != SQLITE_DONE || finish != SQLITE_OK {
                failure = String(cString: sqlite3_errmsg(destinationHandle))
            }
        } else {
            failure = String(cString: sqlite3_errmsg(destinationHandle))
        }
        sqlite3_close(destinationHandle)
        if let failure { throw StoreError.sqlite("数据库备份失败：\(failure)") }

        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination,
                                                      withItemAt: temporary,
                                                      backupItemName: nil,
                                                      options: [])
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        // 目标位置若留着上一份库的 WAL / SHM，SQLite 会用旧日志套在新文件上，
        // 读出旧内容甚至损坏。覆盖成功后必须清掉这两个旁文件。
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: destination.path + suffix)
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute("COMMIT")
            return value
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ values: [String?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(handle)))
        }
        for (index, value) in values.enumerated() {
            if let value { sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) }
            else { sqlite3_bind_null(statement, Int32(index + 1)) }
        }
        return statement
    }
}
