import Foundation
import SQLite3

struct Folder: Identifiable, Hashable {
    let id: Int
    let parentID: Int?
    let name: String
}

struct Prompt: Identifiable, Hashable {
    let id: Int
    let folderID: Int?
    let title: String
    let body: String
    let tags: String
    let version: Int
    let updatedAt: Date
    let branchID: Int?
    let baseID: Int?
    let deletedAt: Date?
    let placeholderStyles: [PlaceholderStyle]
}

struct PlaceholderStyle: Codable, Hashable {
    let location: Int
    let length: Int
    let color: String
}

struct Revision: Identifiable, Hashable {
    let id: Int
    let promptID: Int
    let number: Int
    let title: String
    let body: String
    let tags: String
    let createdAt: Date
    let parentID: Int?
    let branchID: Int?
    let versionName: String
    let note: String
    let summary: String
    let details: String
    let archived: Bool
    let placeholderStyles: [PlaceholderStyle]
}

struct PromptBranch: Identifiable, Hashable {
    let id: Int
    let promptID: Int
    let name: String
    let tipID: Int?
    let originID: Int?
}

struct FoldGroup: Identifiable, Hashable {
    let id: Int
    let promptID: Int
    let branchID: Int
    let firstID: Int
    let lastID: Int
    let count: Int
}

enum StoreError: LocalizedError {
    case sqlite(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .sqlite(let message), .invalidInput(let message): message
        }
    }
}

final class PromptStore: ObservableObject {
    @Published private(set) var folders: [Folder] = []
    @Published private(set) var prompts: [Prompt] = []
    @Published private(set) var revisions: [Revision] = []
    @Published private(set) var branches: [PromptBranch] = []
    @Published private(set) var foldGroups: [FoldGroup] = []

    let databaseURL: URL
    var db: OpaquePointer?
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(databaseURL: URL? = nil) throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PromptShelf", isDirectory: true)
        self.databaseURL = databaseURL ?? support.appendingPathComponent("prompts.sqlite")
        try FileManager.default.createDirectory(at: self.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(self.databaseURL.path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError.sqlite("无法打开数据库：\(String(cString: sqlite3_errmsg(db)))")
        }
        try execute("PRAGMA foreign_keys = ON")
        _ = try query("PRAGMA journal_mode = WAL") { $0.text(0) }
        try execute("""
            CREATE TABLE IF NOT EXISTS folders (
                id INTEGER PRIMARY KEY,
                parent_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,
                name TEXT NOT NULL
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS prompts (
                id INTEGER PRIMARY KEY,
                folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS revisions (
                id INTEGER PRIMARY KEY,
                prompt_id INTEGER NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
                number INTEGER NOT NULL,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                tags TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                UNIQUE(prompt_id, number)
            )
            """)
        try migrateVersioning()
        try reload()
    }

    deinit { sqlite3_close(db) }

    func reload() throws {
        folders = try query("SELECT id, parent_id, name FROM folders ORDER BY name COLLATE NOCASE") { row in
            Folder(id: row.int(0), parentID: row.optionalInt(1), name: row.text(2))
        }
        prompts = try query("""
            SELECT p.id, p.folder_id, COALESCE(p.draft_title, '未命名提示词'),
                   COALESCE(p.draft_body, ''), COALESCE(p.draft_tags, ''),
                   COALESCE(b.number, 0), COALESCE(p.draft_saved_at, 0), p.branch_id, p.base_revision_id,
                   p.deleted_at, COALESCE(p.draft_placeholder_styles, '[]')
            FROM prompts p LEFT JOIN revisions b ON b.id = p.base_revision_id
            ORDER BY p.draft_saved_at DESC, p.id DESC
            """) { row in
            Prompt(id: row.int(0), folderID: row.optionalInt(1), title: row.text(2), body: row.text(3),
                   tags: row.text(4), version: row.int(5), updatedAt: Date(timeIntervalSince1970: row.double(6)),
                   branchID: row.optionalInt(7), baseID: row.optionalInt(8),
                   deletedAt: row.optionalDouble(9).map(Date.init(timeIntervalSince1970:)),
                   placeholderStyles: decodeStyles(row.text(10)))
        }
    }

    func loadRevisions(for promptID: Int?) throws {
        guard let promptID else { revisions = []; branches = []; foldGroups = []; return }
        revisions = try query("""
            SELECT id, prompt_id, number, title, body, tags, created_at,
                   parent_id, branch_id, COALESCE(version_name, ''), COALESCE(note, ''), COALESCE(archived, 0),
                   COALESCE(summary, ''), COALESCE(details, ''), COALESCE(placeholder_styles, '[]')
            FROM revisions WHERE prompt_id = ? ORDER BY number DESC
            """, [String(promptID)]) { row in
            Revision(id: row.int(0), promptID: row.int(1), number: row.int(2), title: row.text(3),
                     body: row.text(4), tags: row.text(5), createdAt: Date(timeIntervalSince1970: row.double(6)),
                     parentID: row.optionalInt(7), branchID: row.optionalInt(8), versionName: row.text(9),
                     note: row.text(10), summary: row.text(12), details: row.text(13), archived: row.int(11) != 0,
                     placeholderStyles: decodeStyles(row.text(14)))
        }
        branches = try query("SELECT id, prompt_id, name, tip_id, origin_id FROM branches WHERE prompt_id = ? ORDER BY id", [String(promptID)]) { row in
            PromptBranch(id: row.int(0), promptID: row.int(1), name: row.text(2), tipID: row.optionalInt(3), originID: row.optionalInt(4))
        }
        foldGroups = try query("SELECT id, prompt_id, branch_id, first_id, last_id, count FROM fold_groups WHERE prompt_id = ? ORDER BY id", [String(promptID)]) { row in
            FoldGroup(id: row.int(0), promptID: row.int(1), branchID: row.int(2), firstID: row.int(3), lastID: row.int(4), count: row.int(5))
        }
    }

    @discardableResult func addFolder(name: String, parentID: Int?) throws -> Int {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidInput("文件夹名称不能为空") }
        try execute("INSERT INTO folders(parent_id, name) VALUES (?, ?)", [parentID.map(String.init), name])
        let id = Int(sqlite3_last_insert_rowid(db))
        try reload()
        return id
    }

    func renameFolder(_ id: Int, name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.invalidInput("文件夹名称不能为空") }
        try execute("UPDATE folders SET name = ? WHERE id = ?", [name, String(id)])
        try reload()
    }

    func deleteFolder(_ id: Int) throws {
        try execute("DELETE FROM folders WHERE id = ?", [String(id)])
        try reload()
    }

    @discardableResult func addPrompt(folderID: Int?, title: String, body: String, tags: String) throws -> Int {
        let id = try createDraftPrompt(folderID: folderID)
        try saveDraft(promptID: id, title: title, body: body, tags: tags)
        try loadRevisions(for: id)
        _ = try commit(promptID: id, versionName: "", note: "")
        return id
    }

    @discardableResult func createDraftPrompt(folderID: Int?) throws -> Int {
        var id = 0
        try transaction {
            try execute("INSERT INTO prompts(folder_id) VALUES (?)", [folderID.map(String.init)])
            id = Int(sqlite3_last_insert_rowid(db))
            try execute("INSERT INTO branches(prompt_id, name) VALUES (?, 'main')", [String(id)])
            try execute("UPDATE prompts SET branch_id = ? WHERE id = ?", [String(Int(sqlite3_last_insert_rowid(db))), String(id)])
        }
        try reload()
        return id
    }

    func saveRevision(promptID: Int, title: String, body: String, tags: String) throws {
        try loadRevisions(for: promptID)
        try saveDraft(promptID: promptID, title: title, body: body, tags: tags)
        _ = try commit(promptID: promptID, versionName: "", note: "")
    }

    func restore(_ revision: Revision) throws {
        try checkout(promptID: revision.promptID, revisionID: revision.id)
    }

    func movePrompt(_ promptID: Int, to folderID: Int?) throws {
        try execute("UPDATE prompts SET folder_id = ? WHERE id = ?", [folderID.map(String.init), String(promptID)])
        try reload()
    }

    func trashPrompt(_ id: Int) throws {
        try execute("UPDATE prompts SET deleted_at = ? WHERE id = ? AND deleted_at IS NULL", [String(Date().timeIntervalSince1970), String(id)])
        try reload()
    }

    func restorePrompt(_ id: Int) throws {
        try execute("UPDATE prompts SET deleted_at = NULL WHERE id = ? AND deleted_at IS NOT NULL", [String(id)])
        try reload()
    }

    func deletePrompt(_ id: Int) throws {
        guard prompts.contains(where: { $0.id == id && $0.deletedAt != nil }) else {
            throw StoreError.invalidInput("只能永久删除垃圾桶中的提示词")
        }
        let wasLoaded = revisions.first?.promptID == id || branches.first?.promptID == id
        try execute("DELETE FROM prompts WHERE id = ?", [String(id)])
        if wasLoaded { try loadRevisions(for: nil) }
        try reload()
    }

    private func validTitle(_ value: String) throws -> String {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw StoreError.invalidInput("提示词标题不能为空") }
        return title
    }

    private func cleanTags(_ value: String) -> String {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    func encodeStyles(_ styles: [PlaceholderStyle]) -> String {
        guard let data = try? JSONEncoder().encode(styles) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private func decodeStyles(_ value: String) -> [PlaceholderStyle] {
        (try? JSONDecoder().decode([PlaceholderStyle].self, from: Data(value.utf8))) ?? []
    }

    func transaction(_ action: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try action(); try execute("COMMIT") }
        catch { try? execute("ROLLBACK"); throw error }
    }

    func execute(_ sql: String, _ values: [String?] = []) throws {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }

    func query<T>(_ sql: String, _ values: [String?] = [], map: (Row) -> T) throws -> [T] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var output: [T] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return output }
            guard result == SQLITE_ROW else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            output.append(map(Row(statement: statement!)))
        }
    }

    private func prepare(_ sql: String, _ values: [String?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        for (index, value) in values.enumerated() {
            if let value { sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) }
            else { sqlite3_bind_null(statement, Int32(index + 1)) }
        }
        return statement
    }
}

struct Row {
    let statement: OpaquePointer
    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func optionalInt(_ column: Int32) -> Int? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : int(column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func optionalDouble(_ column: Int32) -> Double? { sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : double(column) }
    func text(_ column: Int32) -> String { String(cString: sqlite3_column_text(statement, column)) }
}
