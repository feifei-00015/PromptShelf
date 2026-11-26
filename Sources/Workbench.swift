import Foundation
import SQLite3

struct WorkbenchModule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "空模块"
    var color = "#5DADE2"
    var body = ""
    var styles: [PlaceholderStyle] = []
    var sourceID: Int?
}

struct WorkbenchEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var grouped = false
    var modules: [WorkbenchModule]
}

struct WorkbenchState: Codable, Equatable {
    var entries: [WorkbenchEntry] = []

    var modules: [WorkbenchModule] { entries.flatMap(\.modules) }

    mutating func add() {
        let colors = ["#5DADE2", "#66BB88", "#BF85D5", "#E8A23A", "#E87686"]
        entries.append(WorkbenchEntry(modules: [WorkbenchModule(color: colors[modules.count % colors.count])]))
    }

    mutating func fill(_ id: UUID, from prompt: Prompt) -> Bool {
        for i in entries.indices {
            guard let j = entries[i].modules.firstIndex(where: { $0.id == id }) else { continue }
            guard entries[i].modules[j].body.isEmpty && entries[i].modules[j].sourceID == nil else { return false }
            entries[i].modules[j].name = prompt.title
            entries[i].modules[j].body = prompt.body
            entries[i].modules[j].styles = prompt.placeholderStyles
            entries[i].modules[j].sourceID = prompt.id
            return true
        }
        return false
    }

    mutating func edit(_ id: UUID, body: String, styles: [PlaceholderStyle]) {
        for i in entries.indices {
            if let j = entries[i].modules.firstIndex(where: { $0.id == id }) {
                entries[i].modules[j].body = body
                entries[i].modules[j].styles = styles
                return
            }
        }
    }

    mutating func delete(_ id: UUID) {
        for i in entries.indices.reversed() {
            entries[i].modules.removeAll { $0.id == id }
        }
        normalize()
    }

    mutating func deleteEntry(_ id: UUID) { entries.removeAll { $0.id == id } }

    mutating func ungroup(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.grouped }) else { return }
        let singles = entries[index].modules.map { WorkbenchEntry(modules: [$0]) }
        entries.replaceSubrange(index...index, with: singles)
    }

    // A gap moves the dragged entry or member; a card joins the target's one-level group.
    mutating func move(_ sourceID: UUID, before targetID: UUID?, groupWith memberID: UUID? = nil, after: Bool = false) -> Bool {
        guard sourceID != targetID && sourceID != memberID else { return false }
        var copy = self
        guard let sourceIndex = copy.entries.firstIndex(where: { $0.id == sourceID || $0.modules.contains { $0.id == sourceID } }) else { return false }
        let moving: WorkbenchEntry
        if copy.entries[sourceIndex].id == sourceID {
            moving = copy.entries.remove(at: sourceIndex)
        } else {
            let moduleIndex = copy.entries[sourceIndex].modules.firstIndex { $0.id == sourceID }!
            moving = WorkbenchEntry(modules: [copy.entries[sourceIndex].modules.remove(at: moduleIndex)])
            copy.normalize()
        }
        if let memberID {
            guard let index = copy.entries.firstIndex(where: { $0.modules.contains { $0.id == memberID } }),
                  let position = copy.entries[index].modules.firstIndex(where: { $0.id == memberID }),
                  !copy.entries[index].modules[position].body.isEmpty else { return false }
            copy.entries[index].modules.insert(contentsOf: moving.modules, at: position + (after ? 1 : 0))
            copy.entries[index].grouped = true
        } else {
            let index: Int
            if let targetID {
                guard let found = copy.entries.firstIndex(where: { $0.id == targetID }) else { return false }
                index = found + (after ? 1 : 0)
            } else { index = copy.entries.count }
            copy.entries.insert(moving, at: index)
        }
        self = copy
        return true
    }

    func combined() -> (body: String, styles: [PlaceholderStyle]) {
        var result = ""
        var styles: [PlaceholderStyle] = []
        for module in modules where !module.body.isEmpty {
            if !result.isEmpty { result += "\n\n" }
            let offset = (result as NSString).length
            result += module.body
            styles += module.styles.map { PlaceholderStyle(location: $0.location + offset, length: $0.length, color: $0.color) }
        }
        return (result, styles)
    }

    private mutating func normalize() {
        entries.removeAll { $0.modules.isEmpty }
        for i in entries.indices where entries[i].modules.count == 1 { entries[i].grouped = false }
    }
}

extension PromptStore {
    func loadWorkbench() throws -> WorkbenchState {
        guard let data = try query("SELECT data FROM workbench WHERE id = 1", map: { $0.text(0) }).first else { return WorkbenchState() }
        return try JSONDecoder().decode(WorkbenchState.self, from: Data(data.utf8))
    }

    func saveWorkbench(_ value: WorkbenchState) throws {
        let data = try JSONEncoder().encode(value)
        try execute("INSERT OR REPLACE INTO workbench(id, data) VALUES (1, ?)", [String(decoding: data, as: UTF8.self)])
    }

    @discardableResult func saveWorkbenchAsPrompt(_ value: WorkbenchState, title: String, tags: String, folderID: Int?) throws -> Int {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw StoreError.invalidInput("请填写标题") }
        let combined = value.combined()
        guard !combined.body.isEmpty else { throw StoreError.invalidInput("工作台没有可保存的内容") }
        var id = 0
        try transaction {
            try execute("INSERT INTO prompts(folder_id, draft_title, draft_body, draft_tags, draft_saved_at, draft_placeholder_styles) VALUES (?, ?, ?, ?, ?, ?)",
                        [folderID.map(String.init), clean, combined.body, tags, String(Date().timeIntervalSince1970), encodeStyles(combined.styles)])
            id = Int(sqlite3_last_insert_rowid(db))
            try execute("INSERT INTO branches(prompt_id, name) VALUES (?, 'main')", [String(id)])
            try execute("UPDATE prompts SET branch_id = ? WHERE id = ?", [String(Int(sqlite3_last_insert_rowid(db))), String(id)])
        }
        try reload()
        return id
    }
}
